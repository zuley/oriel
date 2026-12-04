import AppKit
import Combine
import Darwin
import UniformTypeIdentifiers

struct NoteRecord: Codable, Equatable, Identifiable {
    static let textLimit = 1_048_576
    var schema = 1
    let id: UUID
    var text: String
    let created: Date
    var updated: Date
    var pinned = false
    var deleted: Date?

    var title: String {
        var rem = text[...]
        while !rem.isEmpty {
            let end = rem.firstIndex(where: \.isNewline) ?? rem.endIndex, line = rem[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { let p = line.prefix(41); return String(p.prefix(40)) + (p.count > 40 ? "…" : "") }
            guard end != rem.endIndex else { break }; rem = rem[rem.index(after: end)...]
        }
        return L("未命名")
    }
}

enum NotesError: LocalizedError {
    case tooLarge, invalidRecord, unsupportedVersion
    static func message(_ error: Error) -> String {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: e.code) {
            case .fileWriteFileExists: return L("存储目录被同名文件占用，请检查便签的存储位置。")
            case .fileWriteNoPermission, .fileReadNoPermission: return L("没有访问便签目录的权限，请检查文件权限。")
            case .fileWriteOutOfSpace: return L("磁盘空间不足，请腾出空间后重试。")
            default: break
            }
        }
        return e.localizedDescription
    }
    var errorDescription: String? {
        switch self {
        case .tooLarge: L("这张便签已达到 1 MiB 上限，请拆成多张。")
        case .invalidRecord: L("便签文件损坏，原件已保留。")
        case .unsupportedVersion: L("这张便签来自较新版本，文件已保留。")
        }
    }
}

final class NotesStore {
    let root: URL
    private let files = FileManager.default, decoder = JSONDecoder(), encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
    private var known: [UUID: FileStamp] = [:]
    private(set) var verificationReads = 0
    private struct FileStamp: Equatable { let size: Int, modified: Date }
    struct Loaded { var records: [NoteRecord] = [], issues: [String] = [] }
    init(root: URL) { self.root = root }

    private func stamp(_ url: URL) -> FileStamp? {
        guard let a = try? files.attributesOfItem(atPath: url.path), let sz = a[.size] as? Int, let mod = a[.modificationDate] as? Date else { return nil }
        return FileStamp(size: sz, modified: mod)
    }

    func load() throws -> Loaded {
        guard files.fileExists(atPath: root.path) else { return Loaded() }
        let urls = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        var out = Loaded()
        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            do { let r = try read(url, id: id); out.records.append(r); known[r.id] = stamp(url) }
            catch NotesError.unsupportedVersion { out.issues.append(L("一张便签需要较新版本，原件已保留。")) }
            catch {
                do {
                    let backup = url.appendingPathExtension("backup"), r = try read(backup, id: id), rec = root.appending(path: "Recovery")
                    try files.createDirectory(at: rec, withIntermediateDirectories: true); try files.copyItem(at: url, to: rec.appending(path: "\(id)-\(UUID().uuidString).json"))
                    try Data(contentsOf: backup).write(to: url, options: .atomic); out.records.append(r); known[r.id] = stamp(url); out.issues.append(L("已恢复一张便签的上一份副本，损坏原件已保留。"))
                } catch { out.issues.append(L("一张便签无法读取，原件已保留，其余便签仍可使用。")) }
            }
        }
        return out
    }

    private func read(_ url: URL, id: String) throws -> NoteRecord {
        let data = try Data(contentsOf: url); struct Header: Decodable { let schema: Int }
        guard try decoder.decode(Header.self, from: data).schema == 1 else { throw NotesError.unsupportedVersion }
        let r = try decoder.decode(NoteRecord.self, from: data); guard r.id.uuidString == id else { throw NotesError.invalidRecord }
        guard r.text.utf8.count <= NoteRecord.textLimit else { throw NotesError.tooLarge }; return r
    }

    func save(_ record: NoteRecord) throws {
        guard record.text.utf8.count <= NoteRecord.textLimit else { throw NotesError.tooLarge }
        try files.createDirectory(at: root, withIntermediateDirectories: true); let url = root.appending(path: record.id.uuidString + ".json")
        if let cur = stamp(url) {
            if known[record.id] != cur { verificationReads += 1; _ = try read(url, id: record.id.uuidString) }
            let backup = url.appendingPathExtension("backup"), link = root.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
            do {
                try files.linkItem(at: url, to: link)
                guard Darwin.rename(link.path, backup.path) == 0 else { let code = errno; try? files.removeItem(at: link); throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            } catch { try Data(contentsOf: url).write(to: backup, options: .atomic) }
        }
        try encoder.encode(record).write(to: url, options: .atomic); known[record.id] = stamp(url)
    }
}

