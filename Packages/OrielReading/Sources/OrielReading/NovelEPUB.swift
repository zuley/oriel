import Foundation
import ZIPFoundation

public struct ParsedNovel: Sendable { public var title, author: String?; public let chapters: [NovelChapter] }
private extension XMLNode {
    func elements(_ xpath: String) throws -> [XMLElement] { try nodes(forXPath: xpath).compactMap { $0 as? XMLElement } }
    func firstText(_ xpath: String) throws -> String? { try nodes(forXPath: xpath).first?.stringValue }
}

public enum NovelEPUB {
    public static func read(_ data: Data) throws -> ParsedNovel {
        guard data.count <= NovelText.limit else { throw ReadingError.oversized }
        let archive: Archive; do { archive = try Archive(data: data, accessMode: .read) } catch { throw ReadingError.damaged }
        var entries: [String: Entry] = [:]
        for (i, e) in archive.enumerated() { guard i < 10_000 else { throw ReadingError.oversized }; if e.type == .file { entries[e.path] = e } }
        var remaining = NovelText.limit
        func doc(_ path: String) throws -> XMLDocument {
            try Task.checkCancellation(); guard let entry = entries[path] else { throw ReadingError.damaged }
            let limit = min(remaining, 8 * 1024 * 1024); guard entry.uncompressedSize <= limit else { throw ReadingError.oversized }
            var bytes = Data()
            let crc = try archive.extract(entry) { chunk in guard chunk.count <= limit - bytes.count else { throw ReadingError.oversized }; bytes.append(chunk) }
            guard crc == entry.checksum else { throw ReadingError.damaged }; remaining -= bytes.count
            let utf16 = bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff])
            guard var xml = String(data: bytes, encoding: utf16 ? .utf16 : .utf8), !xml.contains("\0"), !xml.contains("<!ENTITY") else { throw ReadingError.damaged }
            xml = xml.replacingOccurrences(of: "&nbsp;", with: "&#160;")
            return try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
        }
        guard let pkgPath = try doc("META-INF/container.xml").firstText("//*[local-name()='rootfile']/@full-path") else { throw ReadingError.damaged }
        let pkg = try doc(pkgPath), title = try pkg.firstText("//*[local-name()='metadata']/*[local-name()='title']"), author = try pkg.firstText("//*[local-name()='metadata']/*[local-name()='creator']")
        var manifest: [String: String] = [:], skipped = Set<String>(), nav: String?, ncx: String?
        for item in try pkg.elements("//*[local-name()='manifest']/*[local-name()='item']") {
            guard let id = item.attr("id"), let href = item.attr("href"), let t = target(href, relativeTo: pkgPath) else { continue }
            let type = item.attr("media-type")
            if item.attr("properties")?.split(separator: " ").contains("nav") == true { nav = t.path; skipped.insert(id) }
            else if type == "application/x-dtbncx+xml" { ncx = t.path; skipped.insert(id) }
            else if type == "application/xhtml+xml" || type == "text/html" { manifest[id] = t.path } else { skipped.insert(id) }
        }
        var toc: [String: [String: String]] = [:]
        if let path = nav ?? ncx, let idx = try? doc(path) {
            let isNCX = nav == nil, q = isNCX ? "//*[local-name()='navPoint']" : "//*[local-name()='nav'][@*[local-name()='type']='toc']//*[local-name()='a']"
            for node in try idx.elements(q) {
                let href = isNCX ? try node.firstText("./*[local-name()='content']/@src") : node.attr("href")
                let label = (isNCX ? try node.firstText("./*[local-name()='navLabel']") : node.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let href, let label, !label.isEmpty, let link = target(href, relativeTo: path) else { continue }; toc[link.path, default: [:]][link.fragment] = label
            }
        }
        var chapters: [NovelChapter] = []
        for item in try pkg.elements("//*[local-name()='spine']/*[local-name()='itemref']") where item.attr("linear") != "no" {
            guard let id = item.attr("idref") else { throw ReadingError.damaged }; if skipped.contains(id) { continue }
            guard let path = manifest[id] else { throw ReadingError.damaged }; chapters += try readPage(doc(path), targets: toc[path] ?? [:], number: chapters.count + 1)
        }
        guard !chapters.isEmpty else { throw ReadingError.unsupported }; return ParsedNovel(title: title, author: author, chapters: chapters)
    }

    private static func target(_ href: String, relativeTo doc: String) -> (path: String, fragment: String)? {
        let parts = href.components(separatedBy: "#"); guard let path = parts[0].removingPercentEncoding, !path.hasPrefix("/"), !path.contains(":") else { return nil }
        var comps = doc.split(separator: "/").map(String.init)
        if !path.isEmpty {
            _ = comps.popLast()
            for c in path.split(separator: "/") where c != "." { if c == ".." { guard comps.popLast() != nil else { return nil } } else { comps.append(String(c)) } }
        }
        return (comps.joined(separator: "/"), parts.dropFirst().first?.removingPercentEncoding ?? "")
    }

    private static func readPage(_ page: XMLDocument, targets: [String: String], number: Int) throws -> [NovelChapter] {
        guard let body = try page.nodes(forXPath: "//*[local-name()='body']").first else { return [] }
        let heading = try body.firstText(".//*[local-name()='h1' or local-name()='h2' or local-name()='h3']"), head = try page.firstText("//*[local-name()='head']/*[local-name()='title']")
        var title = [targets[""], heading, head].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: { !$0.isEmpty }) ?? "第 \(number) 节"
        var chapters: [NovelChapter] = [], blocks: [String] = [], line = ""
        func flush() { let t = line.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { blocks.append(t) }; line = "" }
        func finish() { flush(); if !blocks.isEmpty { chapters += NovelText.sections(title: title, text: blocks.joined(separator: "\n\n")) }; blocks.removeAll(keepingCapacity: true) }
        func visit(_ node: XMLNode) {
            if node.kind == .text { line += (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression); return }
            guard let el = node as? XMLElement else { return }; let name = el.localName?.lowercased() ?? ""
            if ["script", "style", "svg", "noscript"].contains(name) { return }
            if let id = el.attr("id"), let next = targets[id] { finish(); title = next }
            if ["h1", "h2", "h3"].contains(name), blocks.isEmpty, el.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == title { return }
            if name == "pre" { flush(); line = el.stringValue ?? ""; flush(); return }
            let block = ["p", "div", "section", "li", "blockquote", "br", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name)
            if block { flush() }; el.children?.forEach(visit); if block { flush() }
        }
        visit(body); finish(); return chapters
    }
}

private extension XMLElement { func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue } }
