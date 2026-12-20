import Foundation
import AppKit
import Combine
import Shared

enum BookScanError: LocalizedError {
    case noActiveSession
    case noModel
    case pageBusy
    case pageMissing
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noActiveSession: return "请先校准四角并开始整书扫描"
        case .noModel: return "请先在工作台顶部启动模型"
        case .pageBusy: return "该页正在识别，请稍候再重拍"
        case .pageMissing: return "找不到这一页"
        case .saveFailed(let message): return "保存失败：\(message)"
        }
    }
}

@MainActor
final class BookScanManager: ObservableObject {
    weak var app: AppState?

    @Published private(set) var summaries: [BookSessionSummary] = []
    @Published private(set) var activeSession: BookSession?
    @Published private(set) var isWorking = false
    @Published private(set) var activePageID: String?
    @Published private(set) var activeStatusMessage = ""
    @Published private(set) var finishingSessionID: String?

    private var activeHelperJobID: String?
    private var activePageIDForJob: String?
    private var pendingPageDoneMarkdown: String?
    private var pendingResultMarkdown: String?
    private var pendingElapsed: Double = 0
    private var pendingStatusError: String?
    private var summaryGeneration = 0

    init(app: AppState) {
        self.app = app
        reloadSummaries()
    }

    var hasIncompleteSession: Bool {
        summaries.contains { !$0.isCompleted && $0.capturedCount > 0 }
    }

    var totalCapturedPages: Int {
        summaries.reduce(0) { $0 + $1.capturedCount }
    }

