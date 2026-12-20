import Foundation
import AppKit
import CoreGraphics
import CoreImage
import Shared

// MARK: - Normalized quad

struct BookPoint: Codable, Equatable {
    var x: Double
    var y: Double

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

struct BookQuad: Codable, Equatable {
    var topLeft: BookPoint
    var topRight: BookPoint
    var bottomRight: BookPoint
    var bottomLeft: BookPoint

    static let `default` = BookQuad(
        topLeft: BookPoint(x: 0.31, y: 0.06),
        topRight: BookPoint(x: 0.69, y: 0.06),
        bottomRight: BookPoint(x: 0.69, y: 0.94),
        bottomLeft: BookPoint(x: 0.31, y: 0.94)
    )

    var points: [BookPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    var isUsable: Bool {
        let pts = points
        guard pts.allSatisfy({ $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 }) else { return false }
        let area = abs(polygonArea(pts))
        guard area >= 0.06 else { return false }
        // A sane book page should not be flipped into a bow-tie.
        guard topLeft.x < topRight.x - 0.04, bottomLeft.x < bottomRight.x - 0.04,
              topLeft.y < bottomLeft.y - 0.04, topRight.y < bottomRight.y - 0.04 else { return false }
        return true
    }

    func clamped() -> BookQuad {
        func p(_ value: BookPoint) -> BookPoint {
            BookPoint(x: min(0.99, max(0.01, value.x)), y: min(0.99, max(0.01, value.y)))
        }
        return BookQuad(topLeft: p(topLeft), topRight: p(topRight), bottomRight: p(bottomRight), bottomLeft: p(bottomLeft))
    }

    private func polygonArea(_ pts: [BookPoint]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var sum = 0.0
        for i in pts.indices {
            let a = pts[i]
            let b = pts[(i + 1) % pts.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }
}

// MARK: - Persistent book data

enum BookPageStatus: String, Codable, Equatable {
    case queued
    case recognizing
    case done
    case failed

    var title: String {
        switch self {
        case .queued: return "排队中"
        case .recognizing: return "识别中"
        case .done: return "已完成"
        case .failed: return "识别失败"
        }
    }
}

struct BookPage: Codable, Identifiable, Equatable {
    var id: String
    var markdown: String
    var status: BookPageStatus
    var error: String?
    var elapsed: Double
    var capturedAt: Date
    var useLayoutDetection: Bool
    var profileName: String
    var layoutModel: String
    var queueFile: String?

    init(
        id: String = UUID().uuidString.lowercased(),
        markdown: String = "",
        status: BookPageStatus = .queued,
        error: String? = nil,
        elapsed: Double = 0,
        capturedAt: Date = Date(),
        useLayoutDetection: Bool = true,
        profileName: String = "",
        layoutModel: String = "",
        queueFile: String? = nil
    ) {
        self.id = id
        self.markdown = markdown
        self.status = status
        self.error = error
        self.elapsed = elapsed
        self.capturedAt = capturedAt
        self.useLayoutDetection = useLayoutDetection
        self.profileName = profileName
        self.layoutModel = layoutModel
        self.queueFile = queueFile
    }
}

struct BookSession: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var quad: BookQuad
    var defaultUseLayoutDetection: Bool
    var isCompleted: Bool
    var pages: [BookPage]

    var resolvedCount: Int { pages.filter { $0.status == .done }.count }
    var pendingCount: Int { pages.filter { $0.status != .done }.count }
    var totalElapsed: Double { pages.reduce(0) { $0 + $1.elapsed } }
    var engineLabel: String {
        let names = Array(Set(pages.map(\.profileName).filter { !$0.isEmpty })).sorted()
        return names.isEmpty ? "PaddleOCR-VL" : names.joined(separator: " / ")
    }
}

struct BookSessionSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let capturedCount: Int
    let resolvedCount: Int
    let pendingCount: Int
    let isCompleted: Bool
    let bytes: Int64
}

enum BookCaptureTarget: Equatable {
    case append
    case replace(String)
    case insertAfter(String?)

    var isReplacement: Bool {
        if case .replace = self { return true }
        return false
    }

    var isInsertion: Bool {
        if case .insertAfter = self { return true }
        return false
    }
}

// MARK: - Perspective correction

enum BookPerspectiveCorrector {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func correct(_ image: CGImage, quad input: BookQuad) -> CGImage? {
        let quad = input.clamped()
        guard quad.isUsable, let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let source = CIImage(cgImage: image)

