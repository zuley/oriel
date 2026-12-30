import AppKit
import OrielTerminal
import SwiftUI

enum PageSurface { case reading, terminal }

@MainActor
protocol PageHost: AnyObject {
    var hostWindow: NSPanel { get }
    var canManageTabs: Bool { get }
    var isGeometryInteracting: Bool { get }
    func isPresenting(_ page: TabPage) -> Bool
    func pageTitleChanged(_ page: TabPage)
    func pageFinished(_ page: TabPage)
    func openNote(_ document: NoteDocument, from page: NotesPage)
    func noteIsOpenElsewhere(_ id: UUID) -> Bool
}

@MainActor
protocol TabPage: AnyObject {
    var kind: PageKind { get }
    var view: NSView { get }
    var title: String { get }
    var surface: PageSurface { get }
    func didOpen()
    func didActivate()
    func willDeactivate()
    func windowVisibilityChanged(_ visible: Bool)
    func windowWillConceal()
    func commitEditing()
    func dismissPopovers()
    func hasEditingFocus(_ responder: NSResponder) -> Bool
    var keepsWindowVisible: Bool { get }
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool
    var canGoBackWithin: Bool { get }
    func goBackWithin()
    var handlesForward: Bool { get }
    func goForwardWithin()
    var isFinished: Bool { get }
    func dispose()
}

extension TabPage {
    var surface: PageSurface { .reading }
    func didOpen() {}
    func didActivate() {}
    func willDeactivate() {}
    func windowVisibilityChanged(_ visible: Bool) {}
    func windowWillConceal() {}
    func commitEditing() {}
    func dismissPopovers() {}
    func hasEditingFocus(_ responder: NSResponder) -> Bool { false }
    var keepsWindowVisible: Bool { false }
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool { false }
    var canGoBackWithin: Bool { false }
    func goBackWithin() {}
    var handlesForward: Bool { false }
    func goForwardWithin() {}
    var isFinished: Bool { false }
}

@MainActor func pageHostingView<Content: View>(_ root: Content) -> NSHostingView<Content> { let v = NSHostingView(rootView: root); v.sizingOptions = []; return v }

@MainActor
struct PageFactory {
    let library: NovelLibrary, watchlist: StockWatchlist, notes: NotesWorkspace
    func make(_ kind: PageKind, host: PageHost, frame: NSRect) -> TabPage {
        switch kind {
        case .terminal: TerminalPage(host: host, frame: frame)
        case .novel: NovelPage(host: host, library: library)
        case .stocks: StocksPage(host: host, watchlist: watchlist)
        case .notes: NotesPage(host: host, workspace: notes)
        case .browser: BrowserPage(host: host, frame: frame)
        }
    }
}

@MainActor
final class TerminalPage: TabPage {
    let kind = PageKind.terminal, surface = PageSurface.terminal
    private let terminal: ShellTerminalView
    private weak var host: PageHost?
    var view: NSView { terminal }
    var title: String { terminal.workingDirectoryName ?? L("终端") }
    var foregroundJobGroup: pid_t? { terminal.foregroundJobGroup }
    var isFinished: Bool { !terminal.isRunning }
    var shellPID: pid_t { terminal.shellPID }
    init(host: PageHost, frame: NSRect) { self.host = host; terminal = ShellTerminalView(frame: frame) }
    func didOpen() {
        terminal.onTitleChange = { [weak self] in guard let self else { return }; host?.pageTitleChanged(self) }
        terminal.onExit = { [weak self] in guard let self else { return }; terminal.removeFromSuperview(); host?.pageFinished(self) }
        if !terminal.launchShell() { terminal.feed(text: "\u{1b}[33m" + L("无法启动 Shell。返回首页后可重试。") + "\u{1b}[0m\r\n") }
        terminal.setAccessibilityLabel(L("终端"))
    }
    func didActivate() { terminal.nativeBackgroundColor = OrielPalette.terminal; terminal.nativeForegroundColor = OrielPalette.terminalInk; host?.hostWindow.makeFirstResponder(terminal) }
    func hasEditingFocus(_ responder: NSResponder) -> Bool { responder === terminal }
    func dispose() { terminal.endSession(); terminal.removeFromSuperview() }
}

