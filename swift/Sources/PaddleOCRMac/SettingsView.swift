import SwiftUI
import AppKit
import Shared

struct SettingsView: View {
    @EnvironmentObject private var app: AppState

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.3"
    }

    private var modelStatusText: String {
        switch app.modelEngineStatus {
        case .helperStarting: return "正在准备本地引擎…"
        case .helperError: return "本地引擎异常"
        case .noModel: return "模型方案未下载"
        case .off: return "模型未启动（工作台顶部开关启动）"
        case .starting: return "正在启动模型…"
        case .ready: return "模型已就绪，可直接解析"
        case .processing: return "正在解析文档…"
        case .failed: return "模型启动失败"
        }
    }

    private var modelStatusColor: Color {
        switch app.modelEngineStatus {
        case .helperStarting, .noModel, .starting, .failed: return .orange
        case .helperError: return .red
        case .off: return Color.appSecondary.opacity(0.6)
        case .ready: return .appTeal
        case .processing: return .appAccent
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                PageHeader(
                    title: "设置",
                    subtitle: "性能、使用说明与卸载。",
                    trailing: AnyView(StatusBadge(text: "v\(versionText) · Apple Silicon", color: .appAccent, showsDot: false))
                )

                performanceCard
                helpCard
                aboutCard
                dangerCard
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Performance

    private var performanceCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                IconTile(systemName: "speedometer", size: 28, colors: [.appAccent, .appIndigo])
                Text("性能与引擎")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                Spacer(minLength: 3)
                Text("当前模型：\(app.activeProfileName)")
                    .font(.system(size: 8.8, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }

            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                    .frame(width: 21, height: 21)
                    .background(Color.appAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("VLM 并发")
                        .font(.system(size: 10.4, weight: .semibold))
                        .foregroundStyle(Color.appLabel)
                    Text("16 GB 推荐 2；调高可并行更多识别区域，但占用更多统一内存")
                        .font(.system(size: 8.8))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                PillSegmentedControl(
                    options: [1, 2, 3, 4],
                    selection: Binding(get: { app.options.maxConcurrency }, set: { app.setMaxConcurrency($0) }),
                    label: { "\($0)" }
                )
                .disabled(app.isProcessing || app.isDownloading || app.isPrewarming)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(Color.appBackground.opacity(0.58), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            HStack(spacing: 5) {
                Circle()
                    .fill(modelStatusColor)
                    .frame(width: 5.5, height: 5.5)
                Text(modelStatusText)
                    .font(.system(size: 9.4, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
        }
        .cardStyle(radius: 14, padding: 9)
    }

    // MARK: Help

    private var helpCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                IconTile(systemName: "questionmark.circle.fill", size: 28, colors: [.appTeal, .appAccent])
                Text("使用说明")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                Spacer()
            }

            VStack(spacing: 5) {
                HelpRow(
                    icon: "1.circle.fill",
                    title: "快速上手",
                    text: "模型页选择方案并下载 → 工作台顶部打开模型开关 → 上传文件、摄像头拍照或整书扫描 → 查看结果并导出 Markdown / HTML / Word / PDF。"
                )
                HelpRow(
                    icon: "bolt.fill",
                    title: "精准解析 vs 极速 OCR",
                    text: "纯文字通知/文章用极速 OCR，约快 1.8–2.0 倍；复杂版面、表格、公式和图片用精准解析。"
                )
                HelpRow(
                    icon: "camera.fill",
                    title: "摄像头 / 网络视频",
                    text: "支持内置、USB、连续互通和虚拟摄像头；拍照后可自由编辑识别范围。网络视频支持 HLS、HTTP MP4 或本地文件；首次使用需允许摄像头权限。"
                )
                HelpRow(
                    icon: "book.closed.fill",
                    title: "整书扫描",
                    text: "拖动四角贴合书页后点「按此范围开始扫描」，之后每翻一页点「拍下一页」。单页可重拍替换或补拍缺页；历史记录与整书导出在卡片右侧入口。"
                )
                HelpRow(
                    icon: "lock.shield.fill",
                    title: "隐私与清理",
                    text: "文档只在本机处理，不上传。整书扫描只暂存待识别裁剪页图，解析成功后立即删除；模型、历史、缓存和输出都在单一数据目录，卸载时统一清理。"
                )
            }

            Text("常见问题：首次打开被拦截请右键“打开”；日志位于数据目录的 logs 文件夹。")
                .font(.system(size: 8.7))
                .foregroundStyle(Color.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardStyle(radius: 14, padding: 9)
    }

    // MARK: About / Author

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                IconTile(systemName: "text.viewfinder", size: 32, colors: [.appAccent, .appIndigo])
                VStack(alignment: .leading, spacing: 1) {
                    Text("PaddleOCR")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Text("版本 \(versionText) · 原生 SwiftUI · 本地 AI 文档解析")
                        .font(.system(size: 8.8))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 3)
                Button("关于面板") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: "PaddleOCR",
                        .applicationVersion: versionText,
                        .credits: NSAttributedString(string: "本地文档解析 · 多模型方案 · 摄像头拍照\n整书扫描 · 后台预热 · 排版预览\n本地推理，数据不离开这台 Mac。")
                    ])
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .cardStyle(radius: 14, padding: 9)
    }

    // MARK: Uninstall

    private var dangerCard: some View {
        HStack(alignment: .center, spacing: 7) {
            IconTile(systemName: "trash.fill", size: 28, colors: [.red, .orange])
            VStack(alignment: .leading, spacing: 1) {
                Text("卸载与清除")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                Text("删除全部模型、缓存、日志、配置和输出（约 \(AppPaths.humanBytes(UninstallLogic.totalSize()))）。")
                    .font(.system(size: 9.1))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 3)
            Button {
                NotificationCenter.default.post(name: .paddleUninstall, object: nil)
            } label: {
                Label("卸载", systemImage: "trash")
            }
            .buttonStyle(DestructiveButtonStyle())
            .disabled(app.isProcessing || app.isDownloading || app.isUninstalling || app.bookJobRunning)
        }
        .cardStyle(radius: 14, padding: 9)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.18), lineWidth: 1)
        )
    }
}

private struct HelpRow: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .frame(width: 21, height: 21)
                .background(Color.appAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text(text)
                    .font(.system(size: 8.9))
                    .foregroundStyle(Color.appSecondary)
                    .lineSpacing(1.4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.appBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
