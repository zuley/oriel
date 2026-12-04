import AppKit
import Combine
import OrielReading
import UniformTypeIdentifiers

@MainActor
final class NovelLibrary: ObservableObject {
    let shelf: NovelShelf, places: ReadingPlaces
    @Published private(set) var books: [ShelfBook] = []
    let removedBook = PassthroughSubject<String, Never>()
    private var revision = 0, lastActiveBookID: String?, pendingPlaces: [String: ReadingPlace] = [:]
    private var placeFlush: Task<Void, Never>?, terminationObserver: NSObjectProtocol?
    private let placeDelay: Duration, openBooks = NSMapTable<NSString, ChapterBox>.strongToWeakObjects()
    final class ChapterBox { let chapters: [NovelChapter]; init(_ chapters: [NovelChapter]) { self.chapters = chapters } }

    init(root: URL? = nil, defaults: UserDefaults = .standard, placeDelay: Duration = .seconds(1)) {
        places = ReadingPlaces(defaults: defaults); self.placeDelay = placeDelay
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        shelf = NovelShelf(root: root ?? support.appending(path: Bundle.main.bundleIdentifier ?? "app.oriel.mac").appending(path: "Books"))
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.flushPlaces() } }
    }
    func chapters(of book: ShelfBook) async throws -> ChapterBox {
        if let open = openBooks.object(forKey: book.id as NSString) { return open }
        let box = ChapterBox(try await shelf.chapters(of: book)); if let open = openBooks.object(forKey: book.id as NSString) { return open }
        openBooks.setObject(box, forKey: book.id as NSString); return box
    }
    func invalidateChapters(for book: ShelfBook) { openBooks.removeObject(forKey: book.id as NSString) }
    func place(for book: String) -> ReadingPlace { pendingPlaces[book] ?? places.place(for: book) }
    func flushPlaces() { placeFlush?.cancel(); placeFlush = nil; let pending = pendingPlaces; pendingPlaces = [:]; pending.forEach { places.save($1, for: $0) } }
    func refresh() async throws { revision += 1; let v = revision, result = try await shelf.books(); if v == revision { books = result } }

    func savePlace(book: String, chapter: Int, offset: Int) {
        let prev = place(for: book)
        if lastActiveBookID != book || prev.chapter != chapter || prev.updated == nil {
            pendingPlaces[book] = nil; places.save(book: book, chapter: chapter, offset: offset); lastActiveBookID = book; objectWillChange.send(); return
        }
        pendingPlaces[book] = ReadingPlace(chapter: chapter, offset: offset, updated: Date()); guard placeFlush == nil else { return }; let delay = placeDelay
        placeFlush = Task { [weak self] in do { try await Task.sleep(for: delay) } catch { return }; self?.placeFlush = nil; self?.flushPlaces() }
    }
    func addMark(book: ShelfBook, chapter: Int, offset: Int, excerpt: String) { places.addMark(book: book.id, chapter: chapter, offset: offset, excerpt: excerpt); objectWillChange.send() }
    func removeMark(book: ShelfBook, mark: ReadingMark) { places.removeMark(book: book.id, mark: mark); objectWillChange.send() }
    var recent: [ShelfBook] { books.map { ($0, place(for: $0.id).updated ?? $0.added) }.sorted { $0.1 > $1.1 }.map(\.0) }
    func remove(_ book: ShelfBook) async throws {
        try await shelf.remove(book); pendingPlaces[book.id] = nil; openBooks.removeObject(forKey: book.id as NSString)
        places.remove(book: book.id); removedBook.send(book.id); try await refresh()
    }
}

@MainActor
final class NovelSession: ObservableObject {
    enum Section { case shelf, reading, contents, bookmarks, search }
    private enum Request { case files([URL]), saved(ShelfBook), replaceLocal(ShelfBook) }
    let library: NovelLibrary
    @Published var section: Section = .shelf
    @Published var notice: String?
    @Published private(set) var markConfirmation = false
    @Published private(set) var busy: String?
    @Published private(set) var book: ShelfBook? { didSet { if book?.id != oldValue?.id { onBookChanged?() } } }
    @Published private(set) var chapters: [NovelChapter] = []
    @Published private(set) var chapter = 0
    var onBookChanged: (() -> Void)?
    private(set) var offset = 0, highlight: NSRange?
    private var openBook: NovelLibrary.ChapterBox?, confirmationTask: Task<Void, Never>?, work: Task<Void, Never>?
    private var filePanel: NSOpenPanel?, removalSubscription: AnyCancellable?, openingBookID: String?, retryRequest: Request?, initialized = false
    var choosingFile: Bool { filePanel != nil }
    var retryTitle: String? { switch retryRequest { case .replaceLocal: L("重新导入"); case nil: nil; default: L("重试") } }

