import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers
import Shared

enum SidebarTab: String, CaseIterable, Identifiable {
    case workspace
    case models
    case settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .workspace: return "工作台"
        case .models: return "模型"
        case .settings: return "设置"
        }
    }
    var icon: String {
        switch self {
        case .workspace: return "square.and.arrow.down.on.square"
        case .models: return "cube.transparent"
        case .settings: return "gearshape"
        }
    }
}

struct ModelComponent: Identifiable, Equatable {
    let id: String
    let title: String
    let installed: Bool
    let source: String?
    let installedAt: String?
    let expectedBytes: Int64
    let path: String

    var displayTitle: String {
        switch id {
        case "vlm": return "PaddleOCR-VL-1.8 · 8-bit"
        case "vlm-1.8-4bit": return "PaddleOCR-VL-1.8 · 4-bit"
        case "vlm-1.6-4bit": return "PaddleOCR-VL-1.6 · 4-bit"
        case "layout": return "PP-DocLayoutV4"
        case "layout-v3": return "PP-DocLayoutV3"
        case "postprocess": return "多页后处理模型"
        default: return title.isEmpty ? id : title
        }
    }
    var subtitle: String {
        switch id {
        case "vlm": return "PaddleOCR-VL-1.8 · 0.9B · MLX 8-bit"
        case "vlm-1.8-4bit": return "PaddleOCR-VL-1.8 · 0.9B · MLX 4-bit"
        case "vlm-1.6-4bit": return "PaddleOCR-VL-1.6 · 0.9B · MLX 4-bit"
        case "layout": return "四边形框、阅读顺序与形变估计"
        case "layout-v3": return "经典版面分析（旧版产线）"
        case "postprocess": return "跨页表格合并与标题层级整理"
        default: return title
        }
    }
    var icon: String {
        switch id {
        case "vlm", "vlm-1.8-4bit", "vlm-1.6-4bit": return "eye.circle.fill"
        case "layout", "layout-v3": return "rectangle.3.group.fill"
        case "postprocess": return "doc.on.doc.fill"
        default: return "cube.fill"
        }
    }
    var sizeText: String { AppPaths.humanBytes(expectedBytes) }
}

struct ModelProfile: Identifiable, Equatable {
    let id: String
    let name: String
    let badge: String
    let pipelineVersion: String
    let vlm: String
    let layout: String
    let layoutModelName: String
    let postprocess: String?
    let supportsLayoutDeform: Bool
    let speed: String
    let accuracy: String
    let quantization: String
    let note: String
    let recommended: Bool
    let components: [String]
    let installed: Bool
    let missing: [String]
    let totalBytes: Int64
    let installedBytes: Int64

    var missingBytes: Int64 { max(0, totalBytes - installedBytes) }
    var sizeText: String { AppPaths.humanBytes(totalBytes) }
    var missingSizeText: String { AppPaths.humanBytes(missingBytes) }
    var is48Bit: Bool { quantization.contains("4-bit") }
}

struct UsageStats {
    var total: Int64 = 0
    var models: Int64 = 0
    var downloads: Int64 = 0
    var paddlex: Int64 = 0
    var hf: Int64 = 0
    var modelscope: Int64 = 0
    var cache: Int64 = 0
    var temp: Int64 = 0
    var logs: Int64 = 0
    var outputs: Int64 = 0
    var files: Int = 0
}

struct PageResult: Identifiable, Equatable {
    let id = UUID()
    let page: Int
    let total: Int
    let display: String
    let elapsed: Double
    let markdown: String
}

struct ProcessResult: Equatable {
    let outputDir: String
    let markdownPath: String
    let jsonPath: String
    let htmlPath: String
    let pages: Int
    let elapsed: Double
    let postprocessed: Bool
    let profileName: String
    let layoutModel: String
    let useLayoutDetection: Bool
}

struct ProcessingOptions: Equatable {
    var useLayoutDetection = true
    var useChartRecognition = false
    var useSealRecognition = false
    var useLayoutDeform = false
    var mergePages = true
    var renderScale = 2.0
    var maxConcurrency = 2
}

enum InputSourceKind: Equatable {
    case none
    case file
    case camera
}