@MainActor
final class NoteDocument: ObservableObject, Identifiable {
    @Published private(set) var record: NoteRecord
    @Published private(set) var isPersisted: Bool
    @Published var errorMessage: String?
    private var savedRecord: NoteRecord?
    var changed: (() -> Void)?, commitEditing: (() -> Void)?
    let undo = UndoManager()
    var selection = NSRange(location: 0, length: 0), scrollY: CGFloat = 0, editorView: NSScrollView?
    nonisolated let id: UUID
    var text: String { record.text }
    var title: String { record.title }
    private(set) var lastEditChangedListing = false
    var isDirty: Bool {
        guard isPersisted else { return text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } }
        guard let s = savedRecord else { return true }
        return s.updated != record.updated || s.pinned != record.pinned || s.deleted != record.deleted || !Self.sameText(s.text, record.text)
    }
    init(record: NoteRecord, persisted: Bool) { id = record.id; self.record = record; isPersisted = persisted; savedRecord = persisted ? record : nil }

    @discardableResult func edit(_ text: String) -> Bool {
        guard text.utf8.count <= NoteRecord.textLimit else { errorMessage = NotesError.tooLarge.localizedDescription; return false }
        guard !Self.sameText(text, record.text) else { return true }
        let wasDirty = isDirty, oldTitle = title; record.text = text; record.updated = Date(); errorMessage = nil
        lastEditChangedListing = wasDirty != isDirty || oldTitle != title; changed?(); return true
    }
    nonisolated static func sameText(_ lhs: String, _ rhs: String) -> Bool { let l = lhs as NSString, r = rhs as NSString; return l === r || (l.length == r.length && l.isEqual(to: rhs)) }
    func releaseEditor() { commitEditing?(); commitEditing = nil; undo.removeAllActions(); editorView = nil }
    func accept(_ record: NoteRecord) { self.record = record; saved() }
    func saved() { savedRecord = record; isPersisted = true; errorMessage = nil }
}

@MainActor
final class NotesWorkspace: ObservableObject {
    static let shared = NotesWorkspace(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: Bundle.main.bundleIdentifier ?? "app.oriel.mac").appending(path: "Notes"))
    @Published private var loadedDocuments: [UUID: NoteDocument] = [:]
    @Published private var recoveryNotice: String?
    private var hasLoaded = false, pending: [UUID: (first: TimeInterval, last: TimeInterval)] = [:]
    private let store: NotesStore, automaticSaving: Bool, clock: () -> TimeInterval
    private var saveTimer: Timer?, saving = false, confirmingClose = false
    var onSaveBlocked: ((Set<UUID>?) -> Void)?
    var documents: [UUID: NoteDocument] { loadIfNeeded(); return loadedDocuments }
    var loadError: String? { loadIfNeeded(); return recoveryNotice }
    init(root: URL, automaticSaving: Bool = true, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock; store = NotesStore(root: root); self.automaticSaving = automaticSaving }

    private func loadIfNeeded() {
        guard !hasLoaded else { return }; hasLoaded = true
        do {
            let loaded = try store.load(); var docs: [UUID: NoteDocument] = [:]
            for r in loaded.records { let d = NoteDocument(record: r, persisted: true); observeEdits(to: d); docs[d.id] = d }
            loadedDocuments = docs; recoveryNotice = loaded.issues.isEmpty ? nil : loaded.issues.joined(separator: "\n")
        } catch { recoveryNotice = NotesError.message(error) }
    }
    func create() -> NoteDocument { loadIfNeeded(); let now = Date(), doc = NoteDocument(record: .init(id: UUID(), text: "", created: now, updated: now), persisted: false); observeEdits(to: doc); loadedDocuments[doc.id] = doc; return doc }
    func discardEmptyDraft(_ d: NoteDocument) { guard !d.isPersisted, !d.isDirty else { return }; loadedDocuments.removeValue(forKey: d.id); pending.removeValue(forKey: d.id); d.changed = nil }
    func acknowledgeRecovery() { recoveryNotice = nil }
    func revealStorage() { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: store.root.path) }

    func confirmCanClose(documentIDs: Set<UUID>? = nil) -> Bool {
        if !hasLoaded || documentIDs?.isEmpty == true { return true }
        guard !confirmingClose else { return false }; confirmingClose = true; defer { confirmingClose = false }
        while true {
            do { if let documentIDs { try save(documentIDs: documentIDs) } else { try saveAll() }; return true }
            catch {
                onSaveBlocked?(documentIDs); let msg = L("文字仍在小窗中。可以保留窗口后复制或导出，也可以修复磁盘问题后重试。\n\n") + NotesError.message(error)
                if NSAlert.make(L("便签尚未保存"), msg, buttons: [L("保留窗口"), L("重试保存")], level: .statusBar).runModal() != .alertSecondButtonReturn { return false }
            }
        }
    }
    private func observeEdits(to doc: NoteDocument) {
        doc.changed = { [weak self, weak doc] in
            guard let self, let doc else { return }; if doc.lastEditChangedListing { objectWillChange.send() }
            let now = clock(); pending[doc.id] = (pending[doc.id]?.first ?? now, now); scheduleSave()
        }
    }
    func list(query: String = "", trash: Bool = false) -> [NoteDocument] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return documents.values.filter { ($0.isPersisted || $0.isDirty) && ($0.record.deleted != nil) == trash && (q.isEmpty || $0.text.localizedCaseInsensitiveContains(q)) }
            .sorted { $0.record.pinned != $1.record.pinned ? $0.record.pinned : ($0.record.updated != $1.record.updated ? $0.record.updated > $1.record.updated : $0.id.uuidString < $1.id.uuidString) }
    }
    func setPinned(_ pinned: Bool, for d: NoteDocument) throws { try update(d) { $0.pinned = pinned } }
    func trash(_ d: NoteDocument) throws { try update(d) { $0.deleted = Date() } }
    func restore(_ d: NoteDocument) throws { try update(d) { $0.deleted = nil } }
    private func update(_ d: NoteDocument, change: (inout NoteRecord) -> Void) throws {
        d.commitEditing?(); var r = d.record; change(&r)
        do { try store.save(r); d.accept(r); pending.removeValue(forKey: d.id); objectWillChange.send() } catch { d.errorMessage = NotesError.message(error); throw error }
    }
    private func scheduleSave() {
        saveTimer?.invalidate(); saveTimer = nil; guard automaticSaving, !saving, let due = pending.values.map({ min($0.last + 0.3, $0.first + 2) }).min() else { return }
        saveTimer = Timer.common(interval: max(0.001, due - clock())) { [weak self] in try? self?.saveIfDue() }
    }
    func saveIfDue() throws {
        let now = clock(), due = Set(pending.compactMap { min($1.last + 0.3, $1.first + 2) <= now ? $0 : nil }); guard !due.isEmpty else { scheduleSave(); return }
        try save(commitEditing: false, documentIDs: due)
    }
    func saveAll() throws { loadIfNeeded(); try save(commitEditing: true) }
    func save(documentIDs: Set<UUID>) throws { try save(commitEditing: true, documentIDs: documentIDs) }
    private func save(commitEditing: Bool, documentIDs: Set<UUID>? = nil) throws {
        guard hasLoaded, !saving, documentIDs?.isEmpty != true else { return }; saving = true; defer { saving = false; scheduleSave() }
        saveTimer?.invalidate(); saveTimer = nil; let targets = documentIDs.map { $0.compactMap { loadedDocuments[$0] } } ?? Array(loadedDocuments.values)
        if commitEditing { targets.forEach { $0.commitEditing?() } }; var failure: Error?
        for d in targets {
            do { if d.isDirty { try store.save(d.record); d.saved() }; pending.removeValue(forKey: d.id) }
            catch { if !commitEditing { pending.removeValue(forKey: d.id) }; d.errorMessage = NotesError.message(error); failure = failure ?? error }
        }
        objectWillChange.send(); if let failure { throw failure }
    }
}

