import SwiftUI
import AppKit

extension Notification.Name {
    static let paddleOpenFile = Notification.Name("PaddleOCR.openFile")
    static let paddleCamera = Notification.Name("PaddleOCR.camera")
    static let paddleOpenFileURL = Notification.Name("PaddleOCR.openFileURL")
    static let paddleCancel = Notification.Name("PaddleOCR.cancel")
    static let paddleSettings = Notification.Name("PaddleOCR.settings")
    static let paddleUninstall = Notification.Name("PaddleOCR.uninstall")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var pendingOpenURL: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if NSApp.windows.isEmpty {
            AppDelegate.pendingOpenURL = url
        } else {
            NotificationCenter.default.post(name: .paddleOpenFileURL, object: url)
        }
    }
}

@main
struct PaddleOCRMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppState()

    var body: some Scene {
        Window("PaddleOCR", id: "main") {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 358, height: 670)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件…") {
                    NotificationCenter.default.post(name: .paddleOpenFile, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])
                Button("摄像头拍照识别…") {
                    NotificationCenter.default.post(name: .paddleCamera, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                Button("整书扫描…") {
                    app.openBookScanner()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("整书历史…") {
                    app.openBookHistory()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("取消当前任务") {
                    NotificationCenter.default.post(name: .paddleCancel, object: nil)
                }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!app.isProcessing && !app.isDownloading)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    NotificationCenter.default.post(name: .paddleSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            CommandGroup(replacing: .appInfo) {
                Button("关于 PaddleOCR") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: "PaddleOCR",
                        .applicationVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.3",
                        .credits: NSAttributedString(string: "多模型方案 · 摄像头拍照 · 整书扫描\n后台预热 · 排版预览\n本地推理，数据不离开这台 Mac。")
                    ])
                }
            }
        }
    }
}
