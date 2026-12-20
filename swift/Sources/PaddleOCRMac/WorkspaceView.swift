import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Shared

struct WorkspaceView: View {
    @EnvironmentObject private var app: AppState
    @State private var isTargeted = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if app.startupError != nil {
                    StartupErrorBanner()
                }

                ModelToggleCard()

                HStack(alignment: .top, spacing: 8) {
                    FileModeCard(isTargeted: $isTargeted)
                    CameraModeCard()
                }

                BookScanModeCard(manager: app.bookScan)

                OptionsCard()

                ParseControlArea()
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Engine error

private struct StartupErrorBanner: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("本地引擎未能启动")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.appLabel)
                Text("查看日志或重新安装完整的 PaddleOCR 应用。")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Button("重试") { app.retryStart() }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.8)
        )
    }
}

// MARK: - Model power toggle

private struct ModelToggleCard: View {
    @EnvironmentObject private var app: AppState

    private var canToggle: Bool {
        app.helperReady && !app.isProcessing && !app.isDownloading && !app.bookJobRunning
    }

    private var toggleLabel: String {
        if !app.helperReady { return "未启动" }
        if !app.requiredModelsReady { return "去下载" }
        if app.modelOn {
            if app.isPrewarming || !app.isPrewarmed { return "启动中…" }
            return "已就绪"
        }
        if let err = app.modelError, !err.isEmpty { return "重试" }
        return "未启动"
    }

    private var subtitle: String {
        if let err = app.modelError, !err.isEmpty, !app.modelOn {
            return "启动失败：\(err)"
        }
        if !app.helperReady {
            return app.startupError == nil ? "正在准备本地引擎…" : "本地引擎异常"
        }
        if !app.requiredModelsReady {
            return "当前模型方案未下载，点右侧「去下载」选择并下载模型"
        }
        if app.isDownloading {
            return "正在下载模型，完成后回到这里启动"
        }
        if app.modelOn {
            if app.isPrewarming || !app.isPrewarmed {
                return "正在加载 \(app.activeProfileName) 并预热，请稍候…"
            }
            return "\(app.activeProfileName) · \(AppPaths.humanBytes(app.usage.models)) · 已就绪"
        }
        return "\(app.activeProfileName) · \(AppPaths.humanBytes(app.usage.models))"
    }

    private var subtitleColor: Color {
        if app.modelError != nil || app.startupError != nil { return .orange }
        if app.modelOn && app.isPrewarmed { return .appTeal }
        return .appSecondary
    }

    var body: some View {
        HStack(spacing: 7) {
            IconTile(
                systemName: "bolt.fill",
                size: 28,
                colors: app.modelOn ? [.appAccent, .appIndigo] : [Color.gray.opacity(0.62), Color.gray.opacity(0.45)]
            )
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("本地模型")
                        .font(.system(size: 12.3, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    if app.isPrewarming {
                        ProgressView().controlSize(.small).scaleEffect(0.58).frame(width: 9, height: 9)
                    }
                    if app.isPrewarmed && app.modelOn {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.appTeal)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 9.2))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            ModelPowerToggle(
                isOn: app.modelOn,
                isBusy: app.modelOn && (app.isPrewarming || !app.isPrewarmed),
                label: toggleLabel,
                enabled: canToggle
            ) {
                app.toggleModel()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.appCard.opacity(0.92))
                .shadow(color: .black.opacity(0.045), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    app.modelOn ? Color.appAccent.opacity(0.30) : Color.appSeparator.opacity(0.55),
                    lineWidth: 0.8
                )
        )
    }
}