enum ModelEngineStatus: Equatable {
    case helperStarting
    case helperError
    case noModel
    case off
    case starting
    case ready
    case processing
    case failed(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab: SidebarTab = .workspace
    @Published var helperReady = false
    @Published var isStartingHelper = true
    @Published var startupError: String?
    @Published var startupMessage = "正在启动本地引擎…"

    @Published var source = "cn"
    @Published var models: [String: ModelComponent] = [:]
    @Published var profiles: [ModelProfile] = []
    @Published var activeProfileID = "vl-1.8-8bit"
    @Published var usage = UsageStats()
    @Published var packageVersions: [String: [String: String]] = [:]

    @Published var modelOn = false
    @Published var modelError: String?
    @Published var isPrewarming = false
    @Published var isPrewarmed = false
    @Published var prewarmMessage = ""

    @Published var isDownloading = false
    @Published var downloadCompleted: Int64 = 0
    @Published var downloadTotal: Int64 = 0
    @Published var downloadComponent = ""
    @Published var downloadFile = ""
    @Published var downloadPhase = ""
    @Published var downloadMessage = ""
    @Published var downloadError: String?
    @Published var downloadProfileID: String?

    @Published var selectedFileURL: URL?
    @Published var inputSourceKind: InputSourceKind = .none
    @Published var showCameraSheet = false
    @Published var showResultModal = false
    @Published var showMissingModelPrompt = false
    @Published var exportStatus = ""
    @Published var options = ProcessingOptions()
    @Published var isProcessing = false
    @Published var processStatus = ""
    @Published var processPhase = ""
    @Published var totalPages = 0
    @Published var completedPages = 0
    @Published var pages: [PageResult] = []
    @Published var liveMarkdown = ""
    @Published var finalResult: ProcessResult?
    @Published var processError: String?
    @Published var isCancelling = false
    @Published var currentOutputDir: String?

    @Published var toast: String?
    @Published var isClearingTemp = false
    @Published var isUninstalling = false
    @Published var uninstallMessage = ""
    @Published var helperLogTail = ""
    @Published var bookJobRunning = false

    lazy var bookScan: BookScanManager = BookScanManager(app: self)

    private var helperProcess: Process?
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private var stdoutBuffer = Data()
    private var stderrHandle: FileHandle?
    private var hasStarted = false
    private var isShuttingDown = false
    private var toastTask: Task<Void, Never>?
    private var currentJobID: String?
    private var pendingProfileAfterDownload: String?
    private var prewarmRequestedKey: String?
    private var lastPrewarmStart = Date.distantPast
    private var hasPromptedMissingModel = false
    private var exportStatusTask: Task<Void, Never>?

    init() {
        let gb = Double(AppPaths.totalMemoryBytes) / 1_073_741_824.0
        if gb >= 24 { options.maxConcurrency = 3 }
        else if gb >= 12 { options.maxConcurrency = 2 }
        else { options.maxConcurrency = 1 }
    }

    var orderedModels: [ModelComponent] {
        let order = ["vlm", "layout", "postprocess", "vlm-1.8-4bit", "vlm-1.6-4bit", "layout-v3"]
        var seen = Set<String>()
        var result: [ModelComponent] = []
        for id in order {
            if let m = models[id] { result.append(m); seen.insert(id) }
        }
        for (id, m) in models where !seen.contains(id) {
            result.append(m)
        }
        return result
    }

    var installedComponents: [ModelComponent] {
        orderedModels.filter(\.installed)
    }

    var activeProfile: ModelProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    var activeProfileName: String {
        activeProfile?.name ?? "PaddleOCR-VL"
    }

    var requiredComponents: [String] {
        activeProfile?.components ?? []
    }

    var requiredModelsReady: Bool {
        activeProfile?.installed ?? false
    }

    var allModelsReady: Bool { requiredModelsReady }

    var missingComponents: [String] {
        activeProfile?.missing ?? []
    }

    var activeProfileSupportsDeform: Bool {
        activeProfile?.supportsLayoutDeform ?? true
    }

    var prewarmKey: String {
        "\(activeProfileID)|\(options.maxConcurrency)"
    }

    var downloadFraction: Double {
        guard downloadTotal > 0 else { return 0 }
        return min(1, max(0, Double(downloadCompleted) / Double(downloadTotal)))
    }

    var progressFraction: Double {
        guard totalPages > 0 else { return 0 }
        return min(1, max(0, Double(completedPages) / Double(totalPages)))
    }

    var isModelReady: Bool {
        helperReady && requiredModelsReady && modelOn && isPrewarmed && !isDownloading
    }

    var canProcess: Bool {
        isModelReady && selectedFileURL != nil && !isProcessing && !bookJobRunning
    }

    var canToggleModel: Bool {
        helperReady && !isProcessing && !isDownloading && !bookJobRunning
    }

    var modelEngineStatus: ModelEngineStatus {
        if isProcessing || bookJobRunning { return .processing }
        if !helperReady {
            return startupError == nil ? .helperStarting : .helperError
        }
        if let err = modelError, !err.isEmpty, !modelOn { return .failed(err) }
        if !requiredModelsReady { return .noModel }
        if modelOn {
            if isPrewarming || !isPrewarmed { return .starting }
            return .ready
        }
        return .off
    }

    var dataRootPath: String { AppPaths.dataRoot.path }

    // MARK: Lifecycle

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        startupMessage = "正在启动本地引擎…"
        isStartingHelper = true
        startupError = nil

        let fm = FileManager.default
        let dataRoot = AppPaths.dataRoot
        let helperDir = AppPaths.helperDir
        let docPython = AppPaths.docPython
        let mlxPython = AppPaths.mlxPython
        let orchestrator = helperDir.appendingPathComponent("orchestrator.py")
        let logs = dataRoot.appendingPathComponent("logs", isDirectory: true)

        do {
            try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        } catch {
            failStartup("无法创建数据目录：\(error.localizedDescription)")
            return
        }
        for (label, url) in [("Python 运行时", docPython), ("MLX 运行时", mlxPython), ("本地引擎脚本", orchestrator)] {
            guard fm.fileExists(atPath: url.path) else {
                failStartup("缺少\(label)：\(url.path)。请重新安装完整的 PaddleOCR 应用。")
                return
            }
        }

        let logURL = AppPaths.helperLog
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            stderrHandle = handle
        }

        let p = Process()
        p.executableURL = docPython
        p.arguments = [
            orchestrator.path,
            "--data-root", dataRoot.path,
            "--manifest-dir", helperDir.path,
            "--doc-python", docPython.path,
            "--mlx-python", mlxPython.path,
            "--app-version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        ]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env

        p.standardInput = stdinPipe
        let outPipe = stdoutPipe
        p.standardOutput = outPipe
        if let stderrHandle {
            p.standardError = stderrHandle
        } else {
            p.standardError = FileHandle.nullDevice
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.consumeStdout(data)
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.stdoutPipe.fileHandleForReading.readabilityHandler = nil
                if !self.isShuttingDown && self.helperReady == false {
                    self.failStartup("本地引擎已退出（退出码 \(proc.terminationStatus)）。\n\(self.readLogTail())")
                } else if !self.isShuttingDown {
                    self.helperReady = false
                    self.startupError = "本地引擎意外退出（退出码 \(proc.terminationStatus)）。\n\(self.readLogTail())"
                }
            }
        }