@MainActor
final class NovelPage: TabPage {
    let kind = PageKind.novel, view: NSView, session: NovelSession
    private weak var host: PageHost?
    var title: String { session.book?.title ?? L("小说") }
    var bookID: String? { session.book?.id }
    var retainedTextBytes: UInt64 { session.chapters.reduce(0) { $0 + UInt64($1.title.utf8.count + $1.text.utf8.count) } }

    init(host: PageHost, library: NovelLibrary) {
        self.host = host; let session = NovelSession(library: library); self.session = session; weak var page: NovelPage?
        view = pageHostingView(NovelView(session: session, library: library) { [weak host] book in
            guard let host, let page, host.canManageTabs, host.isPresenting(page) else { return }
            page.session.importFile(in: host.hostWindow, replacing: book)
        })
        page = self; session.onBookChanged = { [weak self, weak host] in guard let self else { return }; host?.pageTitleChanged(self) }
    }
    func openFiles(_ urls: [URL]) { session.start(); session.openFiles(urls) }
    func hasEditingFocus(_ responder: NSResponder) -> Bool { (responder as? NSTextView)?.isEditable == true }
    var keepsWindowVisible: Bool { session.choosingFile }
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool {
        guard modifiers == .command, let host else { return false }
        switch key {
        case "o": session.importFile(in: host.hostWindow); return true
        case "f" where session.section == .reading: session.section = .search; return true
        case "d" where session.section == .reading: session.markHere(); return true
        default: return false
        }
    }
    func dispose() { session.dispose(); view.removeFromSuperview() }
}

@MainActor
final class StocksPage: TabPage {
    let kind = PageKind.stocks, view: NSView
    var title: String { L("自选股") }
    private weak var host: PageHost?
    private let watchlist: StockWatchlist, chart = StockChartHover(), commands = StocksCommands(), visibilityOwner = UUID().uuidString

    init(host: PageHost, watchlist: StockWatchlist) {
        self.host = host; self.watchlist = watchlist; let chart = self.chart; weak var page: StocksPage?
        view = pageHostingView(StocksView(list: watchlist, commands: commands, onStockHover: { [weak host] symbol, inside in
            guard let host, let page, host.isPresenting(page) else { return }
            if !inside { chart.exit(symbol.id) } else if host.canManageTabs && !host.isGeometryInteracting { chart.enter(symbol, quote: watchlist.quotes[symbol.id], parent: host.hostWindow) }
        })); page = self
    }
    func didActivate() { windowVisibilityChanged(host?.hostWindow.isVisible == true) }
    func willDeactivate() { chart.dismiss(); watchlist.setVisible(false, owner: visibilityOwner) }
    func windowVisibilityChanged(_ visible: Bool) { watchlist.setVisible(visible, owner: visibilityOwner) }
    func windowWillConceal() { chart.dismiss() }
    func dismissPopovers() { chart.dismiss() }
    func hasEditingFocus(_ responder: NSResponder) -> Bool { responder is NSTextInputClient }
    var keepsWindowVisible: Bool { chart.containsPointer }
    /// ⌘F focuses the search field, ⌘R refreshes quotes (or re-runs a failed search while one is typed).
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool {
        guard modifiers == .command else { return false }
        switch key {
        case "f": chart.dismiss(); commands.requestFocusSearch(); return true
        case "r": commands.requestRefresh(); return true
        default: return false
        }
    }
    func dispose() { chart.dismiss(); watchlist.setVisible(false, owner: visibilityOwner); view.removeFromSuperview() }
}

@MainActor
final class NotesPage: TabPage {
    let kind = PageKind.notes, view: NSView, session: NotesSession
    private weak var host: PageHost?, findInputToRestore: NSTextField?
    private var findInputSelection: NSRange?
    var title: String { session.document.title }
    var noteID: UUID { session.document.id }

