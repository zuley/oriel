import Foundation

public struct NovelChapter: Codable, Equatable, Sendable {
    public let title: String, text: String
    public func simplified() -> Self {
        let t = StringTransform("Hant-Hans"), dt = title.applyingTransform(t, reverse: false) ?? title
        // Keep UTF-16 character slots aligned so saved offsets remain valid across script switches.
        func aligned(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) { $0 == $1 || ((0x3400...0x9fff).contains($0) && (0x3400...0x9fff).contains($1)) } }
        guard let conv = text.applyingTransform(t, reverse: false) else { return self }
        if aligned(text, conv) { return Self(title: dt, text: conv) }
        let ol = text.components(separatedBy: "\n"), cl = conv.components(separatedBy: "\n"); guard ol.count == cl.count else { return Self(title: dt, text: text) }
        return Self(title: dt, text: zip(ol, cl).map { aligned($0, $1) ? $1 : $0 }.joined(separator: "\n"))
    }
}

public enum ReadingError: LocalizedError {
    case empty, unreadable, oversized, unsupported, damaged, wrongEdition
    public var errorDescription: String? {
        switch self {
        case .empty: "这本书没有可读正文"
        case .unreadable: "文字编码无法识别，请另存为 UTF-8 后导入"
        case .oversized: "书籍太大，请选择 32 MB 以内的文字书"
        case .unsupported: "请选择 TXT 或无 DRM 的文字 EPUB"
        case .damaged: "书籍结构不完整，请重新导入或选择原始文件修复"
        case .wrongEdition: "请选择同版书籍的原始文件"
        }
    }
}

public enum NovelText {
    static let limit = 32 * 1024 * 1024
    private enum Heading { case volume, chapter }
    private static let heading = try! NSRegularExpression(pattern: #"^(?:第[零〇○一二两兩三四五六七八九十百千万萬廿卅壹贰叁\d]{1,12}([回章卷节節篇集部])|(?:楔子|序章|尾声|尾聲|后记|後記)(?:\s|$)|Chapter\s+(?:\d+|[IVXLCDM]+)\b)"#, options: [.caseInsensitive])
    private static let binaryControls = CharacterSet(charactersIn: UnicodeScalar(0)!...UnicodeScalar(8)!).union(CharacterSet(charactersIn: UnicodeScalar(14)!...UnicodeScalar(31)!))

    public static func chapters(data: Data, legacyGutenberg: Bool = false) throws -> [NovelChapter] {
        guard data.count <= limit else { throw ReadingError.oversized }
        var lines = try decode(data).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")[...]
        if legacyGutenberg {
            guard let s = lines.firstIndex(where: { $0.hasPrefix("*** START OF") }), let e = lines.lastIndex(where: { $0.hasPrefix("*** END OF") }), s < e else { throw ReadingError.damaged }
            let marker = lines[s]; lines = lines[(s + 1)..<e]
            while let raw = lines.first {
                let l = raw.trimmingCharacters(in: .whitespaces), credit = l.hasPrefix("Produced by ") || l.hasPrefix("Language: ")
                let cover = !l.isEmpty && (marker.hasSuffix(l + " ***") || (l.count < 12 && l.hasSuffix("著")))
                guard l.isEmpty || credit || cover else { break }; lines = lines.dropFirst()
            }
        }
        var chapters: [NovelChapter] = [], title: String?, volume: String?, body: [String] = []
        func finish() {
            let content = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines); body.removeAll(keepingCapacity: true)
            guard !content.isEmpty, !(title == nil && ["目录", "目錄", "contents", "table of contents"].contains(content.lowercased())) else { return }
            let name = title ?? "序言", label = volume.map { $0 == name ? name : "\($0) · \(name)" } ?? name
            chapters.append(contentsOf: sections(title: label, text: content, size: title == nil || title == "正文" ? 16_000 : 100_000))
        }
        for (i, raw) in lines.enumerated() {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }; let line = raw.trimmingCharacters(in: .whitespaces)
            if let kind = headingType(line) { finish(); if kind == .volume { volume = line }; title = line }
            else if legacyGutenberg && !line.isEmpty {
                guard !(line.hasPrefix("---") && line.allSatisfy({ $0 == "-" })) else { continue }
                if !body.isEmpty, body.last != "", raw.first?.isWhitespace != true { body[body.count - 1].append(line) } else { body.append(line) }
            } else if !line.isEmpty || body.last != "" { body.append(line) }
        }
        if title == nil { title = "正文" }; finish(); guard chapters.contains(where: { !$0.text.isEmpty }) else { throw ReadingError.empty }; return chapters
    }

    private static func headingType(_ line: String) -> Heading? {
        guard !line.isEmpty, line.utf8.count <= 300, let m = heading.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let range = Range(m.range, in: line) else { return nil }
        let tail = line[range.upperBound...]
        if let first = tail.first, !first.isWhitespace, !":：、.．—-".contains(first) { guard tail.count <= 20, tail.rangeOfCharacter(from: .punctuationCharacters) == nil else { return nil } }
        return Range(m.range(at: 1), in: line).map { "卷部篇集".contains(line[$0]) ? .volume : .chapter } ?? .chapter
    }
    static func sections(title: String, text: String, size: Int = 100_000) -> [NovelChapter] {
        guard text.utf8.count > size else { return [NovelChapter(title: title, text: text)] }; var rem = text[...], out: [NovelChapter] = []
        while let bound = rem.index(rem.startIndex, offsetBy: size, limitedBy: rem.endIndex), bound < rem.endIndex {
            let split = rem[rem.index(bound, offsetBy: -1000)..<bound].lastIndex(of: "\n") ?? bound
            out.append(NovelChapter(title: out.isEmpty ? title : "\(title) · \(out.count + 1)", text: String(rem[..<split]))); rem = rem[split...]
        }
        out.append(NovelChapter(title: out.isEmpty ? title : "\(title) · \(out.count + 1)", text: String(rem))); return out
    }
    private static func decode(_ data: Data) throws -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let s = String(data: data, encoding: .utf16), s.rangeOfCharacter(from: binaryControls) == nil else { throw ReadingError.unreadable }; return s
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            guard utf8.rangeOfCharacter(from: binaryControls) == nil else { throw ReadingError.unreadable }; return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }
        let gb = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        guard let s = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(gb))), s.rangeOfCharacter(from: binaryControls) == nil else { throw ReadingError.unreadable }
        return s
    }
}
