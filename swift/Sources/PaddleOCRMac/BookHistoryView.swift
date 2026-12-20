import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Shared

// MARK: - History window content

struct BookHistoryView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var manager: BookScanManager

    @State private var pendingDeleteID: String?
    @State private var showDeleteConfirm = false
    @State private var actionMessage = ""

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 8) {
                header
                if manager.summaries.isEmpty {
                    EmptyStateView(
                        icon: "books.vertical",
                        title: "还没有整书历史",
                        subtitle: "在工作台点击「整书扫描」，校准四角后连续拍下一页；解析内容会自动保存在这里。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 8) {
                            ForEach(manager.summaries) { summary in
                                sessionRow(summary)
                            }
                        }
                        .padding(.bottom, 5)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                footer
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)
            .padding(.bottom, 10)
        }
        .frame(minWidth: 620, minHeight: 440)
        .ignoresSafeArea()
        .onAppear {
            manager.reloadSummaries()
            actionMessage = ""
        }
        .onExitCommand { BookHistoryPanelController.shared.close() }
        .alert("删除这本整书？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) { pendingDeleteID = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeleteID, !manager.deleteSession(id) {
                    actionMessage = "这本书正在识别，完成后才能删除"
                }
                pendingDeleteID = nil
            }
        } message: {
            Text("将删除整本解析内容、临时页图和导出缓存，操作不可撤销。")
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            ZStack {
                WindowDragHandle()
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary.opacity(0.62))
                    .allowsHitTesting(false)
            }
            .frame(width: 18, height: 28)
            .help("拖动窗口")

            IconTile(systemName: "books.vertical.fill", size: 29, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 0) {
                Text("整书历史")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                Text("\(manager.summaries.count) 本 · 长期保存在本机，可继续扫描、查看或删除")
                    .font(.system(size: 9.4))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                BookHistoryPanelController.shared.close()
                app.openBookScanner()
            } label: {
                Label("新扫描", systemImage: "plus")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(manager.isWorking)
            Button {
                BookHistoryPanelController.shared.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 26, height: 26)
                    .background(Color.appCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.appSeparator.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("关闭历史记录")
            .accessibilityLabel("关闭整书历史")
        }
    }

    private func sessionRow(_ summary: BookSessionSummary) -> some View {
        HStack(alignment: .center, spacing: 10) {
            IconTile(
                systemName: summary.isCompleted ? "book.closed.fill" : "book.closed",
                size: 36,
                colors: summary.isCompleted ? [.appTeal, .appAccent] : [.appAccent, .appIndigo]
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(summary.title)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                        .lineLimit(1)
                    StatusBadge(
                        text: summary.isCompleted ? "已完成" : (summary.pendingCount > 0 ? "进行中" : "待继续"),
                        color: summary.isCompleted ? .appTeal : (summary.pendingCount > 0 ? .orange : .appAccent),
                        showsDot: !summary.isCompleted
                    )
                }
                Text("更新于 \(dateText(summary.updatedAt)) · 已拍 \(summary.capturedCount) · 已解析 \(summary.resolvedCount) · 排队 \(summary.pendingCount)")
                    .font(.system(size: 9.7, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .monospacedDigit()
                ProgressBarView(
                    fraction: summary.capturedCount > 0 ? Double(summary.resolvedCount) / Double(summary.capturedCount) : 0,
                    tint: summary.isCompleted ? .appTeal : .appAccent,
                    height: 5
                )
                .frame(maxWidth: 360)
            }

            Spacer(minLength: 4)

            if summary.bytes > 0 {
                Text(AppPaths.humanBytes(summary.bytes))
                    .font(.system(size: 9.8, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
            }

            Button {
                openInScanner(summary.id)
            } label: {
                Label("继续", systemImage: "arrow.right.circle")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(manager.isWorking && manager.activeSession?.id != summary.id)
            .help(summary.isCompleted ? "打开整书扫描，可追加或重拍页面" : "继续识别并拍摄下一页")

            Button {
                BookDocumentPanelController.shared.show(app: app, sessionID: summary.id)
            } label: {
                Label("查看", systemImage: "doc.text.magnifyingglass")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(summary.resolvedCount == 0)
            .help("查看解析后的整书内容")

            Menu {
                Button("重命名…") { promptRename(summary) }
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([BookWorkspaceStore.sessionDir(summary.id)])
                }
                Divider()
                Button("删除整书", role: .destructive) {
                    pendingDeleteID = summary.id
                    showDeleteConfirm = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.appCard.opacity(0.90))
                .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.appTeal)
            Text(actionMessage.isEmpty ? "只保留解析结果与临时待处理页图；原始相机画面不会写入磁盘。" : actionMessage)
                .font(.system(size: 9.2, weight: .medium))
                .foregroundStyle(actionMessage.isEmpty ? Color.appSecondary : .orange)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
    }

    private func openInScanner(_ id: String) {
        if manager.loadSession(id) {
            BookHistoryPanelController.shared.close()
            BookScanPanelController.shared.show(app: app, sessionID: id)
        } else {
            actionMessage = "当前正在识别其他页面，请稍候再切换"
        }
    }

    private func promptRename(_ summary: BookSessionSummary) {
        let alert = NSAlert()
        alert.messageText = "重命名整书"
        alert.informativeText = "名称会显示在历史记录和导出文件标题中。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = summary.title
        alert.accessoryView = field
        if alert.runModal() == .alertFirstButtonReturn {
            manager.updateTitle(sessionID: summary.id, title: field.stringValue)
        }
    }

    private func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }
}

// MARK: - History panel controller

@MainActor
final class BookHistoryPanelController {
    static let shared = BookHistoryPanelController()

    private var panel: BookHistoryPanel?
    private weak var app: AppState?

    func show(app: AppState) {
        self.app = app
        app.bookScan.reloadSummaries()
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let size = NSSize(width: 820, height: 560)
        let panel = BookHistoryPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "整书历史"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true
        panel.contentMinSize = NSSize(width: 620, height: 440)

        let host = NSHostingView(
            rootView: BookHistoryView(manager: app.bookScan)
                .environmentObject(app)
                .background(AppBackground())
        )
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        panel.contentView = host

        panel.onCloseRequested = { [weak self] in self?.close() }
        restoreFrame(for: panel, defaultSize: size)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }

    func close() {
        if let panel {
            UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "bookHistory.panel.frame")
            panel.onCloseRequested = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
    }

    private func restoreFrame(for panel: NSPanel, defaultSize: NSSize) {
        let visible = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        if let saved = UserDefaults.standard.string(forKey: "bookHistory.panel.frame") {
            let rect = NSRectFromString(saved)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) }) ?? NSScreen.main,
               rect.width >= 600, rect.height >= 420 {
                let vf = screen.visibleFrame
                let width = min(rect.width, vf.width)
                let height = min(rect.height, vf.height)
                let frame = NSRect(
                    x: min(max(vf.minX, rect.minX), max(vf.minX, vf.maxX - width)),
                    y: min(max(vf.minY, rect.minY), max(vf.minY, vf.maxY - height)),
                    width: width,
                    height: height
                )
                panel.setFrame(frame, display: true)
                return
            }
        }
        let x = (visible.midX - defaultSize.width / 2).rounded()
        let y = (visible.midY - defaultSize.height / 2).rounded()
        panel.setFrame(NSRect(x: x, y: y, width: defaultSize.width, height: defaultSize.height), display: true)
    }
}