    init(host: PageHost, workspace: NotesWorkspace) {
        self.host = host
        let initial = workspace.list().max { $0.record.updated < $1.record.updated }.flatMap { host.noteIsOpenElsewhere($0.id) ? nil : $0 }
        let session = NotesSession(workspace: workspace, document: initial ?? workspace.create()); self.session = session; weak var page: NotesPage?
        view = pageHostingView(NotesView(session: session, workspace: workspace, open: { [weak host] doc in
            guard let host, let page, host.canManageTabs, host.isPresenting(page) else { return }; host.openNote(doc, from: page)
        }, export: { [weak host] in
            guard let host, let page, host.canManageTabs else { return }; page.session.export(in: host.hostWindow)
        })); page = self
    }
    func didActivate() {
        guard let host, host.canManageTabs, host.isPresenting(self), host.hostWindow.attachedSheet == nil else { return }
        if session.showingList { session.focusSearch?(); return }
        guard let scroll = session.document.editorView, let editor = scroll.documentView, editor.window === host.hostWindow, !editor.isHiddenOrHasHiddenAncestor else { return }
        if scroll.isFindBarVisible, let bar = scroll.findBarView, let field = findInputToRestore, field.isDescendant(of: bar),
           field.window === host.hostWindow, !field.isHiddenOrHasHiddenAncestor, host.hostWindow.makeFirstResponder(field) {
            if let sel = findInputSelection, let input = field.currentEditor() as? NSTextView {
                let len = (input.string as NSString).length, start = min(sel.location, len); input.setSelectedRange(NSRange(location: start, length: min(sel.length, len - start)))
            }
            return
        }
        host.hostWindow.makeFirstResponder(editor)
    }
    func show(_ document: NoteDocument) { session.select(document) }
    func reveal() { session.showingList = false; if let ed = session.document.editorView?.documentView { host?.hostWindow.makeFirstResponder(ed) } }
    func willDeactivate() { commitEditing() }
    func commitEditing() {
        findInputToRestore = nil; findInputSelection = nil
        if let scroll = session.document.editorView, scroll.isFindBarVisible, let bar = scroll.findBarView, let input = host?.hostWindow.firstResponder as? NSTextView, input.isFieldEditor {
            func findField(in v: NSView) -> NSTextField? { if let f = v as? NSTextField, f.currentEditor() === input { return f }; return v.subviews.lazy.compactMap(findField(in:)).first }
            findInputToRestore = findField(in: bar); if findInputToRestore != nil { findInputSelection = input.selectedRange() }
        }
        try? session.workspace.save(documentIDs: [noteID])
    }
    func windowWillConceal() { commitEditing(); if session.choosingNote { session.showingList = false } }
    func hasEditingFocus(_ responder: NSResponder) -> Bool { (responder as? NSTextView)?.isEditable == true }
    var keepsWindowVisible: Bool { session.exporting || session.choosingNote }
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool {
        switch (modifiers, key) {
        case ([.command, .option], "f"): session.showList(); return true
        case ([.command, .shift], "g"): session.findNext(backwards: true); return true
        case (.command, "n"): host?.openNote(session.workspace.create(), from: self); return true
        case (.command, "f"): session.find(); return true
        case (.command, "g"): session.findNext(backwards: false); return true
        case (.command, "s"): try? session.workspace.save(documentIDs: [noteID]); return true
        default: return false
        }
    }
    func dispose() { session.dispose(); view.removeFromSuperview() }
}

@MainActor
final class BrowserPage: TabPage {
    let kind = PageKind.browser, browser: BrowserView
    private weak var host: PageHost?
    var view: NSView { browser }
    var title: String { browser.pageTitle }
    var webProcessID: pid_t? { browser.webProcessID }
    init(host: PageHost, frame: NSRect) {
        self.host = host; browser = BrowserView(frame: frame); browser.onTitleChange = { [weak self] in guard let self else { return }; self.host?.pageTitleChanged(self) }
    }
    func didOpen() { browser.showStartPage(); browser.focusAddress() }
    func didActivate() { browser.focusContent() }
    func willDeactivate() { browser.pauseMedia() }
    func hasEditingFocus(_ responder: NSResponder) -> Bool { browser.hasEditingFocus }
    func handleKeyEquivalent(_ key: String?, modifiers: NSEvent.ModifierFlags, event: NSEvent) -> Bool {
        if modifiers == [.command, .shift], key == "+" || key == "=" { browser.zoomIn(); return true }
        guard modifiers == .command else { return false }
        if let sel = EditingShortcuts.selector(for: event) { return NSApp.sendAction(sel, to: nil, from: host?.hostWindow) }
        switch key {
        case "l": browser.focusAddress(); return true
        case "r": browser.reload(); return true
        case "d": browser.toggleBookmark(); return true
        case "=": browser.zoomIn(); return true
        case "-": browser.zoomOut(); return true
        case "0": browser.resetZoom(); return true
        default: return false
        }
    }
    var canGoBackWithin: Bool { browser.canGoBack }
    func goBackWithin() { browser.goBack() }
    var handlesForward: Bool { true }
    func goForwardWithin() { browser.goForward() }
    func dispose() { browser.dispose() }
}
