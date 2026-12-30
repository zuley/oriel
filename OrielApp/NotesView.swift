import AppKit
import SwiftUI

enum NotesSidebar {
    static func width(for windowWidth: CGFloat) -> CGFloat { min(max(windowWidth * 0.3, 96), min(240, windowWidth * 0.5)) }
}

struct NotesView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var session: NotesSession
    @ObservedObject var workspace: NotesWorkspace
    var open: (NoteDocument) -> Void, export: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            Group {
                if g.size.height < 68 { pocket }
                else if g.size.width < 170 { VStack(spacing: 0) { toolbar(width: g.size.width); if session.showingList { listContent(compact: false) } else { bodyContent } } }
                else { drawerLayout(width: g.size.width) }
            }.frame(width: g.size.width, height: g.size.height)
        }.font(.system(size: 11)).foregroundStyle(OrielPalette.text).tint(OrielPalette.tint).buttonStyle(.plain)
    }

    private func drawerLayout(width: CGFloat) -> some View {
        let panel = NotesSidebar.width(for: width)
        return HStack(spacing: 0) {
            if session.showingList {
                listContent(header: true, showCount: true, compact: panel < 150)
                    .frame(maxHeight: .infinity, alignment: .top).frame(width: panel)
                    .background(Color(nsColor: OrielPalette.sidebar)).shadow(color: .black.opacity(0.05), radius: 4, x: 1, y: 0).transition(.move(edge: .leading))
            }
            VStack(spacing: 0) { GeometryReader { toolbar(width: $0.size.width) }.frame(height: 26); bodyContent }
        }.clipped().animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: session.showingList)
    }

    @ViewBuilder private var bodyContent: some View {
        if session.document.record.deleted != nil {
            orielEmptyBox("trash", L("已移到回收站"), detail: L("恢复后可以继续编辑"), actionTitle: L("恢复便签")) { restore(session.document) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { NotesEditor(document: session.document).id(session.document.id) }
    }

    private func toolbar(width: CGFloat) -> some View {
        HStack(spacing: 2) {
            if width < 170 {
                Menu { menuItems; Divider(); noteChoices } label: {
                    Label(session.showingList ? (session.showingTrash ? L("回收站") : L("便签")) : session.document.title, systemImage: "note.text")
                        .font(.system(size: 11, weight: .medium)).lineLimit(1).padding(.horizontal, 7).frame(height: 22)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 6)).accessibilityLabel(L("便签菜单"))
                Spacer(minLength: 0)
            } else {
                orielIconButton(session.showingList ? "sidebar.left" : "list.bullet", session.showingList ? L("关闭便签列表") : L("便签列表")) {
                    if session.showingList { session.showingList = false } else { session.showList() }
                }
                Text(session.document.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                orielIconButton("plus", L("新建便签")) { open(workspace.create()) }
                Menu { menuItems } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(OrielPalette.text).foregroundStyle(OrielPalette.text).accessibilityLabel(L("便签操作")).help(L("便签操作"))
            }
            if workspace.loadError != nil { orielIconButton("exclamationmark.circle", L("便签恢复提示"), action: showRecovery).foregroundStyle(Color(nsColor: OrielPalette.amber)) }
            NoteStatus(document: session.document, workspace: workspace).frame(minWidth: 18)
        }.frame(height: 26).padding(.horizontal, 4)
    }

    private var pocket: some View {
        HStack(spacing: 0) {
            Menu { menuItems; Divider(); noteChoices } label: {
                Image(systemName: session.document.errorMessage == nil ? "note.text" : "exclamationmark.circle").frame(width: 20, height: 22)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("便签菜单"))
                .popover(isPresented: $session.showingList, arrowEdge: .bottom) {
                    listContent(header: true, showCount: false, compact: false).frame(width: 240, height: 240)
                        .font(.system(size: 11)).buttonStyle(.plain).tint(OrielPalette.tint)
                        .onAppear { session.choosingNote = true }.onDisappear { session.choosingNote = false }
                }
            if session.document.record.deleted != nil { Button(L("恢复")) { restore(session.document) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { NotesEditor(document: session.document, compact: true).id(session.document.id) }
        }
    }

    private func listContent(header: Bool = false, showCount: Bool = false, compact: Bool) -> some View {
        let docs = workspace.list(query: session.query, trash: session.showingTrash)
        return VStack(spacing: 0) {
            if header {
                HStack(spacing: 5) {
                    Text(session.showingTrash ? L("回收站") : L("便签")).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0); orielIconButton("xmark", L("关闭便签列表")) { session.showingList = false }
                }.padding(.leading, 8).padding(.trailing, showCount ? 2 : 4).frame(height: 26)
                if showCount {
                    Text(L10n.plural(docs.count, "%@ 张")).font(.system(size: 9)).foregroundStyle(OrielPalette.mutedText).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 4)
                }
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .medium)).foregroundStyle(OrielPalette.mutedText)
                NotesSearch(session: session) {
                    if let first = workspace.list(query: session.query, trash: session.showingTrash).first {
                        if session.showingTrash { restore(first) } else { open(first) }
                    }
                }.frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18)
                if !session.query.isEmpty {
                    Button { session.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .accessibilityLabel(L("清除搜索"))
                }
            }.padding(.horizontal, 7).frame(height: 23).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 5)
            ScrollView {
                LazyVStack(spacing: 1) {
                    if workspace.loadError != nil {
                        Button(action: showRecovery) {
                            HStack(spacing: 5) { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10)); Text(L("有恢复提示 · 查看")).font(.system(size: 10)); Spacer(minLength: 0) }
                                .foregroundStyle(Color(nsColor: OrielPalette.amber)).padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Color(nsColor: OrielPalette.amber).opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        }.padding(.horizontal, 3).padding(.bottom, 3)
                    }
                    ForEach(docs) { noteRow($0, compact: compact) }
                    if docs.isEmpty {
                        orielEmptyBox(session.showingTrash ? "trash" : (session.query.isEmpty ? "note.text" : "magnifyingglass"),
                                      session.query.isEmpty ? (session.showingTrash ? L("回收站为空") : L("还没有便签")) : L("没有匹配的便签"),
                                      detail: session.query.isEmpty && !session.showingTrash ? L("第一行会作为标题，随手记下就好") : nil,
                                      actionTitle: session.query.isEmpty ? (session.showingTrash ? nil : L("新建便签")) : L("清除搜索")) {
                            if session.query.isEmpty { open(workspace.create()) } else { session.query = "" }
                        }
                    }
                }.padding(.horizontal, 3).padding(.bottom, 4)
            }
        }
    }

    /// The note open in the editor, marked in the list so the drawer shows where you are.
    private func isCurrent(_ doc: NoteDocument) -> Bool { !session.showingTrash && doc.id == session.document.id }

    private func noteRow(_ doc: NoteDocument, compact: Bool) -> some View {
        Button { if session.showingTrash { restore(doc) } else { open(doc) } } label: {
            HStack(spacing: compact ? 5 : 7) {
                if doc.record.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(OrielPalette.tint) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if !compact {
                        let preview = doc.text.split(whereSeparator: \.isNewline).dropFirst().first.map(String.init) ?? (doc.text.isEmpty ? L("空白便签") : "")
                        Text(preview).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let err = doc.errorMessage { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10)).foregroundStyle(Color(nsColor: OrielPalette.amber)).help(err) }
                if !compact { Image(systemName: session.showingTrash ? "arrow.uturn.backward" : "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(OrielPalette.mutedText.opacity(0.6)) }
            }.padding(.horizontal, compact ? 6 : 8).padding(.vertical, 6).modifier(RowHighlight())
                .background(isCurrent(doc) ? Color(nsColor: OrielPalette.pressed).opacity(0.8) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .accessibilityAddTraits(isCurrent(doc) ? .isSelected : [])
        .accessibilityLabel(session.showingTrash ? L("恢复：") + doc.title : doc.title)
        .contextMenu {
            if session.showingTrash { Button(L("恢复")) { restore(doc) } }
            else {
                Button(doc.record.pinned ? L("取消置顶") : L("置顶")) { try? workspace.setPinned(!doc.record.pinned, for: doc) }
                Button(L("移到回收站")) { try? workspace.trash(doc) }
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        if let err = session.document.errorMessage {
            if session.document.isDirty { Button(L("重试保存")) { try? workspace.save(documentIDs: [session.document.id]) } }
            Button(L("查看错误")) { NSAlert.make(session.document.isDirty ? L("未保存") : L("操作未完成"), err, level: .statusBar).runModal() }
            Divider()
        }
        Button(L("新建便签")) { open(workspace.create()) }
        Button(session.showingList ? L("关闭列表") : L("列表与搜索")) { if session.showingList { session.showingList = false } else { session.showList() } }
        Divider()
        if session.document.record.deleted == nil {
            Button(session.document.record.pinned ? L("取消置顶") : L("置顶")) { try? workspace.setPinned(!session.document.record.pinned, for: session.document) }
                .disabled(!session.document.isPersisted && !session.document.isDirty)
            Button(L("导出 TXT"), action: export); Button(L("复制全文")) { copy() }
            Button(L("移到回收站")) { if (try? workspace.trash(session.document)) != nil { session.showingList = true; session.showingTrash = false } }
                .disabled(!session.document.isPersisted && !session.document.isDirty)
        } else { Button(L("恢复便签")) { restore(session.document) }; Button(L("复制全文")) { copy() } }
        Divider()
        Button(session.showingTrash ? L("全部便签") : L("回收站")) { session.showingList = true; session.showingTrash.toggle(); session.query = "" }
        if workspace.loadError != nil { Button(L("查看恢复提示")) { showRecovery() } }
    }

    private var noteChoices: some View {
        Menu(L("切换便签")) {
            ForEach(workspace.list()) { d in Button { open(d) } label: { if d.record.pinned { Label(d.title, systemImage: "pin") } else { Text(d.title) } } }
            if workspace.list().isEmpty { Text(L("暂无便签")) }
        }
    }

    private func restore(_ d: NoteDocument) { if (try? workspace.restore(d)) != nil { open(d) } }
    private func copy() { session.document.commitEditing?(); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.document.text, forType: .string) }
    private func showRecovery() {
        if NSAlert.make(L("便签恢复提示"), workspace.loadError ?? "", buttons: [L("知道了"), L("打开存储目录")], level: .statusBar).runModal() == .alertSecondButtonReturn { workspace.revealStorage() }
        workspace.acknowledgeRecovery()
    }
}

private struct NoteStatus: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var document: NoteDocument
    let workspace: NotesWorkspace
    @State private var details = false
    var body: some View {
        ZStack {
            if let err = document.errorMessage {
                let title = document.isDirty ? L("未保存") : L("操作未完成")
                Button { details = true } label: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color(nsColor: OrielPalette.amber)).frame(width: 18, height: 22) }
                    .accessibilityLabel(title).help(err)
                    .popover(isPresented: $details) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(title).fontWeight(.medium); Text(err).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                            if document.isDirty { Button(L("重试保存")) { do { try workspace.save(documentIDs: [document.id]); details = false } catch {} } }
                            else { Button(L("知道了")) { document.errorMessage = nil; details = false } }
                        }.padding(10).frame(width: 210)
                    }
            } else if document.isDirty { Circle().fill(.secondary).frame(width: 4, height: 4).padding(.horizontal, 5).help(L("尚未保存")) }
        }
    }
}

