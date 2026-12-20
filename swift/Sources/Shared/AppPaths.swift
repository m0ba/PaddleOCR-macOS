import Foundation
import AppKit

public enum AppPaths {
    public static let bundleID = "com.haodoc.paddleocr"
    public static let uninstallerBundleID = "com.haodoc.paddleocr.uninstaller"
    public static let appName = "PaddleOCR"

    public static var dataRoot: URL {
        if let override = ProcessInfo.processInfo.environment["PADDLEOCR_DATA_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("PaddleOCR", isDirectory: true)
    }

    public static var helperDir: URL {
        if let override = ProcessInfo.processInfo.environment["PADDLEOCR_HELPER_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return Bundle.main.resourceURL!.appendingPathComponent("helper", isDirectory: true)
    }

    public static var docPython: URL {
        if let override = ProcessInfo.processInfo.environment["PADDLEOCR_DOC_PYTHON"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Bundle.main.resourceURL!.appendingPathComponent("Runtime/Python-doc/bin/python3.12")
    }

    public static var mlxPython: URL {
        if let override = ProcessInfo.processInfo.environment["PADDLEOCR_MLX_PYTHON"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Bundle.main.resourceURL!.appendingPathComponent("Runtime/Python-mlx/bin/python3.12")
    }

    public static var helperLog: URL { dataRoot.appendingPathComponent("logs/helper.log") }
    public static var mlxLog: URL { dataRoot.appendingPathComponent("logs/mlx-server.log") }

    public static var mainAppURL: URL? {
        if let override = ProcessInfo.processInfo.environment["PADDLEOCR_MAIN_APP_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url
        }
        let fallback = URL(fileURLWithPath: "/Applications/PaddleOCR.app")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    public static func humanBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : [.useMB, .useKB]
        f.includesUnit = true
        f.isAdaptive = true
        return f.string(fromByteCount: bytes)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    public static var chipName: String {
        if let s = sysctlString("machdep.cpu.brand_string") { return s }
        return "Apple Silicon"
    }

    public static var totalMemoryBytes: Int64 {
        Int64(ProcessInfo.processInfo.physicalMemory)
    }

    public static var memoryText: String {
        String(format: "%.0f GB", Double(totalMemoryBytes) / 1_073_741_824.0)
    }

    public static var macModelIdentifier: String {
        sysctlString("hw.model") ?? "Mac"
    }
}

