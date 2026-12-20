import SwiftUI
import AppKit
import Shared

final class UninstallerDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        UninstallLogic.scheduleOwnCleanupAfterExit()
    }
}

@main
struct PaddleOCRUninstallerApp: App {
    @NSApplicationDelegateAdaptor(UninstallerDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("卸载 PaddleOCR") {
            UninstallerView()
                .frame(width: 560, height: 520)
                .ignoresSafeArea()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

private enum UninstallPhase {
    case idle, running, done, failed
}

private struct UninstallerView: View {
    @State private var phase: UninstallPhase = .idle
    @State private var report: UninstallReport?
    @State private var errorMessage = ""
    @State private var showConfirm = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color(red: 0.94, green: 0.96, blue: 1.0).opacity(0.55)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(phase == .running)
                }
                .padding(.top, 14)
                .padding(.trailing, 16)

                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.08, green: 0.46, blue: 1.0), Color(red: 0.43, green: 0.32, blue: 0.96)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 78, height: 78)
                        .shadow(color: Color.blue.opacity(0.25), radius: 16, x: 0, y: 8)
                    Image(systemName: "trash.fill")
                        .font(.system(size: 31, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("卸载 PaddleOCR")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("清除本机全部模型、缓存、日志与配置")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                content
                    .padding(.horizontal, 28)

                Spacer(minLength: 8)
                footer
                    .padding(.horizontal, 28)
                    .padding(.bottom, 22)
            }
        }
        .alert("确认卸载 PaddleOCR？", isPresented: $showConfirm) {
            Button("取消", role: .cancel) {}
            Button("卸载并清除", role: .destructive) { uninstall() }
        } message: {
            Text("将删除 \(AppPaths.humanBytes(UninstallLogic.totalSize())) 数据，并把 PaddleOCR.app 移到废纸篓。此操作不可撤销。")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .idle:
            VStack(alignment: .leading, spacing: 12) {
                infoRow(icon: "cube.fill", title: "本地模型", value: "PaddleOCR-VL-1.8 + PP-DocLayoutV4")
                infoRow(icon: "internaldrive.fill", title: "数据目录", value: AppPaths.dataRoot.path, mono: true)
                infoRow(icon: "trash.fill", title: "将释放空间", value: AppPaths.humanBytes(UninstallLogic.totalSize()))
                Text("只会删除 PaddleOCR 自己创建的文件；不会触碰你的原文档、下载文件或其他应用。若 PaddleOCR 正在运行，卸载器会先停止它的本地引擎。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(18)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.8))

        case .running:
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("正在停止本地引擎并清理数据…")
                    .font(.system(size: 14, weight: .semibold))
                Text("模型文件较大，删除通常只需几秒。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

        case .done:
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.green)
                Text("卸载完成")
                    .font(.system(size: 17, weight: .bold))
                Text(report?.message ?? "已清除全部数据。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if let report, !report.failed.isEmpty {
                    ScrollView {
                        Text(report.failed.joined(separator: "\n"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                }
                if let report {
                    Text("释放 \(AppPaths.humanBytes(report.freedBytes))")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 16)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

        case .failed:
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text("卸载未完全成功")
                    .font(.system(size: 16, weight: .bold))
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if phase == .idle {
                Button("取消") { NSApp.terminate(nil) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("卸载并清除全部数据…") { showConfirm = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(.red)
            } else if phase == .running {
                Spacer()
                Button("正在清理…") {}
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(true)
            } else {
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func infoRow(icon: String, title: String, value: String, mono: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.blue)
                .frame(width: 24, height: 24)
                .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: mono ? 10.5 : 12, weight: .medium, design: mono ? .monospaced : .default))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func uninstall() {
        phase = .running
        let dataRoot = AppPaths.dataRoot
        DispatchQueue.global(qos: .userInitiated).async {
            let result = UninstallLogic.uninstall(dataRoot: dataRoot, moveMainApp: true)
            DispatchQueue.main.async {
                report = result
                if result.failed.isEmpty {
                    phase = .done
                    UninstallLogic.moveSelfToTrashIfInstalled()
                } else {
                    errorMessage = result.message
                    phase = .failed
                }
            }
        }
    }
}