struct NotesEditor: NSViewRepresentable {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var document: NoteDocument
    var compact = false

    /// Restores the saved scroll offset once SwiftUI has given the scroll view its real size. Restoring while the clip view
    /// is still zero-height let the offset exceed the document, hiding the first lines under the header with blank space below.
    @MainActor static func restoreScroll(_ scroll: NSScrollView, editor: NSTextView, offset: CGFloat, attempt: Int = 0) {
        DispatchQueue.main.async { [weak scroll, weak editor] in
            guard let scroll, let editor else { return }
            if scroll.contentSize.height < 1, attempt < 8 { restoreScroll(scroll, editor: editor, offset: offset, attempt: attempt + 1); return }
            if let lm = editor.layoutManager, let tc = editor.textContainer { lm.ensureLayout(for: tc) }
            let limit = max(0, editor.frame.height - scroll.contentSize.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), limit)))
            scroll.reflectScrolledClipView(scroll.contentView); (scroll as? NotesScrollView)?.clampToDocument()
        }
    }
    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.syncedText = document.text
        let scroll: NSScrollView, editor: NotesTextView
        if let cached = document.editorView, let existing = cached.documentView as? NotesTextView { scroll = cached; editor = existing }
        else {
            scroll = NotesScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder
            editor = NotesTextView(frame: scroll.bounds); editor.note = document
            editor.isRichText = false; editor.importsGraphics = false; editor.usesFindBar = true; editor.isIncrementalSearchingEnabled = true
            editor.allowsUndo = true; editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false
            editor.drawsBackground = false; editor.font = .systemFont(ofSize: 13); editor.applyAppearance()
            editor.textContainerInset = NSSize(width: compact ? 3 : 6, height: compact ? 2 : 6)
            editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false; editor.autoresizingMask = [.width]
            editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
            editor.textContainer?.widthTracksTextView = true; editor.string = document.text; editor.setAccessibilityLabel(L("便签正文"))
            let len = (document.text as NSString).length, start = min(document.selection.location, len)
            editor.setSelectedRange(NSRange(location: start, length: min(document.selection.length, len - start)))
            scroll.documentView = editor; document.editorView = scroll
            Self.restoreScroll(scroll, editor: editor, offset: document.scrollY)
        }
        editor.compact = compact; editor.delegate = context.coordinator; context.coordinator.editor = editor
        document.commitEditing = { [weak editor] in editor?.commit() }; return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NotesTextView else { return }
        editor.setAccessibilityLabel(L("便签正文")); editor.compact = compact
        editor.textContainerInset = NSSize(width: compact ? 3 : 6, height: compact ? 2 : 6)
        guard !editor.hasMarkedText(), !NoteDocument.sameText(document.text, context.coordinator.syncedText) else { return }
        context.coordinator.syncedText = document.text
        if !NoteDocument.sameText(editor.string, document.text) { editor.string = document.text }
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let editor = coordinator.editor, editor.delegate === coordinator else { return }
        editor.commit(); editor.note?.commitEditing = nil; editor.delegate = nil
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var editor: NotesTextView?; var syncedText = ""
        func textDidChange(_ n: Notification) { if let editor, !editor.hasMarkedText(), let note = editor.note, note.edit(editor.string) { syncedText = note.text } }
        func textViewDidChangeSelection(_ n: Notification) { if let editor { editor.note?.selection = editor.selectedRange() } }
        func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let rep = replacementString, let note = editor?.note else { return true }
            let t = tv.string as NSString
            guard range.location <= t.length, range.length <= t.length - range.location else { return false }
            guard t.replacingCharacters(in: range, with: rep).utf8.count > NoteRecord.textLimit else { return true }
            note.errorMessage = NotesError.tooLarge.localizedDescription; NSSound.beep(); return false
        }
    }
}

