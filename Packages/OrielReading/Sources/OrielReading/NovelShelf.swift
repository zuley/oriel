import CryptoKit
import Foundation

public struct ShelfBook: Codable, Identifiable, Equatable, Sendable { public let id, title: String, author: String?, chapterCount: Int, sourceID: Int?, added: Date }
public struct NovelImportResult: Sendable { public struct Failure: Sendable { public let file: URL, reason: String }; public let books: [ShelfBook], failures: [Failure] }

public actor NovelShelf {
    private let root: URL, files = FileManager.default
    public init(root: URL) { self.root = root }

    public func books() throws -> [ShelfBook] {
        guard files.fileExists(atPath: root.path) else { return [] }
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { folder in (try? metadata(at: folder)).flatMap { $0.id == folder.lastPathComponent ? $0 : nil } }.sorted { $0.added > $1.added }
    }
    public func add(file: URL) throws -> ShelfBook { try importFile(file, replacing: nil) }
    public func replace(file: URL, of book: ShelfBook) throws -> ShelfBook { try importFile(file, replacing: book) }
    public func add(data: Data, name: String) throws -> ShelfBook { try importBook(data: data, name: name, replacing: nil) }

    private func importFile(_ file: URL, replacing book: ShelfBook?) throws -> ShelfBook {
        let granted = file.startAccessingSecurityScopedResource(); defer { if granted { file.stopAccessingSecurityScopedResource() } }
        return try importBook(data: Self.readFile(file), name: file.lastPathComponent, replacing: book)
    }

    public func add(files urls: [URL], progress: @Sendable (Int) async -> Void = { _ in }) async throws -> NovelImportResult {
        var books: [ShelfBook] = [], seen = Set<String>(), failures: [NovelImportResult.Failure] = []
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation(); await progress(i + 1)
            do { let b = try add(file: url); if seen.insert(b.id).inserted { books.append(b) } }
            catch is CancellationError { throw CancellationError() } catch { failures.append(.init(file: url, reason: error.localizedDescription)) }
        }
        return .init(books: books, failures: failures)
    }

    public nonisolated static func readFile(_ url: URL) throws -> Data {
        let v = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]); guard v.isRegularFile == true else { throw ReadingError.unsupported }
        guard (v.fileSize ?? 0) <= NovelText.limit else { throw ReadingError.oversized }
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }; var data = Data()
        while let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try Task.checkCancellation(); guard chunk.count <= NovelText.limit - data.count else { throw ReadingError.oversized }; data.append(chunk)
        }
        return data
    }

    private func importBook(data: Data, name: String, replacing target: ShelfBook?) throws -> ShelfBook {
        try Task.checkCancellation(); guard data.count <= NovelText.limit else { throw ReadingError.oversized }
        if let target { _ = try directory(of: target) }
        let fileName = URL(fileURLWithPath: name), hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let id = target?.id ?? hash, final = root.appending(path: id), exists = files.fileExists(atPath: final.path)
        let prior = exists ? (try? metadata(at: final)).flatMap { $0.id == id ? $0 : nil } : nil
        if let target {
            guard exists else { throw ReadingError.damaged }
            if let sourceID = target.sourceID {
                let header = String(decoding: data.prefix(8192), as: UTF8.self)
                guard target.id == "pg-\(sourceID)", fileName.pathExtension.lowercased() == "txt", header.localizedCaseInsensitiveContains("[ebook #\(sourceID)]") else { throw ReadingError.wrongEdition }
            } else { guard hash == target.id else { throw ReadingError.wrongEdition } }
        } else if let prior { do { _ = try chapters(of: prior); return prior } catch ReadingError.damaged {} }
        let parsed: ParsedNovel
        switch fileName.pathExtension.lowercased() {
        case "txt": parsed = try ParsedNovel(title: nil, author: nil, chapters: NovelText.chapters(data: data, legacyGutenberg: target?.sourceID != nil))
        case "epub": parsed = try NovelEPUB.read(data)
        default: throw ReadingError.unsupported
        }
        let title = prior?.title ?? target?.title ?? parsed.title.flatMap { $0.isEmpty ? nil : $0 } ?? fileName.deletingPathExtension().lastPathComponent
        let book = ShelfBook(id: id, title: title, author: target?.author ?? parsed.author, chapterCount: parsed.chapters.count, sourceID: target?.sourceID, added: prior?.added ?? target?.added ?? Date())
        let staging = root.appending(path: ".import-" + UUID().uuidString); try files.createDirectory(at: staging, withIntermediateDirectories: true); defer { try? files.removeItem(at: staging) }
        let enc = JSONEncoder(); try enc.encode(parsed.chapters).write(to: staging.appending(path: "chapters.json")); try enc.encode(book).write(to: staging.appending(path: "book.json"))
        try Task.checkCancellation(); if exists { _ = try files.replaceItemAt(final, withItemAt: staging) } else { try files.moveItem(at: staging, to: final) }
        return book
    }

    public func chapters(of book: ShelfBook) throws -> [NovelChapter] {
        let url = try directory(of: book).appending(path: "chapters.json")
        guard files.fileExists(atPath: url.path) else { throw ReadingError.damaged }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let chapters = try? JSONDecoder().decode([NovelChapter].self, from: bytes), !chapters.isEmpty, chapters.count == book.chapterCount else { throw ReadingError.damaged }
        return chapters
    }
    public func exportSnapshot(to destination: URL) throws {
        guard files.fileExists(atPath: root.path) else { try files.createDirectory(at: destination, withIntermediateDirectories: true); return }
        try validateExportTree(root); try files.copyItem(at: root, to: destination)
    }
    private func validateExportTree(_ url: URL) throws {
        try Task.checkCancellation(); let v = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]); guard v.isSymbolicLink != true else { throw ReadingError.damaged }
        if v.isDirectory == true { for item in try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) { try validateExportTree(item) } }
    }
    public func remove(_ book: ShelfBook) throws { try files.removeItem(at: directory(of: book)) }
    private func directory(of book: ShelfBook) throws -> URL {
        guard !book.id.isEmpty, book.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { throw ReadingError.damaged }; return root.appending(path: book.id)
    }
    private func metadata(at folder: URL) throws -> ShelfBook { try JSONDecoder().decode(ShelfBook.self, from: Data(contentsOf: folder.appending(path: "book.json"))) }
}
