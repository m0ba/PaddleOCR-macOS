import SwiftUI
import AppKit
import Shared

/// Result panel shown after a task finishes. It is hosted in its own movable
/// floating NSPanel (see `ResultPanelController`) so it can be dragged anywhere.
struct ResultModalView: View {
    @EnvironmentObject private var app: AppState
    @State private var mode = 0 // 0 = 排版预览, 1 = Markdown
    @State private var editRequest: MarkdownEditRequest?

    private var result: ProcessResult? { app.finalResult }

    private var resultSummary: String {
        guard let result else { return "等待结果" }
        let name = result.profileName.isEmpty ? "本地解析" : result.profileName
        return "\(result.pages) 页 · \(String(format: "%.1f", result.elapsed)) 秒 · \(name)"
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
        .onExitCommand { closePanel() }
        .sheet(item: $editRequest) { request in
            MarkdownEditorSheet(title: request.title, initialText: request.initialText, onSave: request.onSave)
        }
        .overlay(alignment: .bottomTrailing) {
            if !app.exportStatus.isEmpty {
                Text(app.exportStatus)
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

            IconTile(systemName: "doc.richtext.fill", size: 30, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 0) {
                Text("识别结果")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text(app.selectedFileURL?.lastPathComponent ?? "本地文档")
                    .font(.system(size: 10.3, weight: .medium))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(resultSummary)
                    .font(.system(size: 9.4, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Button {
                closePanel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 26, height: 26)
                    .background(Color.appCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.appSeparator.opacity(0.6), lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .help("关闭（结果会保留，可在工作台重新打开）")
            .accessibilityLabel("关闭识别结果")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 5) {
            PillSegmentedControl(options: [0, 1], selection: $mode) { value in
                value == 0 ? "排版预览" : "Markdown"
            }
            Spacer(minLength: 4)
            actionButton("编辑", icon: "pencil") {
                editRequest = MarkdownEditRequest(
                    title: "编辑识别内容",
                    initialText: app.liveMarkdown,
                    onSave: { app.saveEditedMarkdown($0) }
                )
            }
            .disabled(result == nil)
            .help("直接编辑 Markdown，保存后立即更新预览和后续导出")
            actionButton("复制", icon: "doc.on.doc") {
                app.copyMarkdown()
            }
            actionButton("Word", icon: "doc.text") {
                app.exportWord()
            }
            .disabled(result == nil || !app.exportStatus.isEmpty)
            .help("导出为 Word (.docx)")
            actionButton("PDF", icon: "doc.richtext") {
                app.exportPDF()
            }
            .disabled(result == nil || !app.exportStatus.isEmpty)
            .help("导出为 PDF")
            actionButton("显示文件", icon: "folder") {
                app.revealOutputFolder()
            }
            .disabled(result == nil)
            actionButton("新任务", icon: "plus") {
                closePanel()
                app.clearSelectedFile()
            }
            Menu {
                Button("导出 Markdown…") { app.exportMarkdown() }
                Button("导出自包含 HTML…") { app.exportHTML() }
                    .disabled(app.finalResult == nil)
                Divider()
                Button("在浏览器打开排版页") { app.openHTMLInBrowser() }
                    .disabled(app.finalResult == nil)
            } label: {
                actionLabel("导出", icon: "square.and.arrow.up", showChevron: true)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(result == nil)
        }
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
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.appCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.7), lineWidth: 0.7)
        )
    }

    private var previewBox: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                Text("最终文档")
                    .font(.system(size: 11.2, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                if let result, !result.layoutModel.isEmpty {
                    Text(result.layoutModel)
                        .font(.system(size: 9.4, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
                if let result, result.postprocessed {
                    StatusBadge(text: "跨页已整理", color: .appIndigo, showsDot: false)
                }
                if let result, !result.useLayoutDetection {
                    StatusBadge(text: "极速 OCR", color: .orange, showsDot: false)
                }
                Spacer(minLength: 2)
                if let result {
                    Text("\(result.pages) 页 · \(String(format: "%.1f", result.elapsed)) 秒")
                        .font(.system(size: 9.2, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
            }

            ScrollView(.vertical, showsIndicators: true) {
                if mode == 0 {
                    MarkdownDocumentView(markdown: app.liveMarkdown, baseDir: result?.outputDir ?? AppPaths.dataRoot.path)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(app.liveMarkdown.isEmpty ? "（没有可显示的文本）" : app.liveMarkdown)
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

    private func closePanel() {
        ResultPanelController.shared.close()
    }
}

// MARK: - Floating result panel

@MainActor
final class ResultPanelController {
    static let shared = ResultPanelController()
    private var panel: ResultPanel?
    private weak var app: AppState?

    private let panelSize = NSSize(width: 645, height: 600)

    func show(app: AppState) {
        self.app = app
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = ResultPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "识别结果"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true

        let host = NSHostingView(
            rootView: ResultModalView()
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

        panel.onCloseRequested = { [weak self] in
            self?.close()
        }

        let screenFrame = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        var origin: NSPoint?
        if let saved = UserDefaults.standard.string(forKey: "result.panel.origin") {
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
            let main = NSApp.windows.first(where: { $0 !== panel && $0.isVisible && $0.title == "PaddleOCR" })
            if let main {
                let mf = main.frame
                var x = mf.maxX + 12
                if x + panelSize.width > screenFrame.maxX {
                    x = mf.minX - panelSize.width - 12
                }
                if x < screenFrame.minX {
                    x = mf.midX - panelSize.width / 2
                }
                let y = min(screenFrame.maxY - panelSize.height - 8, max(screenFrame.minY + 8, mf.maxY - panelSize.height))
                origin = NSPoint(x: x.rounded(), y: y.rounded())
            } else {
                origin = NSPoint(
                    x: (screenFrame.midX - panelSize.width / 2).rounded(),
                    y: (screenFrame.midY - panelSize.height / 2).rounded()
                )
            }
        }
        panel.setFrameOrigin(origin!)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
    }

    func close() {
        if let panel {
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "result.panel.origin")
            panel.onCloseRequested = nil
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        if app?.showResultModal == true {
            app?.showResultModal = false
        }
    }
}

final class ResultPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performClose(_ sender: Any?) {
        if let onCloseRequested {
            onCloseRequested()
        } else {
            super.performClose(sender)
        }
    }
}