        do {
            try p.run()
            helperProcess = p
        } catch {
            failStartup("无法启动本地引擎：\(error.localizedDescription)")
            return
        }

        send(["command": "status"])

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard let self, !self.helperReady, !self.isShuttingDown else { return }
            self.failStartup("本地引擎启动超时。\n\(self.readLogTail())")
        }
    }

    func retryStart() {
        shutdownSync()
        isShuttingDown = false
        hasStarted = false
        helperReady = false
        isStartingHelper = true
        startupError = nil
        stdoutBuffer = Data()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        resetPrewarmState()
        modelOn = false
        modelError = nil
        showResultModal = false
        showCameraSheet = false
        showMissingModelPrompt = false
        hasPromptedMissingModel = false
        exportStatus = ""
        currentJobID = nil
        finalResult = nil
        pages = []
        liveMarkdown = ""
        start()
    }

    private func failStartup(_ message: String) {
        startupError = message
        startupMessage = "本地引擎启动失败"
        isStartingHelper = false
        helperReady = false
    }

    func readLogTail(maxBytes: Int = 5000) -> String {
        let url = AppPaths.helperLog
        guard let data = try? Data(contentsOf: url) else { return "" }
        let tail = data.suffix(maxBytes)
        return String(data: tail, encoding: .utf8) ?? ""
    }

    func shutdownSync() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        bookScan.flush()
        CameraPanelController.shared.close()
        BookScanPanelController.shared.close()
        BookHistoryPanelController.shared.close()
        BookDocumentPanelController.shared.close()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        if let p = helperProcess, p.isRunning {
            send(["command": "shutdown"])
            let deadline = Date().addingTimeInterval(2.0)
            while p.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if p.isRunning {
                p.terminate()
                usleep(300_000)
            }
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
        }
        helperProcess = nil
        try? stderrHandle?.close()
        stderrHandle = nil
    }

    // MARK: Protocol transport

    func send(_ object: [String: Any]) {
        guard let p = helperProcess, p.isRunning else { return }
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: []) else { return }
        data.append(0x0A)
        try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
    }

    private func consumeStdout(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newline)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            guard !lineData.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
            handleEvent(obj)
        }
    }

    private func int64(_ any: Any?) -> Int64 {
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String, let v = Int64(s) { return v }
        return 0
    }
    private func int(_ any: Any?) -> Int {
        Int(int64(any))
    }
    private func double(_ any: Any?) -> Double {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String, let v = Double(s) { return v }
        return 0
    }
    private func bool(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String { return s == "true" || s == "1" }
        return false
    }
    private func string(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    private func handleEvent(_ obj: [String: Any]) {
        guard let type = obj["type"] as? String else { return }
        if bookScan.handleHelperEvent(obj) { return }
        switch type {
        case "status_result":
            applyStatus(obj)
        case "download_progress", "component_done":
            handleDownloadEvent(obj, type: type)
        case "job_started":
            let kind = string(obj["kind"])
            if kind == "download" {
                isDownloading = true
                isCancelling = false
                downloadError = nil
                downloadCompleted = 0
                downloadTotal = 0
                downloadMessage = "正在下载模型…"
                downloadPhase = "start"
            } else if kind == "process" {
                isProcessing = true
                isCancelling = false
                processError = nil
                showResultModal = false
                processPhase = "starting"
                processStatus = "正在准备…"
                totalPages = 0
                completedPages = 0
                pages = []
                liveMarkdown = ""
                finalResult = nil
            }
        case "status":
            let phase = string(obj["phase"])
            let message = string(obj["message"])
            let jobID = obj["job_id"] as? String
            if isProcessing && !message.isEmpty && (currentJobID == nil || jobID == currentJobID) {
                processPhase = phase
                processStatus = message
            }
        case "progress":
            if isDownloading { return }
            if let t = obj["total"], int(t) > 0 { totalPages = int(t) }
            if let msg = obj["message"] as? String, !msg.isEmpty {
                processStatus = msg
            }
            if let phase = obj["phase"] as? String { processPhase = phase }
            if let page = obj["page"], int(page) > 0 {
                completedPages = max(completedPages, int(page) - 1)
            }
        case "page_done":
            let page = int(obj["page"])
            let total = int(obj["total"])
            let elapsed = double(obj["elapsed"])
            let md = string(obj["markdown"])
            let display = string(obj["display"])
            let outDir = string(obj["output_dir"])
            if !outDir.isEmpty { currentOutputDir = outDir }
            let item = PageResult(page: page, total: total, display: display, elapsed: elapsed, markdown: md)
            if !pages.contains(where: { $0.page == page }) {
                pages.append(item)
                pages.sort { $0.page < $1.page }
            }
            totalPages = max(total, 1)
            completedPages = max(completedPages, page)
            liveMarkdown = pages.map(\.markdown).joined(separator: "\n\n")
            processStatus = "已完成第 \(page)/\(total) 页"
            processPhase = "recognize"
        case "result":
            let md = string(obj["markdown"])
            if !md.isEmpty { liveMarkdown = md }
            let outDir = string(obj["output_dir"])
            if !outDir.isEmpty { currentOutputDir = outDir }
            finalResult = ProcessResult(
                outputDir: outDir,
                markdownPath: string(obj["markdown_path"]),
                jsonPath: string(obj["json_path"]),
                htmlPath: string(obj["html_path"]),
                pages: int(obj["pages"]),
                elapsed: double(obj["elapsed"]),
                postprocessed: bool(obj["postprocessed"]),
                profileName: string(obj["profile_name"]),
                layoutModel: string(obj["layout_model"]),
                useLayoutDetection: bool(obj["use_layout_detection"])
            )
            totalPages = max(totalPages, int(obj["pages"]))
            completedPages = totalPages
            processStatus = "解析完成"
            processPhase = "done"
        case "job_finished":
            let ok = bool(obj["ok"])
            let cancelled = bool(obj["cancelled"])
            let msg = string(obj["message"])
            isCancelling = false
            if isDownloading {
                isDownloading = false
                downloadPhase = ok ? "done" : (cancelled ? "cancelled" : "error")
                let pending = pendingProfileAfterDownload
                pendingProfileAfterDownload = nil
                if ok {
                    showToast("模型下载完成")
                    downloadProfileID = nil
                    if let pending, !pending.isEmpty {
                        selectProfile(pending)
                    } else {
                        refreshStatus()
                    }
                } else if !cancelled {
                    downloadError = msg.isEmpty ? "下载失败" : msg
                    showToast("下载失败")
                } else {
                    downloadMessage = "已取消下载"
                    refreshStatus()
                }
            }
            if isProcessing {
                isProcessing = false
                isCancelling = false
                currentJobID = nil
                if ok {
                    processStatus = "解析完成"
                    processPhase = "done"
                    selectedTab = .workspace
                    if finalResult != nil { showResultModal = true }
                    refreshStatus()
                } else if cancelled {
                    processStatus = "已取消"
                    processPhase = "cancelled"
                    resetPrewarmState()
                    if modelOn { requestModelWarm() }
                    refreshStatus()
                } else {
                    processPhase = "error"
                    if processError == nil { processError = msg.isEmpty ? "处理失败" : msg }
                    resetPrewarmState()
                    if modelOn { requestModelWarm() }
                    refreshStatus()
                }
            }
        case "error":
            let message = string(obj["message"])
            if isDownloading {
                downloadError = message
                downloadPhase = "error"
            } else if isProcessing {
                processError = message
            } else {
                showToast(message)
            }
        case "warm_status":
            handleWarmStatus(obj)
        case "source_changed":
            source = string(obj["source"]).isEmpty ? source : string(obj["source"])
        case "model_stopped":
            if !modelOn { resetPrewarmState() }
        case "profile_changed":
            let pid = string(obj["profile"])
            if !pid.isEmpty { activeProfileID = pid }
            modelOn = false
            modelError = nil
            resetPrewarmState()
            refreshStatus()
        case "temp_cleared":
            isClearingTemp = false
            modelOn = false
            modelError = nil
            resetPrewarmState()
            showToast("临时缓存已清理")
            refreshStatus()
        case "downloads_deleted":
            showToast("未完成的下载已删除")
            refreshStatus()
        case "component_deleted":
            showToast("模型已删除")
            modelOn = false
            modelError = nil
            hasPromptedMissingModel = false
            resetPrewarmState()
            refreshStatus()
        case "shutting_down":
            break
        case "pong":
            break
        default:
            break
        }
    }

    private func applyStatus(_ obj: [String: Any]) {
        helperReady = true
        isStartingHelper = false
        startupError = nil
        source = string(obj["source"]).isEmpty ? "cn" : string(obj["source"])
        if let rawProfiles = obj["profiles"] as? [[String: Any]] {
            profiles = rawProfiles.map { p in
                ModelProfile(
                    id: string(p["id"]),
                    name: string(p["name"]),
                    badge: string(p["badge"]),
                    pipelineVersion: string(p["pipeline_version"]),
                    vlm: string(p["vlm"]),
                    layout: string(p["layout"]),
                    layoutModelName: string(p["layout_model_name"]),
                    postprocess: p["postprocess"] as? String,
                    supportsLayoutDeform: bool(p["supports_layout_deform"]),
                    speed: string(p["speed"]),
                    accuracy: string(p["accuracy"]),
                    quantization: string(p["quantization"]),
                    note: string(p["note"]),
                    recommended: bool(p["recommended"]),
                    components: (p["components"] as? [Any])?.map { string($0) } ?? [],
                    installed: bool(p["installed"]),
                    missing: (p["missing"] as? [Any])?.map { string($0) } ?? [],
                    totalBytes: int64(p["total_bytes"]),
                    installedBytes: int64(p["installed_bytes"])
                )
            }
        }
        let active = string(obj["profile"])
        if !active.isEmpty { activeProfileID = active }
        else if let first = profiles.first(where: { $0.recommended })?.id ?? profiles.first?.id {
            activeProfileID = first
        }
        if let rawModels = obj["models"] as? [String: Any] {
            var parsed: [String: ModelComponent] = [:]
            for (key, value) in rawModels {
                guard let m = value as? [String: Any] else { continue }
                let title = string(m["title"])
                parsed[key] = ModelComponent(
                    id: key,
                    title: title.isEmpty ? key : title,
                    installed: bool(m["installed"]),
                    source: m["source"] as? String,
                    installedAt: m["installed_at"] as? String,
                    expectedBytes: int64(m["expected_bytes"]),
                    path: string(m["path"])
                )
            }
            models = parsed
        }
        if let rawUsage = obj["usage"] as? [String: Any] {
            usage = UsageStats(
                total: int64(rawUsage["total"]),
                models: int64(rawUsage["models"]),
                downloads: int64(rawUsage["downloads"]),
                paddlex: int64(rawUsage["paddlex"]),
                hf: int64(rawUsage["hf"]),
                modelscope: int64(rawUsage["modelscope"]),
                cache: int64(rawUsage["cache"]),
                temp: int64(rawUsage["temp"]),
                logs: int64(rawUsage["logs"]),
                outputs: int64(rawUsage["outputs"]),
                files: int(rawUsage["files"])
            )
        }
        if let p = obj["packages"] as? [String: Any] {
            var parsed: [String: [String: String]] = [:]
            for (env, value) in p {
                if let d = value as? [String: Any] {
                    parsed[env] = d.reduce(into: [:]) { $0[$1.key] = string($1.value) }
                }
            }
            packageVersions = parsed
        }
        if let profile = activeProfile, !profile.supportsLayoutDeform {
            options.useLayoutDeform = false
        }
        let serverSeqs = int(obj["server_num_seqs"])
        let serverPrewarmed = bool(obj["prewarmed"]) && serverSeqs == options.maxConcurrency
        if modelOn && serverPrewarmed {
            isPrewarming = false
            isPrewarmed = true
            modelError = nil
            prewarmMessage = "模型已就绪"
            prewarmRequestedKey = prewarmKey
        } else if !modelOn {
            resetPrewarmState()
        } else if !requiredModelsReady {
            resetPrewarmState()
        }
        // 模型不再自动预热：只有用户在工作台打开模型开关时才发送 prepare。
        maybePromptForMissingModel()
        if isModelReady { bookScan.pumpQueueIfNeeded() }
    }

    private func handleDownloadEvent(_ obj: [String: Any], type: String) {
        if type == "component_done" {
            let comp = string(obj["component"])
            downloadMessage = "\(displayName(for: comp)) 已安装"
            return
        }
        downloadComponent = string(obj["component"])
        downloadPhase = string(obj["phase"])
        downloadCompleted = int64(obj["overall_completed"])
        downloadTotal = int64(obj["overall_total"])
        downloadFile = string(obj["current_file"])
        let message = string(obj["message"])
        if !message.isEmpty {
            downloadMessage = message
        } else if downloadPhase == "download" {
            if let m = models[downloadComponent] {
                downloadMessage = "正在下载 \(m.displayTitle)…"
            } else {
                downloadMessage = "正在下载模型…"
            }
        } else if downloadPhase == "verify" {
            downloadMessage = "正在校验 \(downloadFile)…"
        } else if downloadPhase == "extract" {
            downloadMessage = "正在解压后处理模型…"
        } else if downloadPhase == "done" {
            downloadMessage = "安装完成"
        }
    }

    private func displayName(for key: String) -> String {
        models[key]?.displayTitle ?? key
    }

    // MARK: Actions

    func refreshStatus() {
        send(["command": "status"])
    }

    private func resetPrewarmState() {
        isPrewarming = false
        isPrewarmed = false
        prewarmMessage = ""
        prewarmRequestedKey = nil
    }

    // MARK: Model on/off

    /// Warm the currently selected model on explicit user request (toggle ON).
    private func requestModelWarm() {
        guard helperReady, requiredModelsReady, modelOn, !isDownloading else { return }
        guard !isPrewarming else { return }
        isPrewarming = true
        isPrewarmed = false
        prewarmMessage = "正在启动模型…"
        prewarmRequestedKey = prewarmKey
        send([
            "command": "prepare",
            "profile_id": activeProfileID,
            "source": source,
            "max_concurrency": options.maxConcurrency
        ])
    }

    func startModel() {
        guard helperReady else {
            showToast("本地引擎正在准备，请稍候")
            return
        }
        guard requiredModelsReady else {
            showToast("请先在模型页下载当前模型方案")
            selectedTab = .models
            return
        }
        guard !isDownloading else {
            showToast("模型正在下载，请稍候")
            return
        }
        guard !isProcessing && !bookJobRunning else {
            showToast("正在解析，暂不能切换模型")
            return
        }
        guard !(modelOn && (isPrewarming || isPrewarmed)) else { return }
        modelError = nil
        modelOn = true
        resetPrewarmState()
        isPrewarming = true
        prewarmMessage = "正在启动模型…"
        prewarmRequestedKey = prewarmKey
        send([
            "command": "prepare",
            "profile_id": activeProfileID,
            "source": source,
            "max_concurrency": options.maxConcurrency
        ])
    }

    func stopModel() {
        guard !isProcessing && !bookJobRunning else {
            showToast("正在解析，暂不能关闭模型")
            return
        }
        modelOn = false
        modelError = nil
        resetPrewarmState()
        prewarmMessage = ""
        send(["command": "stop_model"])
    }

    func toggleModel() {
        if modelOn { stopModel() } else { startModel() }
    }

    private func handleWarmStatus(_ obj: [String: Any]) {
        let phase = string(obj["phase"])
        let message = string(obj["message"])
        let profileID = string(obj["profile"])
        if phase != "prewarming" && !profileID.isEmpty && profileID != activeProfileID {
            return
        }
        if !modelOn {
            isPrewarming = false
            isPrewarmed = false
            return
        }
        if !message.isEmpty { prewarmMessage = message }
        switch phase {
        case "prewarming":
            isPrewarming = true
            isPrewarmed = false
            modelError = nil
        case "ready":
            isPrewarming = false
            isPrewarmed = true
            modelError = nil
            prewarmRequestedKey = prewarmKey
            bookScan.pumpQueueIfNeeded()
        case "skipped":
            // A cancelled warm-up can emit `skipped` after the user has already
            // toggled the model back on; ignore it while a new start is pending.
            if !modelOn {
                isPrewarming = false
                isPrewarmed = false
                prewarmRequestedKey = nil
            }
        case "error":
            isPrewarming = false
            isPrewarmed = false
            modelOn = false
            modelError = message.isEmpty ? "模型启动失败" : message
            prewarmRequestedKey = nil
            showToast("模型启动失败")
        default:
            break
        }
    }

    func setSource(_ newSource: String) {
        let s = newSource == "global" ? "global" : "cn"
        source = s
        send(["command": "set_source", "source": s])
    }

    func downloadAll() {
        guard !isDownloading, !isProcessing, !bookJobRunning, helperReady else { return }
        guard let profile = activeProfile else { return }
        let missing = profile.missing
        guard !missing.isEmpty else {
            showToast("当前方案的模型已安装")
            return
        }
        isCancelling = false
        downloadError = nil
        downloadCompleted = 0
        downloadTotal = profile.missingBytes > 0 ? profile.missingBytes : 1
        downloadProfileID = profile.id
        pendingProfileAfterDownload = nil
        downloadMessage = "准备下载 \(profile.name)…"
        send(["command": "download", "source": source, "components": missing])
    }

    func downloadProfile(_ profile: ModelProfile) {
        guard !isDownloading, !isProcessing, !bookJobRunning, helperReady else { return }
        if profile.installed {
            selectProfile(profile.id)
            return
        }
        let missing = profile.missing
        guard !missing.isEmpty else {
            selectProfile(profile.id)
            return
        }
        isCancelling = false
        downloadError = nil
        downloadCompleted = 0
        downloadTotal = profile.missingBytes > 0 ? profile.missingBytes : 1
        downloadProfileID = profile.id
        pendingProfileAfterDownload = profile.id
        downloadMessage = "准备下载 \(profile.name)…"
        send(["command": "download", "source": source, "components": missing])
    }

    func selectProfile(_ id: String) {
        guard !isProcessing, !isDownloading, !bookJobRunning else { return }
        guard profiles.contains(where: { $0.id == id }) else { return }
        if id == activeProfileID {
            refreshStatus()
            return
        }
        let wasActive = modelOn
        activeProfileID = id
        if let profile = profiles.first(where: { $0.id == id }), !profile.supportsLayoutDeform {
            options.useLayoutDeform = false
        }
        modelOn = false
        modelError = nil
        resetPrewarmState()
        send(["command": "set_profile", "profile_id": id])
        if wasActive {
            showToast("已切换模型方案；请在工作台顶部重新启动模型")
        }
    }

    func setMaxConcurrency(_ value: Int) {
        let v = max(1, min(4, value))
        guard v != options.maxConcurrency else { return }
        guard !isProcessing, !isDownloading, !isPrewarming, !bookJobRunning else { return }
        options.maxConcurrency = v
        if modelOn && helperReady && requiredModelsReady {
            resetPrewarmState()
            requestModelWarm()
        } else {
            resetPrewarmState()
        }
    }

    func downloadComponent(_ id: String) {
        guard !isDownloading, !isProcessing, !bookJobRunning, helperReady else { return }
        isCancelling = false
        downloadError = nil
        downloadCompleted = 0
        downloadTotal = 1
        downloadProfileID = nil
        pendingProfileAfterDownload = nil
        downloadMessage = "准备下载 \(displayName(for: id))…"
        send(["command": "download", "source": source, "components": [id]])
    }

    func deleteComponent(_ id: String) {
        guard !isDownloading, !isProcessing, !bookJobRunning else { return }
        send(["command": "delete_component", "component": id])
    }

    func cancelCurrentJob() {
        guard isDownloading || isProcessing else { return }
        isCancelling = true
        if isProcessing { processStatus = "正在取消…" }
        send(["command": "cancel"])
    }

    func clearTemp() {
        guard helperReady, !isProcessing, !isDownloading, !bookJobRunning else { return }
        isClearingTemp = true
        if modelOn {
            modelOn = false
            resetPrewarmState()
        }
        send(["command": "clear_temp"])
    }

    func deleteIncompleteDownloads() {
        guard helperReady, !isProcessing, !isDownloading, !bookJobRunning else { return }
        send(["command": "delete_downloads"])
    }

    func openCamera() {
        guard !isProcessing, !isDownloading, !bookJobRunning, !isUninstalling else { return }
        showCameraSheet = true
        CameraPanelController.shared.show(app: self)
    }

    func acceptCapturedImage(_ url: URL) {
        guard helperReady, requiredModelsReady, !isDownloading, !isProcessing else {
            try? FileManager.default.removeItem(at: url)
            showToast("当前无法开始识别，请稍后重试")
            return
        }
        guard modelOn, isPrewarmed else {
            try? FileManager.default.removeItem(at: url)
            showToast("请先在工作台顶部启动模型并等待就绪")
            return
        }
        setSelectedFile(url)
        inputSourceKind = .camera
        selectedTab = .workspace
        showToast("已拍照，开始识别")
        startProcessing()
    }

    private func discardTemporaryCaptureIfNeeded() {
        guard let current = selectedFileURL else { return }
        let currentPath = current.standardizedFileURL.path
        let captureDir = AppPaths.dataRoot.appendingPathComponent("temp/captures", isDirectory: true).standardizedFileURL.path
        if currentPath.hasPrefix(captureDir + "/") {
            try? FileManager.default.removeItem(at: current)
        }
    }

    func chooseFile() {
        guard !isProcessing, !isDownloading else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "选择要解析的 PDF 或图片"
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .webP, .tiff, .bmp]
        if panel.runModal() == .OK, let url = panel.url {
            setSelectedFile(url)
        }
    }

    func setSelectedFile(_ url: URL) {
        guard !isProcessing else { return }
        if selectedFileURL?.standardizedFileURL != url.standardizedFileURL {
            discardTemporaryCaptureIfNeeded()
        }
        selectedFileURL = url
        inputSourceKind = .file
        finalResult = nil
        currentOutputDir = nil
        processError = nil
        showResultModal = false
        pages = []
        completedPages = 0
        totalPages = 0
        liveMarkdown = ""
        processStatus = ""
    }

    func clearSelectedFile() {
        guard !isProcessing else { return }
        discardTemporaryCaptureIfNeeded()
        selectedFileURL = nil
        inputSourceKind = .none
        finalResult = nil
        currentOutputDir = nil
        processError = nil
        showResultModal = false
        pages = []
        completedPages = 0
        totalPages = 0
        liveMarkdown = ""
        processStatus = ""
    }

    private func defaultOutputDirectory(for input: URL) -> URL {
        let root = AppPaths.dataRoot.appendingPathComponent("outputs", isDirectory: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let rawStem = input.deletingPathExtension().lastPathComponent
        let safeStem = rawStem.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        var candidate = root.appendingPathComponent("\(stamp)-\(safeStem)", isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(stamp)-\(safeStem)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    func openBookScanner(sessionID: String? = nil) {
        guard !isProcessing, !isDownloading, !isUninstalling else { return }
        BookScanPanelController.shared.show(app: self, sessionID: sessionID)
    }

    func openBookHistory() {
        guard !isUninstalling else { return }
        BookHistoryPanelController.shared.show(app: self)
    }

    func startProcessing() {
        guard !bookJobRunning else {
            showToast("整书扫描正在识别页面，请稍候")
            return
        }
        guard let input = selectedFileURL, canProcess else { return }
        let output = defaultOutputDirectory(for: input)
        let jobID = UUID().uuidString.lowercased()
        currentJobID = jobID
        currentOutputDir = output.path
        pages = []
        completedPages = 0
        totalPages = 0
        liveMarkdown = ""
        finalResult = nil
        processError = nil
        showResultModal = false
        isProcessing = true
        isCancelling = false
        processStatus = "正在准备…"
        processPhase = "starting"
        let opts: [String: Any] = [
            "use_layout_detection": options.useLayoutDetection,
            "use_chart_recognition": options.useChartRecognition,
            "use_seal_recognition": options.useSealRecognition,
            "use_layout_deform": options.useLayoutDeform,
            "merge_pages": options.mergePages,
            "render_scale": options.renderScale,
            "max_concurrency": options.maxConcurrency
        ]
        send([
            "command": "process",
            "job_id": jobID,
            "input_path": input.path,
            "output_dir": output.path,
            "source": source,
            "profile_id": activeProfileID,
            "options": opts
        ])
    }

    /// Persist user edits from the result window. The Markdown preview updates
    /// immediately and the editable HTML export is regenerated asynchronously.
    func saveEditedMarkdown(_ text: String) {
        liveMarkdown = text
        guard let result = finalResult, !result.outputDir.isEmpty else { return }
        let dir = URL(fileURLWithPath: result.outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let markdownURL = result.markdownPath.isEmpty
            ? dir.appendingPathComponent("result.md")
            : URL(fileURLWithPath: result.markdownPath)
        do {
            let payload = text.hasSuffix("\n") ? text : text + "\n"
            try payload.write(to: markdownURL, atomically: true, encoding: .utf8)
        } catch {
            showToast("保存编辑失败：\(error.localizedDescription)")
            return
        }
        let htmlURL = result.htmlPath.isEmpty
            ? dir.appendingPathComponent("result.html")
            : URL(fileURLWithPath: result.htmlPath)
        let engine = [result.profileName, result.layoutModel].filter { !$0.isEmpty }.joined(separator: " · ")
        let title = selectedFileURL?.deletingPathExtension().lastPathComponent ?? "PaddleOCR 文档"
        finalResult = ProcessResult(
            outputDir: result.outputDir,
            markdownPath: markdownURL.path,
            jsonPath: result.jsonPath,
            htmlPath: htmlURL.path,
            pages: result.pages,
            elapsed: result.elapsed,
            postprocessed: result.postprocessed,
            profileName: result.profileName,
            layoutModel: result.layoutModel,
            useLayoutDetection: result.useLayoutDetection
        )
        BookExportService.regenerateHTML(
            markdownPath: markdownURL,
            baseDir: dir,
            output: htmlURL,
            engine: engine.isEmpty ? "PaddleOCR-VL" : engine,
            pages: result.pages,
            elapsed: result.elapsed,
            title: title
        )
        showToast("已保存编辑")
    }

    func copyMarkdown() {
        let text = liveMarkdown
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("已复制 Markdown")
    }

    func exportMarkdown() {
        guard !liveMarkdown.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let base = selectedFileURL?.deletingPathExtension().lastPathComponent ?? "result"
        panel.nameFieldStringValue = "\(base).md"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try liveMarkdown.write(to: url, atomically: true, encoding: .utf8)
                showToast("已导出 Markdown")
            } catch {
                showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    func exportHTML() {
        guard let htmlPath = finalResult?.htmlPath, FileManager.default.fileExists(atPath: htmlPath) else {
            showToast("当前结果没有 HTML 文件")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        let base = selectedFileURL?.deletingPathExtension().lastPathComponent ?? "result"
        panel.nameFieldStringValue = "\(base).html"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try FileManager.default.copyItem(at: URL(fileURLWithPath: htmlPath), to: url)
                showToast("已导出自包含 HTML")
            } catch {
                showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    func openHTMLInBrowser() {
        guard let htmlPath = finalResult?.htmlPath, FileManager.default.fileExists(atPath: htmlPath) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: htmlPath))
    }

    func openDataFolder() {
        let url = AppPaths.dataRoot
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func revealOutputFolder() {
        guard let path = finalResult?.outputDir else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: Missing model prompt

    private func maybePromptForMissingModel() {
        guard helperReady, !requiredModelsReady, !isDownloading, !hasPromptedMissingModel else { return }
        hasPromptedMissingModel = true
        showMissingModelPrompt = true
    }

    func dismissMissingModelPrompt() {
        showMissingModelPrompt = false
    }

    func goDownloadModel() {
        showMissingModelPrompt = false
        selectedTab = .models
        NSApp.windows.first(where: { $0.title == "PaddleOCR" })?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Word / PDF export

    private func markExportStatus(_ text: String, clearAfter seconds: Double? = nil) {
        exportStatusTask?.cancel()
        exportStatus = text
        if let seconds {
            exportStatusTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.exportStatus = ""
            }
        }
    }

    private func exportBaseName() -> String {
        selectedFileURL?.deletingPathExtension().lastPathComponent ?? "result"
    }

    func exportWord() {
        exportDocument(format: "docx")
    }

    func exportPDF() {
        exportDocument(format: "pdf")
    }

    private func exportDocument(format: String) {
        guard let result = finalResult, result.pages > 0, !result.outputDir.isEmpty else {
            showToast("当前没有可导出的解析结果")
            return
        }
        guard exportStatus.isEmpty else { return }
        let label = format == "docx" ? "Word" : "PDF"
        let ext = format == "docx" ? "docx" : "pdf"

        let panel = NSSavePanel()
        if format == "pdf" {
            panel.allowedContentTypes = [.pdf]
        } else {
            panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        }
        panel.nameFieldStringValue = "\(exportBaseName()).\(ext)"
        panel.title = "导出为 \(label)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        var markdownPath = result.markdownPath
        if markdownPath.isEmpty || !FileManager.default.fileExists(atPath: markdownPath) {
            let fallback = URL(fileURLWithPath: result.outputDir).appendingPathComponent("result.md")
            do {
                try FileManager.default.createDirectory(at: URL(fileURLWithPath: result.outputDir), withIntermediateDirectories: true)
                try liveMarkdown.write(to: fallback, atomically: true, encoding: .utf8)
                markdownPath = fallback.path
            } catch {
                showToast("无法准备导出内容：\(error.localizedDescription)")
                return
            }
        }

        let python = AppPaths.docPython.path
        let script = AppPaths.helperDir.appendingPathComponent("doc_export.py").path
        guard FileManager.default.fileExists(atPath: python), FileManager.default.fileExists(atPath: script) else {
            showToast("导出组件缺失，请重新安装完整的 PaddleOCR 应用")
            return
        }

        let engine = [result.profileName, result.layoutModel].filter { !$0.isEmpty }.joined(separator: " · ")
        let outputPath = url.path
        let title = selectedFileURL?.deletingPathExtension().lastPathComponent ?? "PaddleOCR 文档"
        markExportStatus("正在导出 \(label)…")
        showToast("正在导出 \(label)…")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [
                script,
                "--format", format,
                "--input", markdownPath,
                "--base-dir", result.outputDir,
                "--output", outputPath,
                "--engine", engine,
                "--pages", "\(result.pages)",
                "--elapsed", String(format: "%.2f", result.elapsed),
                "--title", title
            ]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env["PYTHONNOUSERSITE"] = "1"
            process.environment = env
            let errorPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errorPipe

            do {
                try process.run()
                process.waitUntilExit()
                let errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ok = process.terminationStatus == 0 && FileManager.default.fileExists(atPath: outputPath)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok {
                        self.markExportStatus("已导出 \(label)", clearAfter: 2.6)
                        self.showToast("已导出 \(label)")
                    } else {
                        let reason = errText.split(separator: "\n").last.map(String.init) ?? "未知错误"
                        self.markExportStatus("导出失败", clearAfter: 3.0)
                        self.showToast("导出 \(label) 失败：\(reason)")
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.markExportStatus("导出失败", clearAfter: 3.0)
                    self.showToast("导出 \(label) 失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func uninstallEverything() {
        guard !isUninstalling, !bookJobRunning else { return }
        isUninstalling = true
        uninstallMessage = "正在停止本地引擎并清理数据…"
        shutdownSync()
        let dataRoot = AppPaths.dataRoot
        DispatchQueue.global(qos: .userInitiated).async {
            let report = UninstallLogic.uninstall(dataRoot: dataRoot, moveMainApp: true, terminateApp: false)
            DispatchQueue.main.async {
                UninstallLogic.finalCleanup()
                self.uninstallMessage = report.message
                if report.failed.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        UninstallLogic.finalCleanup()
                        exit(0)
                    }
                } else {
                    self.isUninstalling = false
                    self.toast = "部分项目未能清除，请查看提示"
                }
            }
        }
    }
}
