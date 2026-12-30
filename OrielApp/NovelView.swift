import OrielReaderUI
import OrielReading
import SwiftUI

struct NovelView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var session: NovelSession
    @ObservedObject var library: NovelLibrary
    var chooseFile: (ShelfBook?) -> Void
    @AppStorage("novel.simplified") private var simplified = false
    @AppStorage("novel.font.size") private var fontSize = 13
    @State private var query = ""
    @State private var removing: ShelfBook?
    @State private var dropTargeted = false
    /// Decorative spine colours (terracotta, slate, sage, sand, plum, teal): mid tones that read on both light and dark canvases.
    private static let tints: [Color] = [0xB57A6E, 0x7C8AA5, 0x7E9A84, 0xB59C6E, 0xA07A98, 0x6E9EA0].map {
        Color(red: Double(($0 >> 16) & 0xff) / 255, green: Double(($0 >> 8) & 0xff) / 255, blue: Double($0 & 0xff) / 255)
    }

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                if let label = session.busy {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(label).lineLimit(1); Button(L("取消"), action: session.cancel) }.padding(.horizontal, 3).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let target = removing {
                    VStack(spacing: 5) {
                        Text(L("移除《%@》？", target.title)).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 10)
                        HStack(spacing: 12) { Button(L("保留")) { removing = nil }; Button(L("移除")) { removing = nil; session.remove(target) }.foregroundStyle(OrielPalette.tint) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let pocket = g.size.height < 68
                    switch session.section {
                    case .shelf: if pocket { pocketShelf } else { shelfView(width: g.size.width) }
                    case .contents: if pocket { pocketNavigation(bookmarks: false) } else { contents }
                    case .bookmarks: if pocket { pocketNavigation(bookmarks: true) } else { bookmarks }
                    case .search: NovelLookupView(session: session, pocket: pocket)
                    case .reading: reading(size: g.size)
                    }
                    if let msg = session.notice {
                        HStack(spacing: 4) {
                            Text(msg).font(.caption).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                            if let title = session.retryTitle { Button(title) { session.retry(chooseFile: chooseFile) }.foregroundStyle(OrielPalette.tint) }
                            orielIconButton("xmark", L("关闭提示")) { session.notice = nil }
                        }.padding(.horizontal, 7).padding(.vertical, 5).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 7)).padding([.horizontal, .bottom], 4)
                    }
                }
            }.frame(width: g.size.width, height: g.size.height)
            .overlay(alignment: .bottom) {
                if session.markConfirmation && session.section == .reading {
                    Label(L("已加书签"), systemImage: "bookmark.fill").font(.caption).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule()).padding(.bottom, g.size.height > 90 ? 26 : 2).allowsHitTesting(false)
                }
            }
        }.font(.system(size: 12)).foregroundStyle(OrielPalette.text).tint(OrielPalette.tint).buttonStyle(.plain)
        .onAppear { session.start() }.onChange(of: session.section) { _, _ in query = "" }
        .onChange(of: library.books) { _, books in if let b = session.book, !books.contains(b) { session.showShelf() } }
    }

    private func header<A: View>(_ title: String, detail: String? = nil, back: Bool = false, @ViewBuilder accessory: () -> A) -> some View {
        HStack(spacing: back ? 2 : 5) {
            if back { orielIconButton("chevron.left", L("返回正文")) { session.section = .reading } }
            Text(title).font(.system(size: 12, weight: .semibold)); if let detail { Text(detail).font(.system(size: 9)).foregroundStyle(OrielPalette.mutedText) }
            Spacer(minLength: 0); accessory()
        }.padding(.leading, back ? 2 : 8).padding(.trailing, 2).frame(height: 26)
    }

    private func shelfView(width: CGFloat) -> some View {
        let filter = NovelQuery(query), tight = width < 160
        return VStack(spacing: 0) {
            header(L("书架"), detail: library.books.isEmpty ? nil : L10n.plural(library.books.count, "%@ 本")) { orielIconButton("square.and.arrow.down", L("导入 TXT 或 EPUB")) { chooseFile(nil) } }
            if library.books.isEmpty {
                ScrollView { orielEmptyBox("books.vertical", L("书架还是空的"), detail: L("把 TXT 或 EPUB 拖进来，或手动导入"), actionTitle: L("导入本地书")) { chooseFile(nil) } }
            } else {
                if library.books.count > 5 || !query.isEmpty { OrielSearchBar(placeholder: L("搜书名或作者"), text: $query).padding(.horizontal, 6).padding(.bottom, 4) }
                ScrollView {
                    LazyVStack(spacing: 1) {
                        let books = library.recent.filter { filter.matches($0.title + ($0.author ?? "")) }
                        ForEach(books) { bookRow($0, tight: tight) }
                        if books.isEmpty { orielEmptyBox("magnifyingglass", L("没有匹配的书"), actionTitle: L("清除搜索")) { query = "" } }
                    }.padding(.horizontal, 3).padding(.bottom, 4)
                }
            }
        }.dropDestination(for: URL.self) { urls, _ in guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }; session.openFiles(urls); return true } isTargeted: { dropTargeted = $0 }
            .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 8).strokeBorder(OrielPalette.tint, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).padding(4).allowsHitTesting(false) } }
    }

    private func bookRow(_ book: ShelfBook, tight: Bool) -> some View {
        let prog = library.place(for: book.id), detail = prog.updated == nil ? L10n.plural(book.chapterCount, "%@ 节") : L("读到 %@ / %@", "\(prog.chapter + 1)", "\(book.chapterCount)")
        let tint = Self.tints[book.id.utf8.reduce(0) { $0 + Int($1) } % Self.tints.count]
        return Button { session.open(book) } label: {
            HStack(spacing: 7) {
                Capsule().fill(tint).frame(width: 3, height: 17).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) { Text(book.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1); Text(detail).font(.system(size: 9.5)).lineLimit(1).foregroundStyle(OrielPalette.mutedText) }
                Spacer(minLength: 0); if !tight { Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(OrielPalette.mutedText.opacity(0.55)) }
            }.padding(.horizontal, 7).padding(.vertical, 5).modifier(RowHighlight())
        }.accessibilityLabel(book.title).accessibilityValue(detail).contextMenu { Button(L("从书架移除")) { removing = book } }
    }

    private var pocketShelf: some View {
        Menu { Button(L("导入 TXT 或 EPUB")) { chooseFile(nil) }; if !library.books.isEmpty { Section(L("书架")) { ForEach(library.recent) { b in Button(b.title) { session.open(b) } } } } } label: {
            Label(L("选书"), systemImage: "books.vertical").padding(3)
        }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("选书"))
    }

    @ViewBuilder private func reading(size: CGSize) -> some View {
        if let book = session.book, session.chapters.indices.contains(session.chapter) {
            let index = session.chapter, pocket = size.height < 68, compact = size.height < 90 || size.width < 155
            let page = NovelPageView(bookID: book.id, chapter: session.chapters[index], index: index, offset: session.offset,
                                     highlight: session.highlight, simplified: simplified, fontSize: min(CGFloat(fontSize), max(10, (size.height - 3) * 0.64)), accessibilityText: L("小说正文"),
                                     onPosition: { session.saveOffset($0, bookID: book.id, index: index) }, onTurn: { session.turn(to: index + $0) }, onPreviousChapterEnd: { session.jump(to: index - 1, offset: .max) })
            if !pocket {
                HStack(spacing: 1) {
                    orielIconButton("chevron.left", L("返回书架")) { session.showShelf() }; Spacer(minLength: 0)
                    if compact { orielIconButton("list.bullet", L("章节目录")) { session.section = .contents } }
                    readingMenu(book, index: index, pocket: false, compact: compact)
                }.padding(.horizontal, 3).frame(height: 25)
            }
            // Keep NovelPageView alive across compact/pocket layout switches.
            HStack(alignment: .top, spacing: 0) { page; if pocket { readingMenu(book, index: index, pocket: true, compact: true) } }
            if !pocket && !compact {
                HStack(spacing: 2) {
                    orielIconButton("chevron.left", L("上一章")) { session.turn(to: index - 1) }.disabled(index == 0); Spacer(minLength: 0)
                    Button { session.section = .contents } label: {
                        HStack(spacing: 5) { Image(systemName: "list.bullet").font(.system(size: 9, weight: .medium)); Text("\(index + 1) / \(book.chapterCount)").font(.system(size: 10, weight: .medium)).monospacedDigit() }
                            .foregroundStyle(OrielPalette.mutedText).padding(.horizontal, 9).frame(height: 20).background(Color(nsColor: OrielPalette.field), in: Capsule()).contentShape(Capsule())
                    }.accessibilityLabel(L("章节目录")).accessibilityValue("\(index + 1) / \(book.chapterCount)")
                    Spacer(minLength: 0); orielIconButton("chevron.right", L("下一章")) { session.turn(to: index + 1) }.disabled(index + 1 == book.chapterCount)
                }.padding(.horizontal, 4).frame(height: 24)
            }
        }
    }

    private func readingMenu(_ book: ShelfBook, index: Int, pocket: Bool, compact: Bool) -> some View {
        Menu {
            if pocket { Button(L("返回书架")) { session.showShelf() }; Button(L("章节目录")) { session.section = .contents } }
            if compact { Button(L("上一章")) { session.turn(to: index - 1) }.disabled(index == 0); Button(L("下一章")) { session.turn(to: index + 1) }.disabled(index + 1 == book.chapterCount) }
            Button(L("查找正文")) { session.section = .search }; Button(L("添加书签")) { session.markHere() }; Button(L("查看书签")) { session.section = .bookmarks }; Divider()
            Menu(L("字号")) { ForEach([13, 16, 19, 22], id: \.self) { v in Button { fontSize = v } label: { if v == fontSize { Label("\(v) pt", systemImage: "checkmark") } else { Text("\(v) pt") } } } }
            Toggle(L("简体阅读"), isOn: $simplified); Button(L("从书架移除")) { removing = book }
        } label: { Image(systemName: pocket ? "ellipsis" : "textformat.size").frame(width: pocket ? 16 : 23, height: 22) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("阅读设置")).help(L("阅读设置"))
    }

    private func pocketNavigation(bookmarks: Bool) -> some View {
        HStack(spacing: 2) {
            orielIconButton("chevron.left", L("返回正文")) { session.section = .reading }
            Menu(bookmarks ? L("书签") : L("目录")) {
                if bookmarks, let book = session.book {
                    Button(L("添加当前位置")) { session.markHere() }
                    ForEach(library.places.marks(for: book.id)) { m in Button(String(m.excerpt.prefix(24))) { session.jump(to: m.chapter, offset: m.offset) } }
                } else if session.chapters.count <= 24 {
                    ForEach(session.chapters.indices, id: \.self) { i in Button(session.chapters[i].title) { session.turn(to: i) } }
                } else {
                    ForEach(Array(stride(from: 0, to: session.chapters.count, by: 20)), id: \.self) { start in
                        Menu("\(start + 1)–\(min(start + 20, session.chapters.count))") { ForEach(start..<min(start + 20, session.chapters.count), id: \.self) { i in Button(session.chapters[i].title) { session.turn(to: i) } } }
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    private var bookmarks: some View {
        VStack(spacing: 0) {
            header(L("书签"), back: true) { orielIconButton("bookmark.badge.plus", L("收藏当前位置")) { session.markHere() } }
            if let book = session.book {
                let marks = library.places.marks(for: book.id)
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if marks.isEmpty { orielEmptyBox("bookmark", L("还没有书签"), actionTitle: L("添加当前位置")) { session.markHere() } }
                        ForEach(marks) { m in
                            HStack(spacing: 2) {
                                Button { session.jump(to: m.chapter, offset: m.offset) } label: {
                                    NovelExcerpt(chapterTitle: session.chapters.indices.contains(m.chapter) ? session.chapters[m.chapter].title : nil, excerpt: m.excerpt)
                                        .padding(.leading, 8).padding(.vertical, 5).contentShape(Rectangle())
                                }
                                orielIconButton("minus.circle", L("移除书签")) { library.removeMark(book: book, mark: m) }.opacity(0.75).padding(.trailing, 5)
                            }.modifier(RowHighlight())
                        }
                    }.padding(.horizontal, 3).padding(.bottom, 4)
                }
            }
        }
    }

    private var contents: some View {
        let filter = NovelQuery(query)
        return VStack(spacing: 0) {
            header(L("目录"), back: true) { EmptyView() }
            if session.chapters.count > 8 { OrielSearchBar(placeholder: L("查找章节"), text: $query).padding(.horizontal, 6).padding(.bottom, 4) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let indices = session.chapters.indices.filter { filter.matches(session.chapters[$0].title) }
                        ForEach(indices, id: \.self) { i in
                            Button { session.turn(to: i) } label: {
                                HStack(spacing: 5) {
                                    if i == session.chapter { Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(OrielPalette.tint) }
                                    Text(session.chapters[i].title).font(.system(size: 11.5, weight: i == session.chapter ? .medium : .regular)).lineLimit(2)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 5).modifier(RowHighlight())
                            }.id(i)
                        }
                        if indices.isEmpty { orielEmptyBox("magnifyingglass", L("没有匹配的章节"), actionTitle: L("清除搜索")) { query = "" } }
                    }.padding(.horizontal, 3).padding(.bottom, 4)
                }.onAppear { proxy.scrollTo(session.chapter, anchor: .center) }
            }
        }
    }
}