    func reloadSummaries() {
        let sessions = BookWorkspaceStore.loadAllSessions()
        let oldSizes = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0.bytes) })
        summaries = sessions.map { session in
            BookSessionSummary(
                id: session.id,
                title: session.title,
                createdAt: session.createdAt,
                updatedAt: session.updatedAt,
                capturedCount: session.pages.count,
                resolvedCount: session.resolvedCount,
                pendingCount: session.pendingCount,
                isCompleted: session.isCompleted,
                bytes: oldSizes[session.id] ?? 0
            )
        }
        summaryGeneration += 1
        let generation = summaryGeneration
        let ids = sessions.map(\.id)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let sizes = Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, BookWorkspaceStore.directorySize(BookWorkspaceStore.sessionDir(id)))
            })
            DispatchQueue.main.async {
                guard let self, self.summaryGeneration == generation else { return }
                self.summaries = self.summaries.map { summary in
                    BookSessionSummary(
                        id: summary.id,
                        title: summary.title,
                        createdAt: summary.createdAt,
                        updatedAt: summary.updatedAt,
                        capturedCount: summary.capturedCount,
                        resolvedCount: summary.resolvedCount,
                        pendingCount: summary.pendingCount,
                        isCompleted: summary.isCompleted,
                        bytes: sizes[summary.id] ?? summary.bytes
                    )
                }
            }
        }
    }

    /// Called by the panel controller before presenting the scan window.
    func prepareForPresentation(preferredSessionID: String? = nil, forceNewDraft: Bool = false) {
        if isWorking {
            // Never reload the on-disk copy while an OCR job is in flight; the
            // in-memory copy contains the authoritative .recognizing state.
            return
        }
        if forceNewDraft {
            activeSession = nil
            return
        }
        if let preferredSessionID {
            if let session = BookWorkspaceStore.loadSession(id: preferredSessionID) {
                activate(loaded: session)
                return
            }
        }
        if let activeSession, BookWorkspaceStore.loadSession(id: activeSession.id) != nil {
            self.activeSession = activeSession
            pumpQueueIfNeeded()
            return
        }
        if let latestDraft = BookWorkspaceStore.loadAllSessions().first(where: { !$0.isCompleted }) {
            activate(loaded: latestDraft)
        } else {
            activeSession = nil
        }
    }

    @discardableResult
    func loadSession(_ id: String) -> Bool {
        if isWorking {
            return activeSession?.id == id
        }
        guard let session = BookWorkspaceStore.loadSession(id: id) else { return false }
        activate(loaded: session)
        return true
    }

    private func activate(loaded raw: BookSession) {
        var session = raw
        var changed = false
        for index in session.pages.indices where session.pages[index].status == .recognizing {
            if let rel = session.pages[index].queueFile,
               FileManager.default.fileExists(atPath: BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: rel).path) {
                session.pages[index].status = .queued
                session.pages[index].error = nil
            } else {
                session.pages[index].status = .failed
                session.pages[index].error = "上次识别被中断，临时页图已不存在；请重拍替换"
            }
            changed = true
        }
        if changed {
            session.updatedAt = Date()
            try? BookWorkspaceStore.saveSession(session)
        }
        cleanupOrphanQueueFiles(session)
        activeSession = session
        reloadSummaries()
        pumpQueueIfNeeded()
    }

    private func cleanupOrphanQueueFiles(_ session: BookSession) {
        let queueDir = BookWorkspaceStore.sessionDir(session.id).appendingPathComponent("queue", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: queueDir, includingPropertiesForKeys: nil) else { return }
        let referenced = Set(session.pages.compactMap(\.queueFile).map { URL(fileURLWithPath: $0).lastPathComponent })
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func beginDraft() {
        guard !isWorking else { return }
        activeSession = nil
    }

    @discardableResult
    func startNewSession(quad: BookQuad, useLayoutDetection: Bool) throws -> BookSession {
        guard !isWorking else { throw BookScanError.pageBusy }
        let session = BookWorkspaceStore.makeSession(quad: quad, useLayoutDetection: useLayoutDetection)
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            throw BookScanError.saveFailed(error.localizedDescription)
        }
        activeSession = session
        reloadSummaries()
        return session
    }

    func updateQuad(_ quad: BookQuad) {
        guard var session = activeSession, session.quad != quad else { return }
        session.quad = quad.clamped()
        session.updatedAt = Date()
        activeSession = session
        try? BookWorkspaceStore.saveSession(session)
    }

    func updateDefaultMode(_ useLayoutDetection: Bool) {
        guard var session = activeSession, session.defaultUseLayoutDetection != useLayoutDetection else { return }
        session.defaultUseLayoutDetection = useLayoutDetection
        activeSession = session
        try? BookWorkspaceStore.saveSession(session)
    }

    func renameActiveSession(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, var session = activeSession else { return }
        session.title = String(clean.prefix(80))
        session.updatedAt = Date()
        activeSession = session
        try? BookWorkspaceStore.saveSession(session)
        reloadSummaries()
    }

    func updateTitle(sessionID: String, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, var session = BookWorkspaceStore.loadSession(id: sessionID) else { return }
        session.title = String(clean.prefix(80))
        session.updatedAt = Date()
        try? BookWorkspaceStore.saveSession(session)
        if activeSession?.id == sessionID { activeSession = session }
        reloadSummaries()
    }

    // MARK: Capturing and queuing

    @discardableResult
    func acceptCapturedPage(
        jpegData: Data,
        target: BookCaptureTarget,
        useLayoutDetection: Bool,
        profileName: String,
        layoutModel: String
    ) throws -> BookPage {
        guard var session = activeSession else { throw BookScanError.noActiveSession }

        let now = Date()
        let pageID: String
        let oldQueueFile: String?
        let shouldRemoveOldPageOutput: Bool

        switch target {
        case .replace(let id):
            guard let index = session.pages.firstIndex(where: { $0.id == id }) else { throw BookScanError.pageMissing }
            if session.pages[index].status == .recognizing, activePageIDForJob == id {
                throw BookScanError.pageBusy
            }
            pageID = id
            oldQueueFile = session.pages[index].queueFile
            shouldRemoveOldPageOutput = session.pages[index].status == .done || session.pages[index].status == .failed
        case .insertAfter(let afterID):
            if let afterID, !session.pages.contains(where: { $0.id == afterID }) { throw BookScanError.pageMissing }
            pageID = UUID().uuidString.lowercased()
            oldQueueFile = nil
            shouldRemoveOldPageOutput = false
        case .append:
            pageID = UUID().uuidString.lowercased()
            oldQueueFile = nil
            shouldRemoveOldPageOutput = false
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let queueRelative = "queue/\(pageID)-\(formatter.string(from: now)).jpg"
        let queueURL = BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: queueRelative)
        do {
            try FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpegData.write(to: queueURL, options: .atomic)
        } catch {
            throw BookScanError.saveFailed(error.localizedDescription)
        }

        let page = BookPage(
            id: pageID,
            markdown: "",
            status: .queued,
            error: nil,
            elapsed: 0,
            capturedAt: now,
            useLayoutDetection: useLayoutDetection,
            profileName: profileName,
            layoutModel: layoutModel,
            queueFile: queueRelative
        )

        switch target {
        case .replace(let id):
            guard let index = session.pages.firstIndex(where: { $0.id == id }) else {
                try? FileManager.default.removeItem(at: queueURL)
                throw BookScanError.pageMissing
            }
            session.pages[index] = page
        case .insertAfter(let afterID):
            if let afterID, let index = session.pages.firstIndex(where: { $0.id == afterID }) {
                session.pages.insert(page, at: index + 1)
            } else {
                session.pages.append(page)
            }
        case .append:
            session.pages.append(page)
        }

        session.updatedAt = now
        session.isCompleted = false
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            try? FileManager.default.removeItem(at: queueURL)
            throw BookScanError.saveFailed(error.localizedDescription)
        }

        if let oldQueueFile, oldQueueFile != queueRelative {
            try? FileManager.default.removeItem(at: BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: oldQueueFile))
        }
        if shouldRemoveOldPageOutput {
            try? FileManager.default.removeItem(at: BookWorkspaceStore.pageDir(sessionID: session.id, pageID: pageID))
        }

        activeSession = session
        reloadSummaries()
        pumpQueueIfNeeded()
        return page
    }

    func retryPage(_ pageID: String) throws {
        guard !isWorking else { throw BookScanError.pageBusy }
        guard var session = activeSession, let index = session.pages.firstIndex(where: { $0.id == pageID }) else {
            throw BookScanError.pageMissing
        }
        guard let rel = session.pages[index].queueFile,
              FileManager.default.fileExists(atPath: BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: rel).path) else {
            session.pages[index].status = .failed
            session.pages[index].error = "没有可用于重试的临时页图，请重拍替换"
            activeSession = session
            try? BookWorkspaceStore.saveSession(session)
            throw BookScanError.saveFailed("临时页图已不存在，请重拍替换")
        }
        session.pages[index].status = .queued
        session.pages[index].error = nil
        session.updatedAt = Date()
        activeSession = session
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            throw BookScanError.saveFailed(error.localizedDescription)
        }
        reloadSummaries()
        pumpQueueIfNeeded()
    }

    func deletePage(_ pageID: String) -> Bool {
        guard !isWorking || activePageIDForJob != pageID else { return false }
        guard var session = activeSession, let index = session.pages.firstIndex(where: { $0.id == pageID }) else { return false }
        let previous = session
        let removed = session.pages.remove(at: index)
        session.updatedAt = Date()
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            activeSession = previous
            return false
        }
        activeSession = session
        if let rel = removed.queueFile {
            try? FileManager.default.removeItem(at: BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: rel))
        }
        try? FileManager.default.removeItem(at: BookWorkspaceStore.pageDir(sessionID: session.id, pageID: pageID))
        reloadSummaries()
        return true
    }

    func deleteSession(_ id: String) -> Bool {
        if isWorking, activeSession?.id == id { return false }
        do {
            let dir = BookWorkspaceStore.sessionDir(id)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
            if finishingSessionID == id {
                finishingSessionID = nil
                app?.bookJobRunning = isWorking
            }
            if activeSession?.id == id { activeSession = nil }
            reloadSummaries()
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func completeSession() -> Bool {
        guard !isWorking, var session = activeSession, !session.pages.isEmpty, session.pendingCount == 0 else { return false }
        session.isCompleted = true
        session.updatedAt = Date()
        activeSession = session
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            return false
        }
        reloadSummaries()
        return true
    }

    func reopenCompletedIfNeeded() {
        guard var session = activeSession, session.isCompleted else { return }
        session.isCompleted = false
        session.updatedAt = Date()
        activeSession = session
        try? BookWorkspaceStore.saveSession(session)
        reloadSummaries()
    }

    /// Finish the current book.  When some pages are still queued, the
    /// caller stops the camera while the scan window remains open and the
    /// serial OCR queue keeps running in the background.
    func beginBackgroundFinish() -> Bool {
        guard let session = activeSession, !session.pages.isEmpty else { return false }
        guard !session.pages.contains(where: { $0.status == .failed }) else { return false }
        if session.pendingCount == 0 {
            return completeSession()
        }
        finishingSessionID = session.id
        app?.bookJobRunning = true
        pumpQueueIfNeeded()
        return true
    }

    /// Opening the scanner again cancels the automatic background finish so
    /// the user can inspect or adjust the book instead.
    func cancelBackgroundFinish() {
        guard finishingSessionID != nil else { return }
        finishingSessionID = nil
        app?.bookJobRunning = isWorking
        if !isWorking { pumpQueueIfNeeded() }
    }

    @discardableResult
    func updatePageMarkdown(sessionID: String? = nil, pageID: String, markdown: String) -> Bool {
        let targetID = sessionID ?? activeSession?.id
        guard let targetID else { return false }
        var session: BookSession
        if let activeSession, activeSession.id == targetID {
            session = activeSession
        } else if let loaded = BookWorkspaceStore.loadSession(id: targetID) {
            session = loaded
        } else {
            return false
        }
        guard let index = session.pages.firstIndex(where: { $0.id == pageID }),
              session.pages[index].status == .done else { return false }
        session.pages[index].markdown = markdown
        session.updatedAt = Date()
        do {
            try BookWorkspaceStore.saveSession(session)
            let path = BookWorkspaceStore.pageMarkdownPath(sessionID: targetID, pageID: pageID)
            try? markdown.write(to: path, atomically: true, encoding: .utf8)
        } catch {
            return false
        }
        if activeSession?.id == targetID {
            activeSession = session
        }
        reloadSummaries()
        return true
    }

    func combinedMarkdown() -> String {
        guard let session = activeSession else { return "" }
        return BookWorkspaceStore.combinedMarkdown(for: session, rewriteImagePaths: true)
    }

    func combinedMarkdown(sessionID: String) -> String {
        if let active = activeSession, active.id == sessionID {
            return BookWorkspaceStore.combinedMarkdown(for: active, rewriteImagePaths: true)
        }
        guard let loaded = BookWorkspaceStore.loadSession(id: sessionID) else { return "" }
        return BookWorkspaceStore.combinedMarkdown(for: loaded, rewriteImagePaths: true)
    }

    func sessionSummary(id: String) -> BookSessionSummary? {
        summaries.first(where: { $0.id == id })
    }

    func loadSessionCopy(id: String) -> BookSession? {
        if let activeSession, activeSession.id == id { return activeSession }
        return BookWorkspaceStore.loadSession(id: id)
    }

    func sessionDirectory(id: String) -> URL {
        BookWorkspaceStore.sessionDir(id)
    }

    func flush() {
        guard let session = activeSession else { return }
        try? BookWorkspaceStore.saveSession(session)
    }

    // MARK: Serial OCR queue

    func pumpQueueIfNeeded() {
        guard let app else { return }
        guard !isWorking, activeHelperJobID == nil else { return }
        guard let rawSession = activeSession, !rawSession.pages.isEmpty else { return }
        guard app.helperReady, app.requiredModelsReady, app.modelOn, app.isPrewarmed,
              !app.isProcessing, !app.isDownloading else { return }
        guard let index = rawSession.pages.firstIndex(where: { $0.status == .queued }) else { return }

        var session = rawSession
        let page = session.pages[index]
        guard let rel = page.queueFile else {
            session.pages[index].status = .failed
            session.pages[index].error = "待处理页图丢失，请重拍替换"
            activeSession = session
            try? BookWorkspaceStore.saveSession(session)
            reloadSummaries()
            return
        }
        let queueURL = BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: rel)
        guard FileManager.default.fileExists(atPath: queueURL.path) else {
            session.pages[index].status = .failed
            session.pages[index].error = "待处理页图丢失，请重拍替换"
            activeSession = session
            try? BookWorkspaceStore.saveSession(session)
            reloadSummaries()
            return
        }

        let jobID = "book-\(UUID().uuidString.lowercased())"
        let outputDir = BookWorkspaceStore.pageDir(sessionID: session.id, pageID: page.id)
        try? FileManager.default.removeItem(at: outputDir)

        session.pages[index].status = .recognizing
        session.pages[index].error = nil
        session.updatedAt = Date()
        do {
            try BookWorkspaceStore.saveSession(session)
        } catch {
            session.pages[index].status = .failed
            session.pages[index].error = "无法保存识别状态：\(error.localizedDescription)"
            activeSession = session
            return
        }

        activeSession = session
        activeHelperJobID = jobID
        activePageIDForJob = page.id
        activePageID = page.id
        pendingPageDoneMarkdown = nil
        pendingResultMarkdown = nil
        pendingElapsed = 0
        pendingStatusError = nil
        activeStatusMessage = "正在识别第 \(index + 1) 页…"
        isWorking = true
        app.bookJobRunning = true

        let options: [String: Any] = [
            "use_layout_detection": page.useLayoutDetection,
            "use_chart_recognition": false,
            "use_seal_recognition": false,
            "use_layout_deform": false,
            "merge_pages": false,
            "render_scale": app.options.renderScale,
            "max_concurrency": app.options.maxConcurrency,
            "max_pages": 1
        ]
        app.send([
            "command": "process",
            "job_id": jobID,
            "input_path": queueURL.path,
            "output_dir": outputDir.path,
            "source": app.source,
            "profile_id": app.activeProfileID,
            "options": options
        ])
    }

    /// Return true when the event belongs to the book queue so AppState must
    /// not let the single-document progress UI consume it.
    func handleHelperEvent(_ obj: [String: Any]) -> Bool {
        guard let type = obj["type"] as? String, activeHelperJobID != nil else { return false }
        let jobID = obj["job_id"] as? String ?? ""

        if !jobID.isEmpty && jobID != activeHelperJobID {
            return false
        }

        switch type {
        case "job_started":
            activeStatusMessage = "开始加载页面…"
            return true
        case "status":
            if let message = obj["message"] as? String, !message.isEmpty {
                activeStatusMessage = message
            }
            return true
        case "progress":
            if let message = obj["message"] as? String, !message.isEmpty {
                activeStatusMessage = message
            }
            return true
        case "page_done":
            if let markdown = obj["markdown"] as? String, !markdown.isEmpty {
                pendingPageDoneMarkdown = markdown
            }
            if let elapsed = obj["elapsed"] as? NSNumber {
                pendingElapsed = elapsed.doubleValue
            }
            return true
        case "result":
            if let markdown = obj["markdown"] as? String {
                pendingResultMarkdown = markdown
            }
            if let elapsed = obj["elapsed"] as? NSNumber {
                pendingElapsed = elapsed.doubleValue
            }
            activeStatusMessage = "正在写入本地…"
            return true
        case "job_finished":
            let ok = (obj["ok"] as? Bool) ?? ((obj["ok"] as? NSNumber)?.boolValue ?? false)
            let cancelled = (obj["cancelled"] as? Bool) ?? ((obj["cancelled"] as? NSNumber)?.boolValue ?? false)
            let message = obj["message"] as? String ?? ""
            finishActiveJob(ok: ok, cancelled: cancelled, message: message)
            return true
        case "error":
            let message = obj["message"] as? String ?? "识别失败"
            let code = obj["code"] as? String ?? ""
            if code == "busy" {
                finishActiveJob(ok: false, cancelled: false, message: message)
            } else {
                pendingStatusError = message
            }
            return true
        default:
            return false
        }
    }

    private func finishActiveJob(ok: Bool, cancelled: Bool, message: String) {
        guard activeHelperJobID?.isEmpty == false else { return }
        let finishedPageID = activePageIDForJob
        let finalMarkdown = pendingResultMarkdown ?? pendingPageDoneMarkdown
        let elapsed = pendingElapsed

        var updatedSession = activeSession
        if var session = updatedSession, let pageID = finishedPageID,
           let index = session.pages.firstIndex(where: { $0.id == pageID }) {
            let queueRel = session.pages[index].queueFile
            if ok {
                let markdown = finalMarkdown ?? ""
                session.pages[index].markdown = markdown
                session.pages[index].status = .done
                session.pages[index].error = nil
                session.pages[index].elapsed = elapsed
                if let queueRel {
                    let queueURL = BookWorkspaceStore.queueFile(sessionID: session.id, relativePath: queueRel)
                    session.pages[index].queueFile = nil
                    session.updatedAt = Date()
                    do {
                        try BookWorkspaceStore.saveSession(session)
                        try? FileManager.default.removeItem(at: queueURL)
                    } catch {
                        session.pages[index].status = .failed
                        session.pages[index].error = "识别完成，但保存结果失败：\(error.localizedDescription)"
                        session.pages[index].queueFile = queueRel
                        try? BookWorkspaceStore.saveSession(session)
                    }
                } else {
                    session.updatedAt = Date()
                    try? BookWorkspaceStore.saveSession(session)
                }
            } else {
                session.pages[index].status = .failed
                session.pages[index].error = message.isEmpty
                    ? (pendingStatusError ?? (cancelled ? "已取消识别" : "识别失败"))
                    : message
                session.updatedAt = Date()
                try? BookWorkspaceStore.saveSession(session)
            }
            updatedSession = session
        }

        let wasFinishing = finishingSessionID != nil && finishingSessionID == updatedSession?.id
        var backgroundFailure = false
        var completedInBackground = false
        var keepBusyForBackgroundQueue = false

        if wasFinishing, var session = updatedSession {
            let failed = session.pages.contains(where: { $0.status == .failed })
            let pending = session.pendingCount
            if failed {
                finishingSessionID = nil
                backgroundFailure = true
            } else if pending == 0, session.resolvedCount > 0 {
                session.isCompleted = true
                session.updatedAt = Date()
                try? BookWorkspaceStore.saveSession(session)
                updatedSession = session
                finishingSessionID = nil
                completedInBackground = true
            } else {
                keepBusyForBackgroundQueue = true
            }
        }

        activeSession = updatedSession
        activeHelperJobID = nil
        activePageIDForJob = nil
        activePageID = nil
        pendingPageDoneMarkdown = nil
        pendingResultMarkdown = nil
        pendingElapsed = 0
        pendingStatusError = nil
        activeStatusMessage = ""
        isWorking = false
        app?.bookJobRunning = keepBusyForBackgroundQueue

        reloadSummaries()

        if completedInBackground, let session = updatedSession, let app {
            app.showToast("整书后台解析完成")
            DispatchQueue.main.async {
                BookDocumentPanelController.shared.show(app: app, sessionID: session.id)
            }
            return
        }
        if backgroundFailure, let session = updatedSession, let app {
            app.showToast("整书后台解析中断，请重试失败页面")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                BookScanPanelController.shared.show(app: app, sessionID: session.id)
            }
            return
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            self?.pumpQueueIfNeeded()
        }
    }
}
