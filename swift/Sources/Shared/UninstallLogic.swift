import Foundation
import AppKit

public struct UninstallReport: Codable, Sendable {
    public let removed: [String]
    public let failed: [String]
    public let freedBytes: Int64
    public let movedMainApp: Bool
    public let message: String
}

public enum UninstallLogic {
    public static func directorySize(_ url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    public static func relatedPaths(dataRoot: URL) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let lib = home.appendingPathComponent("Library", isDirectory: true)
        let id = AppPaths.bundleID
        return [
            dataRoot,
            lib.appendingPathComponent("Preferences/\(id).plist"),
            lib.appendingPathComponent("Caches/\(id)"),
            lib.appendingPathComponent("Saved Application State/\(id).savedState"),
            lib.appendingPathComponent("HTTPStorages/\(id)"),
            lib.appendingPathComponent("HTTPStorages/\(id).binarycookies"),
            lib.appendingPathComponent("WebKit/\(id)"),
            lib.appendingPathComponent("Logs/\(id)")
        ]
    }

    public static func totalSize(dataRoot: URL = AppPaths.dataRoot) -> Int64 {
        relatedPaths(dataRoot: dataRoot).reduce(0) { $0 + directorySize($1) }
    }

    @discardableResult
    private static func run(_ command: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: command)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    private static func escapeRegex(_ string: String) -> String {
        NSRegularExpression.escapedPattern(for: string)
    }

    public static func stopHelperProcesses(dataRoot: URL, terminateApp: Bool = true) {
        let rootPattern = escapeRegex(dataRoot.path)
        let patterns = [
            "\(rootPattern).*mlx_vlm\\.server",
            "\(rootPattern).*orchestrator\\.py",
            "paddleocr\\.app/Contents/Resources/helper/orchestrator\\.py",
            "paddleocr\\.app/Contents/Resources/Runtime/Python-mlx/bin/python3\\.12.*mlx_vlm\\.server"
        ]
        // Ask user-level app instances to terminate first.
        if terminateApp {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: AppPaths.bundleID) {
                app.terminate()
            }
        }
        for pattern in patterns {
            _ = run("/usr/bin/pkill", ["-TERM", "-f", pattern])
        }
        Thread.sleep(forTimeInterval: 0.6)
        for pattern in patterns {
            _ = run("/usr/bin/pkill", ["-KILL", "-f", pattern])
        }
    }

    /// Deletes all application data owned by PaddleOCR and (optionally) moves the main app to Trash.
    /// Everything is user-level; no administrator privileges or helper daemons are used.
    public static func uninstall(
        dataRoot: URL = AppPaths.dataRoot,
        moveMainApp: Bool = true,
        terminateApp: Bool = true
    ) -> UninstallReport {
        let startSize = totalSize(dataRoot: dataRoot)
        stopHelperProcesses(dataRoot: dataRoot, terminateApp: terminateApp)

        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: AppPaths.bundleID)
        defaults.synchronize()

        var removed: [String] = []
        var failed: [String] = []
        let fm = FileManager.default
        for url in relatedPaths(dataRoot: dataRoot) {
            guard fm.fileExists(atPath: url.path) else { continue }
            do {
                try fm.removeItem(at: url)
                removed.append(url.path)
            } catch {
                // Fallback for a stubborn item: ask Finder to move it to Trash.
                let status = run("/usr/bin/osascript", ["-e", "tell application \"Finder\" to delete POSIX file \"\(url.path)\""])
                if status == 0 {
                    removed.append(url.path)
                } else {
                    failed.append("\(url.path): \(error.localizedDescription)")
                }
            }
        }

        var movedMain = false
        if moveMainApp, let mainApp = AppPaths.mainAppURL, fm.fileExists(atPath: mainApp.path) {
            let sameAsMe = mainApp.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
            if !sameAsMe {
                do {
                    try fm.trashItem(at: mainApp, resultingItemURL: nil)
                    movedMain = true
                } catch {
                    failed.append("\(mainApp.path): \(error.localizedDescription)")
                }
            } else {
                // We are running inside the main app: the caller exits right after this call.
                do {
                    try fm.trashItem(at: mainApp, resultingItemURL: nil)
                    movedMain = true
                } catch {
                    failed.append("\(mainApp.path): \(error.localizedDescription)")
                }
            }
        }

        finalCleanup()

        var message: String
        if failed.isEmpty {
            message = "已清除全部模型、缓存和配置" + (movedMain ? "，并将 PaddleOCR.app 移到废纸篓。" : "。")
        } else {
            message = "部分项目未能删除：\n" + failed.joined(separator: "\n")
        }

        return UninstallReport(
            removed: removed,
            failed: failed,
            freedBytes: startSize,
            movedMainApp: movedMain,
            message: message
        )
    }

    /// Remove any preferences recreated by cfprefsd and tell defaults to drop the domains.
    public static func finalCleanup() {
        let fm = FileManager.default
        for domain in [AppPaths.bundleID, AppPaths.uninstallerBundleID] {
            _ = run("/usr/bin/defaults", ["delete", domain])
            let prefs = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(domain).plist")
            try? fm.removeItem(at: prefs)
        }
    }

    /// The uninstaller may exit before cfprefsd flushes its empty domain; schedule a
    /// short-lived shell cleanup so no uninstaller preferences remain after exit.
    public static func scheduleOwnCleanupAfterExit() {
        let prefs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(AppPaths.uninstallerBundleID).plist").path
        let cmd = "sleep 0.6; /usr/bin/defaults delete \(AppPaths.uninstallerBundleID) >/dev/null 2>&1; /bin/rm -f \"\(prefs)\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    public static func moveSelfToTrashIfInstalled() {
        let selfURL = Bundle.main.bundleURL
        guard selfURL.path.hasPrefix("/Applications/") else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
            try? FileManager.default.trashItem(at: selfURL, resultingItemURL: nil)
            scheduleOwnCleanupAfterExit()
            exit(0)
        }
    }
}