        // Core Image uses bottom-left coordinates, while the editor stores
        // normalized top-left-origin coordinates.
        func vector(_ point: BookPoint) -> CIVector {
            CIVector(x: CGFloat(point.x) * width, y: (1 - CGFloat(point.y)) * height)
        }

        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(vector(quad.topLeft), forKey: "inputTopLeft")
        filter.setValue(vector(quad.topRight), forKey: "inputTopRight")
        filter.setValue(vector(quad.bottomRight), forKey: "inputBottomRight")
        filter.setValue(vector(quad.bottomLeft), forKey: "inputBottomLeft")

        guard let output = filter.outputImage else { return nil }
        let rect = output.extent.integral
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        return context.createCGImage(output, from: rect)
    }

    static func jpegData(from image: CGImage, quality: CGFloat = 0.94) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

// MARK: - Book storage helpers

enum BookWorkspaceStore {
    static var booksRoot: URL {
        AppPaths.dataRoot.appendingPathComponent("books", isDirectory: true)
    }

    static func sessionDir(_ id: String) -> URL {
        booksRoot.appendingPathComponent(id, isDirectory: true)
    }

    static func sessionFile(_ id: String) -> URL {
        sessionDir(id).appendingPathComponent("session.json")
    }

    static func queueFile(sessionID: String, relativePath: String) -> URL {
        sessionDir(sessionID).appendingPathComponent(relativePath)
    }

    static func pageDir(sessionID: String, pageID: String) -> URL {
        sessionDir(sessionID).appendingPathComponent("pages", isDirectory: true)
            .appendingPathComponent(pageID, isDirectory: true)
    }

    static func pageMarkdownPath(sessionID: String, pageID: String) -> URL {
        pageDir(sessionID: sessionID, pageID: pageID).appendingPathComponent("result.md")
    }

    static func loadSession(id: String) -> BookSession? {
        let url = sessionFile(id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BookSession.self, from: data)
    }

    static func saveSession(_ session: BookSession, writeCombined: Bool = true) throws {
        let dir = sessionDir(session.id)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("queue", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("pages", isDirectory: true), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(session)
        try data.write(to: sessionFile(session.id), options: .atomic)
        if writeCombined {
            try writeCombinedMarkdown(session)
        }
    }

    static func loadAllSessions() -> [BookSession] {
        let fm = FileManager.default
        let root = booksRoot
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var result: [BookSession] = []
        for entry in entries where entry.hasDirectoryPath {
            let file = entry.appendingPathComponent("session.json")
            guard let data = try? Data(contentsOf: file),
                  let session = try? decoder.decode(BookSession.self, from: data) else { continue }
            result.append(session)
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func combinedMarkdown(for session: BookSession, rewriteImagePaths: Bool) -> String {
        let blocks = session.pages.compactMap { page -> String? in
            guard page.status == .done else { return nil }
            var text = page.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { text = "（本页未识别到文字）" }
            if rewriteImagePaths {
                text = text.replacingOccurrences(of: "](imgs/", with: "](pages/\(page.id)/imgs/")
                text = text.replacingOccurrences(of: "src=\"imgs/", with: "src=\"pages/\(page.id)/imgs/")
                text = text.replacingOccurrences(of: "src='imgs/", with: "src='pages/\(page.id)/imgs/")
            }
            return text
        }
        return blocks.joined(separator: "\n\n---\n\n")
    }

    static func writeCombinedMarkdown(_ session: BookSession) throws {
        let dir = sessionDir(session.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = combinedMarkdown(for: session, rewriteImagePaths: true)
        let final = text.isEmpty ? "<!-- 尚无已解析页面 -->\n" : text + "\n"
        try final.write(to: dir.appendingPathComponent("book.md"), atomically: true, encoding: .utf8)
    }

    static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    static func makeSession(quad: BookQuad, useLayoutDetection: Bool) -> BookSession {
        let now = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        let safeTitle = "整书扫描 · \(f.string(from: now))"
        let id = "book-\(UUID().uuidString.lowercased())"
        return BookSession(
            id: id,
            title: safeTitle,
            createdAt: now,
            updatedAt: now,
            quad: quad.clamped(),
            defaultUseLayoutDetection: useLayoutDetection,
            isCompleted: false,
            pages: []
        )
    }
}
