import Foundation

struct DataExport {
    let source: URL
    private let files = FileManager.default
    enum ExportError: LocalizedError {
        case insideSource, symbolicLink, invalidStaging
        var errorDescription: String? {
            switch self {
            case .insideSource: L("请选择 Oriel 数据目录之外的位置。")
            case .symbolicLink: L("数据目录包含符号链接，导出已停止，原文件未改动。")
            case .invalidStaging: L("导出临时目录无效，请重新导出。")
            }
        }
    }

    @MainActor func export(to destination: URL, notes: NotesWorkspace, library: NovelLibrary, defaults: UserDefaults) async throws -> URL {
        try notes.saveAll(); library.flushPlaces()
        let staging = try prepare(in: destination, preferences: Self.preferences(defaults)); defer { try? files.removeItem(at: staging) }
        try copyNotes(to: staging); try await library.shelf.exportSnapshot(to: staging.appending(path: "Books")); try Task.checkCancellation()
        return try finish(staging)
    }
    func prepare(in destination: URL, preferences: [String: Any]) throws -> URL {
        let src = source.resolvingSymlinksInPath().standardizedFileURL.path, dst = destination.resolvingSymlinksInPath().standardizedFileURL.path
        guard dst != src, !dst.hasPrefix(src + "/") else { throw ExportError.insideSource }
        let staging = destination.appending(path: ".oriel-export-" + UUID().uuidString)
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            try PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0).write(to: staging.appending(path: "preferences.plist"), options: .atomic)
            return staging
        } catch { try? files.removeItem(at: staging); throw error }
    }
    func copyNotes(to staging: URL) throws {
        let notes = source.appending(path: "Notes"); guard files.fileExists(atPath: notes.path) else { return }
        try Self.checkLinks(notes); try files.copyItem(at: notes, to: staging.appending(path: "Notes"))
    }
    func finish(_ staging: URL) throws -> URL {
        guard staging.lastPathComponent.hasPrefix(".oriel-export-") else { throw ExportError.invalidStaging }
        try Data(L10n.exportReadme().utf8).write(to: staging.appending(path: L("说明.txt")))
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        let out = staging.deletingLastPathComponent().appending(path: "Oriel-\(f.string(from: Date()))-\(UUID().uuidString.prefix(6))")
        try files.moveItem(at: staging, to: out); return out
    }
    static func preferences(_ defaults: UserDefaults) -> [String: Any] {
        defaults.dictionaryRepresentation().filter { k, _ in
            k.hasPrefix("window.defaults.") || k == "management.openAtLaunch" || k.hasPrefix("novel.") || k == "watchlist.symbols.v1" ||
            k == L10n.languageKey || k == OrielPalette.appearanceKey || k == AppPreferences.stockColorSchemeKey
        }
    }
    private static func checkLinks(_ url: URL) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey], v = try url.resourceValues(forKeys: keys)
        guard v.isSymbolicLink != true else { throw ExportError.symbolicLink }
        if v.isDirectory == true { for item in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys)) { try checkLinks(item) } }
    }
}