/// Keeps the clip view inside the document whenever the scroll view is re-tiled. The editor is created before SwiftUI
/// sizes it, so an offset taken while the view was tiny (restored position or caret auto-scroll) used to survive the
/// resize and hide the first lines under the header with blank space below.
final class NotesScrollView: NSScrollView {
    override func tile() { super.tile(); clampToDocument() }
    func clampToDocument() {
        guard let doc = documentView else { return }
        if doc.frame.origin != .zero { doc.setFrameOrigin(.zero) }
        let maxY = max(0, doc.frame.height - contentView.bounds.height), y = contentView.bounds.minY
        guard y > maxY + 0.5 || y < 0 else { return }
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: min(max(0, y), maxY))); reflectScrolledClipView(contentView)
    }
}

final class NotesTextView: NSTextView {
    weak var note: NoteDocument?; var compact = false
    override var undoManager: UndoManager? { note?.undo }
    func applyAppearance() { textColor = OrielPalette.ink; insertionPointColor = OrielPalette.accent; selectedTextAttributes = [.backgroundColor: OrielPalette.textSelection, .foregroundColor: OrielPalette.ink] }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect); guard string.isEmpty else { return }
        let p = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        (L("开始记录…") as NSString).draw(at: p, withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: OrielPalette.secondary])
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mod = event.modifierFlags.intersection([.command, .shift, .option, .control]), key = event.charactersIgnoringModifiers?.lowercased()
        switch (mod, key) {
        case (.command, "z"), ([.command, .shift], "z"):
            if hasMarkedText() { unmarkText() }; breakUndoCoalescing()
            if mod.contains(.shift) { if undoManager?.canRedo == true { undoManager?.redo() } } else if undoManager?.canUndo == true { undoManager?.undo() }
            return true
        case (.command, "a"): selectAll(nil); return true
        case (.command, "c"): copy(nil); return true
        case (.command, "x"): cut(nil); return true
        case (.command, "v"): pasteAsPlainText(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyAppearance(); needsDisplay = true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, !window.ignoresMouseEvents, !isHiddenOrHasHiddenAncestor else { return }
            if let bar = enclosingScrollView?.findBarView, let r = window.firstResponder as? NSView, r.isDescendant(of: bar) { return }
            window.makeFirstResponder(self)
        }
    }
    func commit() { if hasMarkedText() { unmarkText() }; _ = note?.edit(string); note?.selection = selectedRange(); note?.scrollY = enclosingScrollView?.contentView.bounds.minY ?? 0 }
    override func resignFirstResponder() -> Bool { commit(); return super.resignFirstResponder() }
}