final class BookHistoryPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested { onCloseRequested() } else { super.performClose(sender) }
    }
}

// MARK: - Book document viewer (same reading style as ResultModalView)

struct BookDocumentView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var manager: BookScanManager
    let sessionID: String

    @State private var mode = 0
    @State private var isExporting = false
    @State private var exportStatus = ""
    @State private var exportTask: Task<Void, Never>?
    @State private var showEditor = false

    private var session: BookSession? {
        manager.loadSessionCopy(id: sessionID)
    }

    private var resolvedPages: Int {
        session?.resolvedCount ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            actionRow
            previewBox
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .onExitCommand { BookDocumentPanelController.shared.close() }
        .sheet(isPresented: $showEditor) {
            if let session {
                BookDocumentEditorSheet(session: session, manager: manager)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !exportStatus.isEmpty {
                Text(exportStatus)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.7))
                    .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 5) {
            ZStack {
                WindowDragHandle()
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary.opacity(0.65))
                    .allowsHitTesting(false)
            }
            .frame(width: 16, height: 22)
            .help("拖动窗口")

            IconTile(systemName: "book.closed.fill", size: 30, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 0) {
                Text(session?.title ?? "整书文档")
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text("整书解析结果")
                    .font(.system(size: 10.3, weight: .medium))
                    .foregroundStyle(Color.appSecondary)
                Text(summaryText)
                    .font(.system(size: 9.4, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Button {
                closeViewerAndOpenScanner()
            } label: {
                Label("编辑页面", systemImage: "camera.viewfinder")
                    .font(.system(size: 10.2, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 8)
                    .frame(height: 27)
                    .background(Color.appAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("打开整书扫描，可单独重拍替换页面或补拍缺页")
            Button {
                BookDocumentPanelController.shared.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 26, height: 26)
                    .background(Color.appCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.appSeparator.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("关闭整书文档")
            .accessibilityLabel("关闭整书文档")
        }
    }

    private var summaryText: String {
        guard let session else { return "正在读取…" }
        let pages = session.resolvedCount
        let elapsed = String(format: "%.1f", session.totalElapsed)
        let engine = session.engineLabel
        return "\(pages) 页 · \(elapsed) 秒 · \(engine)"
    }

    private var actionRow: some View {
        HStack(spacing: 5) {
            PillSegmentedControl(options: [0, 1], selection: $mode) { value in
                value == 0 ? "排版预览" : "Markdown"
            }
            Spacer(minLength: 4)
            actionButton("编辑", icon: "pencil") {
                showEditor = true
            }
            .disabled(resolvedPages == 0)
            .help("逐页编辑整书中的 Markdown 内容")
            actionButton("复制", icon: "doc.on.doc") { copyMarkdown() }
                .disabled(resolvedPages == 0)
            actionButton("显示文件", icon: "folder") {
                guard let session else { return }
                NSWorkspace.shared.activateFileViewerSelecting([BookWorkspaceStore.sessionDir(session.id)])
            }
            .disabled(session == nil)
            Menu {
                Button("导出 Markdown…") { export("md") }
                Button("导出自包含 HTML…") { export("html") }
                Divider()
                Button("导出 Word…") { export("docx") }
                Button("导出 PDF…") { export("pdf") }
            } label: {
                actionLabel("导出", icon: "square.and.arrow.up", showChevron: true)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(session == nil || resolvedPages == 0 || isExporting)
        }
    }

    private var previewBox: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                Text("整书文档")
                    .font(.system(size: 11.2, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                if let session, !session.isCompleted {
                    StatusBadge(text: "仍在扫描", color: .orange, showsDot: false)
                }
                Spacer(minLength: 2)
                if let session {
                    Text("已拍 \(session.pages.count) · 已解析 \(session.resolvedCount)")
                        .font(.system(size: 9.2, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                        .monospacedDigit()
                }
            }

            ScrollView(.vertical, showsIndicators: true) {
                if mode == 0 {
                    MarkdownDocumentView(markdown: mergedMarkdown, baseDir: sessionDirectoryPath)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(mergedMarkdown.isEmpty ? "（没有可显示的文本）" : mergedMarkdown)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.appLabel)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.appCard.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }

    private var mergedMarkdown: String {
        guard let session else { return "" }
        return BookWorkspaceStore.combinedMarkdown(for: session, rewriteImagePaths: true)
    }

    private var sessionDirectoryPath: String {
        BookWorkspaceStore.sessionDir(sessionID).path
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(title, icon: icon)
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private func actionLabel(_ title: String, icon: String, showChevron: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(title)
                .font(.system(size: 10.6, weight: .semibold))
                .lineLimit(1)
            if showChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .opacity(0.65)
            }
        }
        .foregroundStyle(Color.appLabel)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.appCard))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.7), lineWidth: 0.7))
    }

    private func copyMarkdown() {
        guard !mergedMarkdown.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mergedMarkdown, forType: .string)
        app.showToast("已复制整书 Markdown")
        setExportStatus("已复制 Markdown")
    }

    private func export(_ format: String) {
        guard let session, session.resolvedCount > 0, !isExporting else { return }
        let base = session.title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let panel = NSSavePanel()
        switch format {
        case "md":
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            panel.nameFieldStringValue = "\(base).md"
        case "html":
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = "\(base).html"
        case "docx":
            panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
            panel.nameFieldStringValue = "\(base).docx"
        default:
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "\(base).pdf"
        }
        panel.title = "导出整书"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if format == "md" {
            do {
                try (mergedMarkdown + "\n").write(to: url, atomically: true, encoding: .utf8)
                app.showToast("已导出 Markdown")
                setExportStatus("已导出 Markdown")
            } catch {
                setExportStatus("导出失败")
                app.showToast("导出失败：\(error.localizedDescription)")
            }
            return
        }

        isExporting = true
        setExportStatus("正在导出…")
        BookExportService.export(session: session, format: format, output: url) { result in
            isExporting = false
            switch result {
            case .success:
                setExportStatus("已导出")
                app.showToast("整书导出完成")
            case .failure(let error):
                setExportStatus("导出失败")
                app.showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    private func setExportStatus(_ text: String) {
        exportTask?.cancel()
        exportStatus = text
        if text == "正在导出…" { return }
        exportTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            exportStatus = ""
        }
    }

    private func closeViewerAndOpenScanner() {
        BookDocumentPanelController.shared.close()
        BookScanPanelController.shared.show(app: app, sessionID: sessionID)
    }
}

// MARK: - Document viewer panel controller (same floating style as result panel)

@MainActor
final class BookDocumentPanelController {
    static let shared = BookDocumentPanelController()

    private var panel: BookDocumentPanel?
    private weak var app: AppState?
    private var sessionID = ""
    private let panelSize = NSSize(width: 645, height: 600)

    func show(app: AppState, sessionID: String) {
        self.app = app
        if let panel, self.sessionID == sessionID {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        close(keepApp: true)
        self.sessionID = sessionID

        let panel = BookDocumentPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "整书文档"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        // This viewer is also opened automatically after a background scan
        // finishes. Keep it as a normal window so switching apps never hides
        // the completed document.
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true

        let host = NSHostingView(
            rootView: BookDocumentView(manager: app.bookScan, sessionID: sessionID)
                .environmentObject(app)
                .background(AppBackground())
        )
        host.frame = NSRect(origin: .zero, size: panelSize)
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = panelSize
        panel.contentMaxSize = panelSize
        panel.setContentSize(panelSize)
        panel.onCloseRequested = { [weak self] in self?.close() }

        let visible = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        var origin: NSPoint?
        if let saved = UserDefaults.standard.string(forKey: "bookDocument.panel.origin") {
            let p = NSPointFromString(saved)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.insetBy(dx: -40, dy: -40).contains(p) }) ?? NSScreen.main {
                let vf = screen.visibleFrame
                origin = NSPoint(
                    x: min(max(vf.minX, p.x), max(vf.minX, vf.maxX - panelSize.width)),
                    y: min(max(vf.minY, p.y), max(vf.minY, vf.maxY - panelSize.height))
                )
            }
        }
        if origin == nil {
            origin = NSPoint(
                x: (visible.midX - panelSize.width / 2).rounded(),
                y: (visible.midY - panelSize.height / 2).rounded()
            )
        }
        panel.setFrameOrigin(origin!)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }

    func close(keepApp: Bool = false) {
        if let panel {
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "bookDocument.panel.origin")
            panel.onCloseRequested = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        if !keepApp { sessionID = "" }
    }
}

final class BookDocumentPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested { onCloseRequested() } else { super.performClose(sender) }
    }
}