@MainActor
final class NotesSession: ObservableObject {
    let workspace: NotesWorkspace
    @Published var document: NoteDocument
    @Published var showingList = false
    @Published var showingTrash = false
    @Published var query = ""
    @Published var exporting = false
    var choosingNote = false, focusSearch: (() -> Void)?
    private var savePanel: NSSavePanel?
    init(workspace: NotesWorkspace = .shared, document: NoteDocument? = nil) {
        self.workspace = workspace; self.document = document ?? workspace.list().max { $0.record.updated < $1.record.updated } ?? workspace.create()
    }
    func select(_ document: NoteDocument) {
        try? workspace.save(documentIDs: [self.document.id]); let prev = self.document; if prev.id != document.id { prev.releaseEditor() }
        self.document = document; showingList = false; showingTrash = false; query = ""; if prev.id != document.id { workspace.discardEmptyDraft(prev) }
    }
    func showList() { try? workspace.save(documentIDs: [document.id]); showingList = true; showingTrash = false; focusSearch?() }
    func find() {
        guard document.record.deleted == nil else { showList(); return }
        if showingList { showingList = false; showingTrash = false; DispatchQueue.main.async { [weak self] in self?.performFind(.showFindInterface, fallbackToList: true) } }
        else { performFind(.showFindInterface, fallbackToList: true) }
    }
    func findNext(backwards: Bool) { performFind(backwards ? .previousMatch : .nextMatch, fallbackToList: false) }
    private func performFind(_ action: NSTextFinder.Action, fallbackToList: Bool) {
        guard let ed = document.editorView?.documentView as? NotesTextView, !ed.compact, (!fallbackToList || ed.window != nil) else { if fallbackToList { showList() }; return }
        let item = NSMenuItem(); item.tag = action.rawValue; ed.performTextFinderAction(item)
    }
    func export(in window: NSWindow) {
        guard savePanel == nil else { return }; document.commitEditing?(); let text = document.text, p = NSSavePanel()
        p.allowedContentTypes = [.plainText]; p.canCreateDirectories = true
        p.nameFieldStringValue = document.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".txt"
        savePanel = p; exporting = true
        p.beginSheetModal(for: window) { [weak self, weak document] res in
            guard let self else { return }
            if res == .OK, let url = p.url { do { try Data(text.utf8).write(to: url, options: .atomic) } catch { document?.errorMessage = L("导出失败：") + NotesError.message(error) } }
            savePanel = nil; exporting = false
        }
    }
    func dispose() { document.releaseEditor(); savePanel?.cancel(nil); savePanel = nil; workspace.discardEmptyDraft(document) }
}