private struct ModelPowerToggle: View {
    let isOn: Bool
    let isBusy: Bool
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(
                            isOn
                            ? AnyShapeStyle(LinearGradient(colors: [.appAccent, .appTeal], startPoint: .leading, endPoint: .trailing))
                            : AnyShapeStyle(Color.appSeparator.opacity(0.38))
                        )
                        .frame(width: 36, height: 22)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.48)
                            .frame(width: 10, height: 10)
                    }
                }
                .animation(.snappy(duration: 0.22), value: isOn)

                Text(label)
                    .font(.system(size: 9.6, weight: .semibold, design: .rounded))
                    .foregroundStyle(isOn ? Color.appAccent : Color.appSecondary)
                    .lineLimit(1)
            }
            .padding(.leading, 4)
            .padding(.trailing, 7)
            .frame(height: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(isOn ? Color.appAccent.opacity(0.10) : Color.appBackground.opacity(0.62))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isOn ? Color.appAccent.opacity(0.26) : Color.appSeparator.opacity(0.65),
                        lineWidth: 0.8
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.56)
        .help(isOn ? "点击关闭模型并释放内存" : "点击启动模型并预热")
        .accessibilityLabel("本地模型开关")
        .accessibilityValue(isOn ? "已启动" : "未启动")
    }
}

// MARK: - Two input mode cards

private struct FileModeCard: View {
    @EnvironmentObject private var app: AppState
    @Binding var isTargeted: Bool

    private var file: URL? {
        app.inputSourceKind == .file ? app.selectedFileURL : nil
    }

    private var isActive: Bool { file != nil }

    private var bodyTitle: String {
        if let file { return file.lastPathComponent }
        return "拖入 PDF / 图片"
    }