private struct NovelExcerpt: View {
    let chapterTitle: String?, excerpt: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let chapterTitle { Text(chapterTitle).font(.system(size: 9.5)).foregroundStyle(OrielPalette.mutedText).lineLimit(1) }
            Text(excerpt).font(.system(size: 11.5)).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NovelLookupView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject var session: NovelSession
    let pocket: Bool
    @State private var query = ""
    @State private var matches = NovelMatches.empty
    @State private var searching = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                orielIconButton("chevron.left", L("返回正文")) { session.section = .reading }
                OrielSearchBar(placeholder: L("查找正文"), text: $query, autofocus: true, showsClear: !pocket || query.isEmpty, trailing: {
                    if pocket && !query.isEmpty {
                        Menu {
                            if matches.hits.isEmpty { Text(searching ? L("正在查找…") : L("没有匹配")) }
                            ForEach(matches.hits) { hit in Button(hit.excerpt) { session.jump(to: hit.chapter, offset: hit.offset, length: hit.length) } }
                        } label: { Image(systemName: "list.bullet").font(.system(size: 10)) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("搜索结果"))
                    }
                })
            }.padding(.leading, 2).padding(.trailing, 6).padding(.vertical, 3)
            if !pocket {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(matches.hits) { hit in
                            Button { session.jump(to: hit.chapter, offset: hit.offset, length: hit.length) } label: {
                                NovelExcerpt(chapterTitle: session.chapters.indices.contains(hit.chapter) ? session.chapters[hit.chapter].title : nil, excerpt: hit.excerpt)
                                    .padding(.horizontal, 8).padding(.vertical, 5).modifier(RowHighlight())
                            }
                        }
                        if matches.hasMore { Text(L("前 80 处 · 可继续输入")).font(.system(size: 9.5)).foregroundStyle(OrielPalette.mutedText).padding(.horizontal, 9).padding(.vertical, 5) }
                        if !query.isEmpty && matches.hits.isEmpty { Text(searching ? L("正在查找…") : L("没有找到匹配的文字")).font(.system(size: 11)).foregroundStyle(OrielPalette.mutedText).padding(9) }
                    }.padding(.horizontal, 3).padding(.bottom, 4)
                }
            }
        }
        .onExitCommand { session.section = .reading }
        .task(id: query) {
            searching = !query.isEmpty; matches = .empty; guard !query.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(160)); let found = try await NovelSearch.find(query, in: session.chapters); try Task.checkCancellation(); matches = found; searching = false } catch {}
        }
    }
}
