import Foundation
import Shared

enum BookExportService {
    static func export(
        session: BookSession,
        format: String,
        output: URL,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let sessionDir = BookWorkspaceStore.sessionDir(session.id)
        let markdownPath = sessionDir.appendingPathComponent("book.md")
        do {
            try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
            let markdown = BookWorkspaceStore.combinedMarkdown(for: session, rewriteImagePaths: true)
            try (markdown + "\n").write(to: markdownPath, atomically: true, encoding: .utf8)
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }

        runExport(
            format: format,
            markdownPath: markdownPath,
            baseDir: sessionDir,
            output: output,
            engine: session.engineLabel,
            pages: session.pages.filter { $0.status == .done }.count,
            elapsed: session.totalElapsed,
            title: session.title,
            completion: completion
        )
    }

    /// Regenerate HTML after a user edits a single-document result. This keeps
    /// the browser export in sync with the edited Markdown without touching the
    /// original Word/PDF export flow.
    static func regenerateHTML(
        markdownPath: URL,
        baseDir: URL,
        output: URL,
        engine: String,
        pages: Int,
        elapsed: Double,
        title: String,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        runExport(
            format: "html",
            markdownPath: markdownPath,
            baseDir: baseDir,
            output: output,
            engine: engine,
            pages: pages,
            elapsed: elapsed,
            title: title,
            completion: completion ?? { _ in }
        )
    }

    private static func runExport(
        format: String,
        markdownPath: URL,
        baseDir: URL,
        output: URL,
        engine: String,
        pages: Int,
        elapsed: Double,
        title: String,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let python = AppPaths.docPython
        let script = AppPaths.helperDir.appendingPathComponent("doc_export.py")
        guard FileManager.default.fileExists(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else {
            let error = NSError(domain: "PaddleOCRBookExport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "导出组件缺失，请重新安装完整的 PaddleOCR 应用"
            ])
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = python
            process.arguments = [
                script.path,
                "--format", format,
                "--input", markdownPath.path,
                "--base-dir", baseDir.path,
                "--output", output.path,
                "--engine", engine,
                "--pages", "\(pages)",
                "--elapsed", String(format: "%.2f", elapsed),
                "--title", title
            ]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env["PYTHONNOUSERSITE"] = "1"
            process.environment = env
            let errPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errPipe
            do {
                try process.run()
                process.waitUntilExit()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if process.terminationStatus == 0, FileManager.default.fileExists(atPath: output.path) {
                    DispatchQueue.main.async { completion(.success(output)) }
                } else {
                    let reason = errText.split(separator: "\n").last.map(String.init) ?? "未知错误"
                    let error = NSError(domain: "PaddleOCRBookExport", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
