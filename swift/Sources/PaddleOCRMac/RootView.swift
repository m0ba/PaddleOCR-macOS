import SwiftUI
import Shared
import AppKit

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @State private var showUninstallConfirm = false

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 0) {
                AppTopBar()
                AppTabBar()
                Rectangle()
                    .fill(Color.appSeparator.opacity(0.55))
                    .frame(height: 0.8)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle()
                    .fill(Color.appSeparator.opacity(0.45))
                    .frame(height: 0.8)
                AppBottomBar()
            }

            if app.showMissingModelPrompt {
                MissingModelPromptView()
                    .environmentObject(app)
                    .transition(.opacity)
                    .zIndex(18)
            }

            if let toast = app.toast {
                VStack {
                    ToastView(message: toast)
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }

            if app.isUninstalling {
                ZStack {
                    Color.black.opacity(0.28).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("正在卸载 PaddleOCR")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                        Text(app.uninstallMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 330)
                    }
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 20, x: 0, y: 10)
                }
                .zIndex(30)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 340, minHeight: 600)
        .animation(.snappy(duration: 0.22), value: app.selectedTab)
        .animation(.easeOut(duration: 0.18), value: app.showMissingModelPrompt)
        .onChange(of: app.showResultModal) { _, show in
            if show {
                ResultPanelController.shared.show(app: app)
            } else {
                ResultPanelController.shared.close()
            }
        }
        .onAppear {
            configureWindow()
            app.start()
            if let pending = AppDelegate.pendingOpenURL {
                AppDelegate.pendingOpenURL = nil
                app.setSelectedFile(pending)
            }
            if app.showResultModal {
                ResultPanelController.shared.show(app: app)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleOpenFile)) { _ in
            if !app.isProcessing && !app.isDownloading { app.chooseFile() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleCamera)) { _ in
            if !app.isProcessing && !app.isDownloading { app.openCamera() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleOpenFileURL)) { note in
            if let url = note.object as? URL, !app.isProcessing && !app.isDownloading {
                app.setSelectedFile(url)
                app.selectedTab = .workspace
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleCancel)) { _ in
            app.cancelCurrentJob()
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleSettings)) { _ in
            withAnimation(.snappy(duration: 0.22)) { app.selectedTab = .settings }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paddleUninstall)) { _ in
            showUninstallConfirm = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            app.shutdownSync()
        }
        .alert("卸载 PaddleOCR 并清除全部数据？", isPresented: $showUninstallConfirm) {
            Button("取消", role: .cancel) {}
            Button("卸载并清除", role: .destructive) {
                app.uninstallEverything()
            }
        } message: {
            Text("将停止本地引擎，删除模型、缓存、日志、输出和配置，并把 PaddleOCR.app 移到废纸篓。\n\n数据目录：\(AppPaths.dataRoot.path)\n占用空间：\(AppPaths.humanBytes(UninstallLogic.totalSize()))\n\n此操作不可撤销。")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch app.selectedTab {
        case .workspace:
            WorkspaceView()
        case .models:
            ModelsView()
        case .settings:
            SettingsView()
        }
    }

    private func configureWindow() {
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first else { return }
            window.title = "PaddleOCR"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.minSize = NSSize(width: 340, height: 600)
            window.isReleasedWhenClosed = false

            // Apply the narrow 358 × 670 default once after upgrading from the wider UI.
            let migrationKey = "ui.compactWindow.v14-358"
            if !UserDefaults.standard.bool(forKey: migrationKey) {
                let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let width: CGFloat = 358
                let height = min(670, max(600, visible.height - 6))
                let x = visible.midX - width / 2
                let y = visible.midY - height / 2
                window.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
                UserDefaults.standard.set(true, forKey: migrationKey)
            }
        }
    }
}

// MARK: - Top bar

private struct AppTopBar: View {
    @EnvironmentObject private var app: AppState

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.3"
    }

    var body: some View {
        HStack(spacing: 6) {
            IconTile(systemName: "text.viewfinder", size: 27, colors: [.appAccent, .appIndigo])
            VStack(alignment: .leading, spacing: 1) {
                Text("PaddleOCR")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                    .lineLimit(1)
                Text("本地文档解析 · PaddleOCR-VL 1.8")
                    .font(.system(size: 8.8, weight: .medium))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            Spacer(minLength: 4)
            Text("v\(versionText)")
                .font(.system(size: 8.8, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(1)
        }
        .padding(.top, 21)
        .padding(.horizontal, 10)
        .padding(.bottom, 5)
    }
}

// MARK: - Tabs

private struct AppTabBar: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        HStack(spacing: 3) {
            ForEach(SidebarTab.allCases) { tab in
                let active = app.selectedTab == tab
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        app.selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(active ? Color.white : Color.appLabel)
                    .frame(maxWidth: .infinity)
                    .frame(height: 27)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [.appAccent, .appAccent.opacity(0.84)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .shadow(color: Color.appAccent.opacity(0.22), radius: 6, x: 0, y: 2)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.appSeparator.opacity(0.16))
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

// MARK: - Bottom bar

private struct AppBottomBar: View {
    @EnvironmentObject private var app: AppState

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.3"
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("模型 \(AppPaths.humanBytes(app.usage.models)) · v\(versionText)")
                .font(.system(size: 8.8, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(1)
            Spacer()
            Text("本地处理 · Apple Silicon")
                .font(.system(size: 8.8, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }
}

// MARK: - Missing model prompt

private struct MissingModelPromptView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.34)
                    .ignoresSafeArea()
                VStack(spacing: 9) {
                    IconTile(systemName: "arrow.down.circle.fill", size: 40, colors: [.appAccent, .appIndigo])
                    Text("还没有可用模型")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Text("需要先下载 OCR 模型才能开始识别。推荐 PaddleOCR-VL-1.8 · 8-bit（约 1.25 GB）；模型页也可选择 4-bit 或 1.6 兼容版。")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.appSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 7) {
                        Button("稍后") { app.dismissMissingModelPrompt() }
                            .buttonStyle(SecondaryButtonStyle())
                        Button {
                            app.goDownloadModel()
                        } label: {
                            Label("去模型页下载", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(.top, 2)
                }
                .padding(15)
                .frame(width: min(310, geo.size.width - 28))
                .background(
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.28), radius: 22, x: 0, y: 10)
            }
        }
        .ignoresSafeArea()
        .onExitCommand { app.dismissMissingModelPrompt() }
    }
}