    private var bodySubtitle: String {
        if let file {
            let size = AppPaths.humanBytes(Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            let finished = app.finalResult != nil && !app.isProcessing
            let busy = app.isProcessing && app.selectedFileURL == file
            return "\(size) · \(busy ? "正在解析" : (finished ? "解析完成" : "已选择"))"
        }
        return "或点击选择文件"
    }

    var body: some View {
        Button {
            guard !app.isProcessing, !app.isDownloading else { return }
            app.chooseFile()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    IconTile(
                        systemName: file == nil ? "arrow.up.doc.fill" : "doc.richtext.fill",
                        size: 24,
                        colors: isActive ? [.appAccent, .appIndigo] : [Color(red: 0.41, green: 0.55, blue: 0.76), Color(red: 0.53, green: 0.64, blue: 0.82)]
                    )
                    Text("上传文件")
                        .font(.system(size: 11.2, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Spacer(minLength: 1)
                    if isActive {
                        Text("当前输入")
                            .font(.system(size: 7.8, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.appAccent.opacity(0.10), in: Capsule(style: .continuous))
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(bodyTitle)
                        .font(.system(size: 11.2, weight: .semibold))
                        .foregroundStyle(Color.appLabel)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(bodySubtitle)
                        .font(.system(size: 9.2))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("PDF · PNG · JPG · WEBP · TIFF · BMP")
                    .font(.system(size: 8.2, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(isTargeted ? Color.appAccent.opacity(0.08) : Color.appCard.opacity(0.92))
                    .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isTargeted || isActive ? Color.appAccent.opacity(isTargeted ? 0.9 : 0.38) : Color.appSeparator.opacity(0.62),
                        style: StrokeStyle(lineWidth: isTargeted ? 1.6 : 0.8, dash: isActive ? [] : [5, 4])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(app.isProcessing || app.isDownloading || app.bookJobRunning)
        .overlay(alignment: .topTrailing) {
            if isActive {
                Button {
                    app.clearSelectedFile()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appSecondary.opacity(0.8))
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("移除文件")
                .disabled(app.isProcessing)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
            guard !app.isProcessing, !app.isDownloading, let provider = providers.first else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                let allowed = Set(["pdf", "png", "jpg", "jpeg", "webp", "tif", "tiff", "bmp"])
                DispatchQueue.main.async {
                    if allowed.contains(url.pathExtension.lowercased()) {
                        app.setSelectedFile(url)
                    } else {
                        app.showToast("支持 PDF、PNG、JPG、WEBP、TIFF、BMP")
                    }
                }
            }
            return true
        }
        .help("拖入文件或点击选择 · 支持 PDF、PNG、JPG、WEBP、TIFF、BMP")
    }
}

private struct CameraModeCard: View {
    @EnvironmentObject private var app: AppState

    private var isActive: Bool { app.inputSourceKind == .camera && app.selectedFileURL != nil }

    private var bodyTitle: String {
        if let url = app.selectedFileURL, isActive {
            return url.lastPathComponent
        }
        return "取景 · 拍照 · 框选"
    }

    private var bodySubtitle: String {
        if isActive {
            let finished = app.finalResult != nil && !app.isProcessing
            let busy = app.isProcessing
            return busy ? "照片正在解析" : (finished ? "照片解析完成" : "已作为当前输入")
        }
        return "内置 / 外接 / 网络视频"
    }

    var body: some View {
        Button {
            guard !app.isProcessing, !app.isDownloading else { return }
            app.openCamera()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    IconTile(
                        systemName: "camera.fill",
                        size: 24,
                        colors: [Color(red: 0.17, green: 0.58, blue: 0.58), Color(red: 0.16, green: 0.55, blue: 0.84)]
                    )
                    Text("摄像头拍照")
                        .font(.system(size: 11.2, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Spacer(minLength: 1)
                    if isActive {
                        Text("当前输入")
                            .font(.system(size: 7.8, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.appAccent.opacity(0.10), in: Capsule(style: .continuous))
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(bodyTitle)
                        .font(.system(size: 11.2, weight: .semibold))
                        .foregroundStyle(Color.appLabel)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(bodySubtitle)
                        .font(.system(size: 9.2))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("点击弹出拍照窗口 · 可编辑识别范围")
                    .font(.system(size: 8.2, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.appCard.opacity(0.92))
                    .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isActive ? Color.appAccent.opacity(0.38) : Color.appSeparator.opacity(0.62),
                        lineWidth: 0.8
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(app.isProcessing || app.isDownloading || app.bookJobRunning)
        .overlay(alignment: .topTrailing) {
            if isActive {
                Button {
                    app.clearSelectedFile()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appSecondary.opacity(0.8))
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("移除照片")
                .disabled(app.isProcessing)
            }
        }
        .help("打开摄像头拍照窗口，拍完可编辑识别范围")
    }
}

// MARK: - Whole-book scan entry

private struct BookScanModeCard: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var manager: BookScanManager

    private var activeSummary: BookSessionSummary? {
        manager.summaries.first(where: { !$0.isCompleted && $0.capturedCount > 0 })
    }

    private var subtitle: String {
        if let active = activeSummary {
            return "进行中 · \(active.title) · \(active.resolvedCount)/\(active.capturedCount) 页"
        }
        if !manager.summaries.isEmpty {
            return "\(manager.summaries.count) 本历史 · 继续扫描、查看或导出"
        }
        return "固定四角 · 连续拍页 · 自动留档"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                app.openBookScanner()
            } label: {
                HStack(spacing: 8) {
                    IconTile(systemName: "book.closed.fill", size: 30, colors: [.appAccent, .appIndigo])
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("整书扫描")
                                .font(.system(size: 12.0, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.appLabel)
                            if activeSummary != nil {
                                Text("进行中")
                                    .font(.system(size: 7.8, weight: .bold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(Color.orange.opacity(0.12), in: Capsule(style: .continuous))
                            }
                        }
                        Text(subtitle)
                            .font(.system(size: 9.0, weight: .medium))
                            .foregroundStyle(Color.appSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.appSecondary.opacity(0.68))
                }
                .padding(.leading, 8)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(app.isProcessing || app.isDownloading || app.isUninstalling)
            .help("打开整书扫描：固定四角、连续拍下一页并自动保存解析内容")

            Rectangle()
                .fill(Color.appSeparator.opacity(0.50))
                .frame(width: 0.8, height: 34)

            Button {
                app.openBookHistory()
            } label: {
                VStack(spacing: 2) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(manager.summaries.isEmpty ? Color.appSecondary : Color.appAccent)
                        if !manager.summaries.isEmpty {
                            Text("\(min(manager.summaries.count, 99))")
                                .font(.system(size: 7.2, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 3.5)
                                .frame(minWidth: 13, minHeight: 13)
                                .background(Color.appAccent, in: Capsule(style: .continuous))
                                .offset(x: 8, y: -6)
                        }
                    }
                    Text("历史")
                        .font(.system(size: 8.2, weight: .semibold))
                        .foregroundStyle(manager.summaries.isEmpty ? Color.appSecondary : Color.appLabel)
                }
                .frame(width: 54, height: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(app.isUninstalling)
            .help("打开整书历史记录")
        }
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.appCard.opacity(0.96), Color.appAccent.opacity(0.045)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    activeSummary != nil ? Color.appAccent.opacity(0.34) : Color.appSeparator.opacity(0.62),
                    lineWidth: 0.8
                )
        )
    }
}

// MARK: - Parse options

private struct OptionsCard: View {
    @EnvironmentObject private var app: AppState

    private var layoutBinding: Binding<Bool> {
        Binding(get: { app.options.useLayoutDetection }, set: { app.options.useLayoutDetection = $0 })
    }

    private var disabled: Bool { app.isProcessing || app.isDownloading || app.bookJobRunning }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("解析设置")
                    .font(.system(size: 12.2, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                PillSegmentedControl(options: [true, false], selection: layoutBinding) { enabled in
                    enabled ? "精准解析" : "极速 OCR"
                }
                .help("精准解析：按版面识别标题、表格、公式与图片。\n极速 OCR：整页识别，约快 1.8–2.0 倍，不重建表格和图片。")
                Spacer(minLength: 4)
                Button("推荐值") {
                    app.options.useLayoutDetection = true
                    app.options.useChartRecognition = false
                    app.options.useSealRecognition = false
                    app.options.useLayoutDeform = false
                    app.options.mergePages = true
                }
                .font(.system(size: 9.8, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .buttonStyle(.plain)
                .help("精准解析 + 关闭形变/图表/印章 + 跨页合并")
            }

            HStack(spacing: 5) {
                OptionChipButton(
                    icon: "perspective",
                    title: "形变",
                    isOn: app.options.useLayoutDeform,
                    disabled: disabled || !app.activeProfileSupportsDeform,
                    help: app.activeProfileSupportsDeform ? "开启页面倾斜/透视矫正（较慢）" : "当前模型方案不支持形变矫正"
                ) {
                    app.options.useLayoutDeform.toggle()
                }
                OptionChipButton(
                    icon: "chart.bar.doc.horizontal",
                    title: "图表",
                    isOn: app.options.useChartRecognition,
                    disabled: disabled,
                    help: "识别图表并转成数据（仅含图表的文档需要开启）"
                ) {
                    app.options.useChartRecognition.toggle()
                }
                OptionChipButton(
                    icon: "seal.fill",
                    title: "印章",
                    isOn: app.options.useSealRecognition,
                    disabled: disabled,
                    help: "识别印章区域与文字（仅含印章的文档需要开启）"
                ) {
                    app.options.useSealRecognition.toggle()
                }
                OptionChipButton(
                    icon: "doc.on.doc",
                    title: "跨页",
                    isOn: app.options.mergePages,
                    disabled: disabled,
                    help: "合并跨页表格、整理标题层级"
                ) {
                    app.options.mergePages.toggle()
                }
            }
            .disabled(disabled)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.appCard.opacity(0.92))
                .shadow(color: .black.opacity(0.035), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }
}

private struct OptionChipButton: View {
    let icon: String
    let title: String
    let isOn: Bool
    let disabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.4, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? Color.white : (disabled ? Color.appSecondary : Color.appLabel))
            .frame(maxWidth: .infinity)
            .frame(height: 27)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isOn ? Color.appAccent : Color.appCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isOn ? Color.clear : Color.appSeparator.opacity(0.68), lineWidth: 0.8)
            )
            .opacity(disabled ? 0.58 : 1)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Centered parse button / progress

private struct ParseControlArea: View {
    @EnvironmentObject private var app: AppState

    private var filename: String {
        app.selectedFileURL?.lastPathComponent ?? "文档"
    }

    private var hint: String {
        if app.startupError != nil { return "本地引擎异常，请先重试" }
        if !app.helperReady { return "正在准备本地引擎…" }
        if !app.requiredModelsReady { return "先在模型页下载模型，再回到这里打开模型开关" }
        if app.isDownloading { return "模型下载完成后，打开模型开关即可开始解析" }
        if app.bookJobRunning { return "整书扫描正在识别页面，请稍候" }
        if !app.modelOn { return "先启动本地模型" }
        if !app.isPrewarmed { return "模型正在启动，请稍候…" }
        if app.selectedFileURL == nil { return "选择文件或拍照后再开始解析" }
        return "解析完成后会自动弹出识别结果"
    }

    private var hintColor: Color {
        if app.startupError != nil || app.modelError != nil { return .orange }
        if app.canProcess { return .appTeal }
        return .appSecondary
    }

    var body: some View {
        VStack(spacing: 7) {
            if app.isProcessing {
                ProcessingPanel(filename: filename)
            } else {
                Button {
                    app.startProcessing()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12.5, weight: .bold))
                        Text("开始解析")
                            .font(.system(size: 12.8, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 186, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                app.canProcess
                                ? LinearGradient(colors: [.appAccent, .appAccent.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                                : LinearGradient(colors: [Color.gray.opacity(0.48), Color.gray.opacity(0.36)], startPoint: .top, endPoint: .bottom)
                            )
                    )
                    .shadow(color: app.canProcess ? Color.appAccent.opacity(0.28) : Color.clear, radius: 9, x: 0, y: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(!app.canProcess)
                .help(app.canProcess ? "开始解析（⌘↩）" : hint)
                .keyboardShortcut(.return, modifiers: [.command])

                Text(hint)
                    .font(.system(size: 9.2, weight: .medium))
                    .foregroundStyle(hintColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let result = app.finalResult {
                    Button {
                        app.showResultModal = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text.magnifyingglass")
                            Text("上次结果 · \(result.pages) 页 · \(String(format: "%.1f", result.elapsed)) 秒")
                            Text("查看")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appAccent)
                        }
                        .font(.system(size: 9.2, weight: .medium))
                        .foregroundStyle(Color.appSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("重新打开识别结果")
                }
            }

            if let error = app.processError, !app.isProcessing {
                ErrorBanner(message: error)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct ProcessingPanel: View {
    @EnvironmentObject private var app: AppState
    let filename: String

    private var phaseText: String {
        switch app.processPhase {
        case "starting": return "启动准备"
        case "starting_server", "loading_model": return "加载 MLX 模型"
        case "loading_pipeline": return "加载版面模型"
        case "render_pdf": return "渲染 PDF"
        case "recognize": return app.options.useLayoutDetection ? "版面分析 + 识别" : "整页 OCR"
        case "restructure": return "跨页整理"
        case "done": return "完成"
        case "cancelled": return "已取消"
        default: return "本地处理中"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text("正在解析 · \(filename)")
                        .font(.system(size: 11.4, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(app.processStatus.isEmpty ? "准备中…" : app.processStatus)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if app.totalPages > 0 {
                    Text("\(min(app.completedPages, app.totalPages))/\(app.totalPages) 页")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appAccent)
                        .lineLimit(1)
                }
                Button("取消") { app.cancelCurrentJob() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(app.isCancelling)
            }
            ProgressBarView(fraction: app.totalPages > 0 ? app.progressFraction : nil, height: 7)
            HStack(spacing: 6) {
                Text(phaseText)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                Spacer(minLength: 4)
                if !app.pages.isEmpty {
                    Text("已显示 \(app.pages.count) 页，仍在后台处理")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.appCard.opacity(0.92))
                .shadow(color: .black.opacity(0.035), radius: 7, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.8)
        )
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.appLabel)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.red.opacity(0.24), lineWidth: 0.8)
        )
    }
}