private struct NotesSearch: NSViewRepresentable {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var session: NotesSession
    var submit: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(session: session, submit: submit) }
    func makeNSView(context: Context) -> NSTextField {
        let f = SearchField(); f.isBezeled = false; f.drawsBackground = false; f.focusRingType = .none; f.font = .systemFont(ofSize: 11)
        f.placeholderString = L("搜索便签"); f.setAccessibilityLabel(L("搜索便签")); f.delegate = context.coordinator
        session.focusSearch = { [weak f] in f?.window?.makeFirstResponder(f) }; return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.submit = submit; if f.stringValue != session.query { f.stringValue = session.query }
        let ph = L("搜索便签"); if f.placeholderString != ph { f.placeholderString = ph; f.setAccessibilityLabel(ph) }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let session: NotesSession; var submit: () -> Void
        init(session: NotesSession, submit: @escaping () -> Void) { self.session = session; self.submit = submit }
        func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { session.query = f.stringValue } }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.insertNewline(_:)) { submit(); return true }
            if sel == #selector(NSResponder.cancelOperation(_:)) { if session.query.isEmpty { session.showingList = false } else { session.query = "" }; return true }
            return false
        }
    }
    private final class SearchField: NSTextField {
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); textColor = OrielPalette.ink; needsDisplay = true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); guard window != nil else { return }; DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) } }
    }
}