    init(library: NovelLibrary) {
        self.library = library
        removalSubscription = library.removedBook.sink { [weak self] id in guard let self else { return }; if openingBookID == id { cancel(); showShelf() } else if book?.id == id { showShelf() } }
    }
    func start() {
        if section == .reading, busy == nil, let book { library.savePlace(book: book.id, chapter: chapter, offset: offset) }
        guard !initialized else { return }; initialized = true; run(label: nil) { [self] in try await library.refresh(); try Task.checkCancellation() }
    }
    func importFile(in window: NSWindow, replacing book: ShelfBook? = nil) {
        guard filePanel == nil else { return }; let p = NSOpenPanel()
        p.allowedContentTypes = book?.sourceID == nil ? [.plainText, UTType(filenameExtension: "epub")!] : [.plainText]
        p.canChooseDirectories = false; p.allowsMultipleSelection = book == nil; p.prompt = L("导入")
        p.message = book.map { $0.sourceID == nil ? L("选择导入时的原文件以修复本书") : L("选择同版书籍的原始 TXT 文件") } ?? L("选择 TXT 或 EPUB 小说"); filePanel = p
        p.beginSheetModal(for: window) { [weak self, weak p] res in guard let self, let p, filePanel === p else { return }; filePanel = nil; if res == .OK { openFiles(p.urls, replacing: book) } }
    }
    func openFiles(_ urls: [URL], replacing book: ShelfBook? = nil) {
        guard let first = urls.first else { return }
        run(label: L("正在导入"), retry: book.map(Request.replaceLocal) ?? .files(urls)) { [self] in
            if let book { let repaired = try await library.shelf.replace(file: first, of: book); library.invalidateChapters(for: book); try await present(repaired); return }
            if urls.count == 1 { try await present(try await library.shelf.add(file: first)); return }
            let result: NovelImportResult
            do { result = try await library.shelf.add(files: urls) { [weak self] idx in await MainActor.run { if !Task.isCancelled { self?.busy = L("正在导入 %@ / %@", "\(idx)", "\(urls.count)") } } } }
            catch is CancellationError { try await library.refresh(); throw CancellationError() }
            try await library.refresh(); try Task.checkCancellation(); showShelf()
            if let fail = result.failures.first { retryRequest = .files(result.failures.map(\.file)); notice = L("已入架 %@ 本，%@ 份失败。%@ · %@", "\(result.books.count)", "\(result.failures.count)", fail.file.lastPathComponent, fail.reason) }
            else { notice = L("已加入书架 · %@ 本", "\(result.books.count)") }
        }
    }
    func open(_ saved: ShelfBook) { run(label: L("正在打开"), retry: .saved(saved)) { [self] in try await present(saved) } }
    private func present(_ saved: ShelfBook) async throws {
        try Task.checkCancellation(); openingBookID = saved.id; defer { if !Task.isCancelled { openingBookID = nil } }
        let box = try await library.chapters(of: saved), text = box.chapters; try await library.refresh(); try Task.checkCancellation()
        let place = library.place(for: saved.id); highlight = nil; book = saved; openBook = box; chapters = text
        chapter = min(place.chapter, text.count - 1); offset = min(place.offset, (text[chapter].text as NSString).length); section = .reading; library.savePlace(book: saved.id, chapter: chapter, offset: offset)
    }
    func saveOffset(_ pos: Int, bookID: String, index: Int) { guard book?.id == bookID, index == chapter, section == .reading, pos != offset else { return }; offset = pos; library.savePlace(book: bookID, chapter: index, offset: pos) }
    func turn(to index: Int) { guard chapters.indices.contains(index), book != nil else { return }; if index == chapter { highlight = nil; section = .reading } else { jump(to: index, offset: 0) } }
    func jump(to index: Int, offset requested: Int, length: Int = 0) {
        guard chapters.indices.contains(index), let book else { return }
        let count = (chapters[index].text as NSString).length; offset = min(max(0, requested), count); chapter = index
        highlight = length > 0 ? NSRange(location: offset, length: min(length, count - offset)) : nil; library.savePlace(book: book.id, chapter: index, offset: offset); section = .reading
    }
    func markHere() {
        guard let book, chapters.indices.contains(chapter) else { return }
        let text = chapters[chapter].text as NSString, start = min(offset, text.length), range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(45, text.length - start)))
        library.addMark(book: book, chapter: chapter, offset: start, excerpt: text.substring(with: range).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        confirmationTask?.cancel(); markConfirmation = true
        confirmationTask = Task { [weak self] in do { try await Task.sleep(for: .seconds(1)) } catch { return }; self?.markConfirmation = false }
    }
    func showShelf() { library.flushPlaces(); book = nil; chapters = []; openBook = nil; section = .shelf }
    func remove(_ saved: ShelfBook) { run(label: L("正在移除")) { [self] in try await library.remove(saved); if book?.id == saved.id { showShelf() } } }
    func retry(chooseFile: (ShelfBook?) -> Void) {
        switch retryRequest { case .files(let urls): openFiles(urls); case .saved(let saved): open(saved); case .replaceLocal(let book): chooseFile(book); case nil: break }
    }
    func cancel() { openingBookID = nil; work?.cancel(); work = nil; busy = nil }
    func dispose() { library.flushPlaces(); cancel(); onBookChanged = nil; confirmationTask?.cancel(); confirmationTask = nil; removalSubscription?.cancel(); removalSubscription = nil; let p = filePanel; filePanel = nil; p?.cancel(nil) }
    private func run(label: String?, retry: Request? = nil, _ action: @escaping @MainActor () async throws -> Void) {
        initialized = true; cancel(); retryRequest = nil; notice = nil; busy = label
        work = Task { [weak self] in
            do { try await action() } catch {
                if !Task.isCancelled {
                    if case ReadingError.damaged = error, case .saved(let book) = retry { self?.retryRequest = .replaceLocal(book) } else { self?.retryRequest = retry }
                    self?.notice = L((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            }
            if !Task.isCancelled { self?.busy = nil; self?.work = nil }
        }
    }
}
