import SwiftUI
import AppKit

struct DocBlock: Identifiable {
    let id = UUID()
    let kind: Kind

    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(symbol: String, text: String)
        case numbered(number: String, text: String)
        case quote(String)
        case image(src: String, alt: String, widthPercent: Double?)
        case table([[String]])
        case divider
    }
}

enum MarkdownDocumentParser {
    private static let headingRE = try! NSRegularExpression(pattern: "^(#{1,6})\\s+(.*)$")
    private static let bulletRE = try! NSRegularExpression(pattern: "^(▼|▶|☑|●|■|◆|•)\\s*(.*)$")
    private static let mdBulletRE = try! NSRegularExpression(pattern: "^[-*+]\\s+(.*)$")
    private static let numberRE = try! NSRegularExpression(pattern: "^(\\d+)\\s*[、.．)]\\s*(.*)$")
    private static let imageTagRE = try! NSRegularExpression(pattern: "<img\\b([^>]*)>", options: [.caseInsensitive])
    private static let mdImageRE = try! NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(([^)]+)\\)")
    private static let imageAttrRE = try! NSRegularExpression(pattern: "(\\w+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    private static let centerDivRE = try! NSRegularExpression(pattern: "^<div\\b[^>]*text-align\\s*:\\s*center[^>]*>(.*?)</div>\\s*$", options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let tableSepRE = try! NSRegularExpression(pattern: "^\\s*\\|?\\s*:?-{2,}:?\\s*(\\|\\s*:?-{2,}:?\\s*)+\\|?\\s*$")
    private static let tagRE = try! NSRegularExpression(pattern: "<[^>]+>")

    static func parse(_ markdown: String) -> [DocBlock] {
        let decoded = decodeEntities(markdown)
        let normalized = decoded.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression, range: nil)
        let lines = normalized.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var blocks: [DocBlock] = []
        var i = 0

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { i += 1; continue }

            if let m = firstMatch(headingRE, in: line) {
                let level = min(6, max(1, m.0.count))
                let text = cleanText(m.1)
                blocks.append(DocBlock(kind: .heading(level: level, text: text)))
                i += 1
                continue
            }

            if isDivider(line) {
                blocks.append(DocBlock(kind: .divider))
                i += 1
                continue
            }

            if line.range(of: "<img", options: .caseInsensitive) != nil || firstMatch(mdImageRE, in: line) != nil {
                let ns = line as NSString
                let imgTags = imageTagRE.matches(in: line, range: NSRange(location: 0, length: ns.length))
                for tag in imgTags {
                    let rawAttrs = ns.substring(with: tag.range(at: 1))
                    let attrs = parseAttributes(rawAttrs)
                    let src = attrs["src"] ?? ""
                    let alt = attrs["alt"] ?? "图片"
                    blocks.append(DocBlock(kind: .image(src: src, alt: alt, widthPercent: parsePercent(attrs["width"]))))
                }
                let mdImages = mdImageRE.matches(in: line, range: NSRange(location: 0, length: ns.length))
                for m in mdImages {
                    let alt = ns.substring(with: m.range(at: 1))
                    let src = ns.substring(with: m.range(at: 2))
                    blocks.append(DocBlock(kind: .image(src: src, alt: alt, widthPercent: nil)))
                }
                var rest = line
                rest = imageTagRE.stringByReplacingMatches(in: rest, range: NSRange(location: 0, length: (rest as NSString).length), withTemplate: "")
                rest = mdImageRE.stringByReplacingMatches(in: rest, range: NSRange(location: 0, length: (rest as NSString).length), withTemplate: "")
                rest = cleanText(rest)
                if !rest.isEmpty {
                    blocks.append(DocBlock(kind: .paragraph(rest)))
                }
                i += 1
                continue
            }

            if let m = firstMatch(centerDivRE, in: line) {
                let inner = cleanText(m.0)
                if !inner.isEmpty {
                    let shortTitle = inner.count <= 30 && !hasSentenceEnding(inner)
                    if shortTitle {
                        blocks.append(DocBlock(kind: .heading(level: 2, text: inner)))
                    } else {
                        blocks.append(DocBlock(kind: .paragraph(inner)))
                    }
                }
                i += 1
                continue
            }

            if isTableStart(lines, at: i) {
                let header = parseTableRow(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    if rowLine.isEmpty || !rowLine.contains("|") { break }
                    rows.append(parseTableRow(rowLine).map(cleanText))
                    i += 1
                }
                blocks.append(DocBlock(kind: .table([header.map(cleanText)] + rows)))
                continue
            }

            if let m = firstMatch(bulletRE, in: line) {
                blocks.append(DocBlock(kind: .bullet(symbol: m.0, text: cleanText(m.1))))
                i += 1
                continue
            }

            if let m = firstMatch(mdBulletRE, in: line) {
                blocks.append(DocBlock(kind: .bullet(symbol: "•", text: cleanText(m.0))))
                i += 1
                continue
            }

            if let m = firstMatch(numberRE, in: line) {
                blocks.append(DocBlock(kind: .numbered(number: m.0, text: cleanText(m.1))))
                i += 1
                continue
            }

            if line.hasPrefix(">") {
                let text = cleanText(String(line.dropFirst()))
                blocks.append(DocBlock(kind: .quote(text)))
                i += 1
                continue
            }

            // Paragraph: accumulate soft-wrapped lines until blank line or another block.
            var para: [String] = [line]
            i += 1
            while i < lines.count {
                let next = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                if next.isEmpty || isBlockStart(lines, at: i) { break }
                para.append(next)
                i += 1
            }
            let text = cleanText(smartJoin(para))
            if !text.isEmpty {
                blocks.append(DocBlock(kind: .paragraph(text)))
            }
        }
        return blocks
    }

    private static func firstMatch(_ re: NSRegularExpression, in string: String) -> (String, String)? {
        let ns = string as NSString
        guard let m = re.firstMatch(in: string, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else { return nil }
        let a = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
        let b = m.numberOfRanges >= 3 && m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
        return (a, b)
    }

    private static func isBlockStart(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return true }
        if firstMatch(headingRE, in: line) != nil { return true }
        if firstMatch(bulletRE, in: line) != nil { return true }
        if firstMatch(mdBulletRE, in: line) != nil { return true }
        if firstMatch(numberRE, in: line) != nil { return true }
        if line.hasPrefix(">") || isDivider(line) { return true }
        if line.range(of: "<img", options: .caseInsensitive) != nil { return true }
        if firstMatch(centerDivRE, in: line) != nil { return true }
        if isTableStart(lines, at: index) { return true }
        return false
    }

    private static func isTableStart(_ lines: [String], at index: Int) -> Bool {
        guard index + 1 < lines.count else { return false }
        let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
        let next = lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.contains("|") && !next.isEmpty else { return false }
        let ns = next as NSString
        return tableSepRE.firstMatch(in: next, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func isDivider(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        let first = compact.first!
        guard first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func parseAttributes(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        let ns = raw as NSString
        for m in imageAttrRE.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            var value = ""
            for idx in 2..<min(5, m.numberOfRanges) where m.range(at: idx).location != NSNotFound {
                value = ns.substring(with: m.range(at: idx))
                break
            }
            out[key] = decodeEntities(value)
        }
        return out
    }

    private static func parsePercent(_ value: String?) -> Double? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("%"), let number = Double(trimmed.dropLast()) { return number }
        return nil
    }

    private static func decodeEntities(_ input: String) -> String {
        var s = input
        let map = ["&lt;": "<", "&gt;": ">", "&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " "]
        for (k, v) in map { s = s.replacingOccurrences(of: k, with: v) }
        let ns = s as NSString
        let regex = try! NSRegularExpression(pattern: "&#(\\d+);")
        var result = ""
        var last = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last { result += ns.substring(with: NSRange(location: last, length: m.range.location - last)) }
            if let code = UInt32(ns.substring(with: m.range(at: 1))), let scalar = UnicodeScalar(code) {
                result.append(Character(scalar))
            }
            last = m.range.location + m.range.length
        }
        if last < ns.length { result += ns.substring(with: NSRange(location: last, length: ns.length - last)) }
        return result
    }

    private static func stripTags(_ text: String) -> String {
        let ns = text as NSString
        return tagRE.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    private static func cleanText(_ text: String) -> String {
        stripTags(decodeEntities(text)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasSentenceEnding(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "。！？；.!?;".contains(last)
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x2E80...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) || (0x20000...0x2FA1F).contains(v)
    }

    static func smartJoin(_ lines: [String]) -> String {
        var out = ""
        for raw in lines {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.isEmpty { continue }
            if out.isEmpty { out = part; continue }
            if let a = out.last, let b = part.first, isCJK(a) && isCJK(b) {
                out += part
            } else if let b = part.first, "，。：；！？）】》”".contains(b) {
                out += part
            } else {
                out += " " + part
            }
        }
        return out
    }
}

struct MarkdownDocumentView: View {
    let markdown: String
    let baseDir: String
    private let blocks: [DocBlock]

    init(markdown: String, baseDir: String) {
        self.markdown = markdown
        self.baseDir = baseDir
        self.blocks = MarkdownDocumentParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { block in
                DocBlockView(block: block, baseDir: baseDir)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocBlockView: View {
    let block: DocBlock
    let baseDir: String

    var body: some View {
        switch block.kind {
        case let .heading(level, text):
            heading(level: level, text: text)
        case let .paragraph(text):
            Text(inline(text))
                .font(.system(size: 13.5))
                .foregroundStyle(Color.appLabel)
                .lineSpacing(6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
        case let .bullet(symbol, text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(symbol)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color.appAccent)
                    .frame(width: 18, alignment: .center)
                Text(inline(text))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.appLabel)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 3)
        case let .numbered(number, text):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(number)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appAccent)
                    .frame(minWidth: 21, minHeight: 21)
                    .background(Color.appAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(inline(text))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.appLabel)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 3)
        case let .quote(text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.appAccent)
                    .frame(width: 3)
                Text(inline(text))
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.appLabel)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(Color.appAccent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.vertical, 6)
        case let .image(src, alt, widthPercent):
            DocumentImageView(src: src, alt: alt, widthPercent: widthPercent, baseDir: baseDir)
        case let .table(rows):
            if let header = rows.first, !header.isEmpty {
                DocTable(header: header, rows: Array(rows.dropFirst()))
            }
        case .divider:
            Rectangle()
                .fill(Color.appSeparator.opacity(0.55))
                .frame(height: 0.8)
                .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func heading(level: Int, text: String) -> some View {
        let size: CGFloat = level <= 1 ? 21 : (level == 2 ? 17 : (level == 3 ? 15 : 14))
        let weight: Font.Weight = level <= 2 ? .bold : .semibold
        VStack(alignment: .leading, spacing: 6) {
            if level == 2 {
                HStack(alignment: .center, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.appAccent)
                        .frame(width: 3.5, height: size + 2)
                    Text(inline(text))
                        .font(.system(size: size, weight: weight, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(inline(text))
                    .font(.system(size: size, weight: weight, design: .rounded))
                    .foregroundStyle(Color.appLabel)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if level == 1 {
                Capsule(style: .continuous)
                    .fill(LinearGradient(colors: [.appAccent, .appIndigo.opacity(0.35)], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2.2)
            }
        }
        .padding(.top, level <= 1 ? 2 : 17)
        .padding(.bottom, 5)
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: text, options: options) {
            return attr
        }
        return AttributedString(text)
    }
}

private struct DocumentImageView: View {
    let src: String
    let alt: String
    let widthPercent: Double?
    let baseDir: String

    var body: some View {
        let image = loadImage()
        VStack(spacing: 0) {
            if let image {
                let pct = max(10, min(100, widthPercent ?? 68))
                HStack {
                    Spacer(minLength: 0)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: max(120, 620 * pct / 100), maxHeight: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.appSeparator.opacity(0.35), lineWidth: 0.6)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 3)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.appSecondary)
                    Text("图片：\(alt.isEmpty ? src : alt)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(Color.appCard.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func loadImage() -> NSImage? {
        let cleaned = src.removingPercentEncoding ?? src
        let path: String
        if cleaned.hasPrefix("/") {
            path = cleaned
        } else {
            path = URL(fileURLWithPath: baseDir).appendingPathComponent(cleaned).path
        }
        guard let image = NSImage(contentsOfFile: path), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }
}

private struct DocTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(inline(cell))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.appLabel)
                            .frame(minWidth: 100, maxWidth: 200, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(Color.appAccent.opacity(0.10))
                            .overlay(Rectangle().strokeBorder(Color.appSeparator.opacity(0.45), lineWidth: 0.5))
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    GridRow {
                        ForEach(Array(0..<header.count), id: \.self) { idx in
                            let cell = idx < row.count ? row[idx] : ""
                            Text(inline(cell))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.appLabel)
                                .frame(minWidth: 100, maxWidth: 200, alignment: .leading)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(rowIndex % 2 == 0 ? Color.clear : Color.appSeparator.opacity(0.06))
                                .overlay(Rectangle().strokeBorder(Color.appSeparator.opacity(0.35), lineWidth: 0.5))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.appSeparator.opacity(0.55), lineWidth: 0.7))
        }
        .padding(.vertical, 8)
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: text, options: options) { return attr }
        return AttributedString(text)
    }
}
