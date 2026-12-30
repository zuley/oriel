import SwiftUI

/// Page → view requests (⌘F / ⌘R). One per `StocksPage`, so a shortcut in one window never focuses another window's field.
@MainActor
final class StocksCommands: ObservableObject {
    @Published private(set) var focusSearch = 0
    @Published private(set) var refresh = 0
    func requestFocusSearch() { focusSearch += 1 }
    func requestRefresh() { refresh += 1 }
}

struct StocksView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var list: StockWatchlist
    @ObservedObject var commands: StocksCommands
    private let search: @Sendable (String) async throws -> [StockSymbol]
    var onStockHover: (StockSymbol, Bool) -> Void = { _, _ in }
    @State private var compactSymbolID: String?
    @State private var query = ""
    @State private var matches: [StockSymbol] = []
    @State private var searchState = SearchState.idle
    @State private var searchAttempt = 0
    @State private var editing = false
    @State private var sort: Column?
    @State private var ascending = false
    @State private var removedUndo: (symbol: StockSymbol, index: Int)?
    @State private var undoTask: Task<Void, Never>?
    private struct SearchRequest: Equatable { let term: String; let attempt: Int }
    private enum SearchState { case idle, searching, empty, failed }
    private enum Column: String, CaseIterable {
        case price = "最新价", change = "涨跌额", percent = "涨跌幅"
        func number(_ q: StockQuote?) -> Double? { q.flatMap { Double(self == .price ? $0.price : (self == .change ? $0.change : $0.percent)) } }
    }
    init(list: StockWatchlist, commands: StocksCommands, search: @escaping @Sendable (String) async throws -> [StockSymbol] = TencentMarket.search,
         onStockHover: @escaping (StockSymbol, Bool) -> Void = { _, _ in }) {
        self.list = list; self.commands = commands; self.search = search; self.onStockHover = onStockHover
    }
    private var up: Color { preferences.stockColorScheme.up }
    private var down: Color { preferences.stockColorScheme.down }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sorted: [StockSymbol] {
        guard let sort else { return list.symbols }
        return list.symbols.sorted { guard let l = sort.number(list.quotes[$0.id]) else { return false }; guard let r = sort.number(list.quotes[$1.id]) else { return true }; return ascending ? l < r : l > r }
    }
    /// The refresh control spins for whichever request it would trigger.
    private var busy: Bool { term.isEmpty ? list.loading : searchState == .searching }

    var body: some View {
        GeometryReader { a in
            if a.size.height < 120 || a.size.width < 210 {
                compactQuote.onChange(of: commands.refresh) { if !list.loading { list.refresh() } }
            } else {
                fullList.onChange(of: commands.refresh) { refreshOrRetry() }
            }
        }
        .foregroundStyle(OrielPalette.text).tint(OrielPalette.tint).onDisappear { undoTask?.cancel(); undoTask = nil }
    }

    private var compactQuote: some View {
        let symbols = list.symbols.isEmpty ? [StockSymbol.index] : list.symbols
        let symbol = symbols.first { $0.id == compactSymbolID } ?? symbols[0], quote = list.quotes[symbol.id], change = Double(quote?.percent ?? "") ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            Menu(symbol.name) { ForEach(symbols) { item in Button(item.name) { compactSymbolID = item.id } } }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true).font(.system(size: 10, weight: .medium))
            HStack(spacing: 4) { Text(quote?.price ?? "—"); Text(quote.map { signed($0.percent) + "%" } ?? "—").foregroundStyle(change > 0 ? up : change < 0 ? down : .primary) }
                .font(.system(size: 10)).monospacedDigit()
                .accessibilityElement(children: .ignore).accessibilityLabel(spokenQuote(symbol.id == StockSymbol.index.id ? L(symbol.name) : symbol.name, quote))
        }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var fullList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                OrielSearchBar(placeholder: L("代码 / 名称 / 拼音"), text: $query, label: L("搜索股票"), focusRequest: commands.focusSearch, onSubmit: addFirstMatch)
                let label = busy ? L("更新中…") : (term.isEmpty ? L("刷新行情") : L("重新搜索"))
                Button { refreshOrRetry() } label: {
                    Group {
                        if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium)) }
                    }.foregroundStyle(OrielPalette.mutedText).frame(width: 23, height: 23)
                }.buttonStyle(OrielIconButtonStyle(size: 23)).allowsHitTesting(!busy).help(label).accessibilityLabel(label)
            }.padding(.horizontal, 6).padding(.vertical, 4)
            if term.isEmpty {
                GeometryReader { area in
                    ScrollView(area.size.height < 120 ? [.horizontal, .vertical] : .horizontal, showsIndicators: false) {
                        VStack(spacing: 0) {
                            headerRow
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    let rows = editing ? list.symbols : sorted
                                    if list.status == .loadFailed && !editing && !rows.isEmpty {
                                        orielEmptyBox("wifi.exclamationmark", L("行情加载失败"), detail: L("请检查网络连接后重试。"), actionTitle: L("重试")) { list.refresh() }
                                            .disabled(list.loading)
                                    } else {
                                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, symbol in
                                            quoteRow(symbol, rowIndex: idx, rowCount: rows.count)
                                                .background { if !editing { StockRowHoverArea { onStockHover(symbol, $0) }.onDisappear { onStockHover(symbol, false) } } }
                                        }
                                    }
                                    if rows.isEmpty { Text(L("搜索股票以加入自选")).foregroundStyle(OrielPalette.mutedText).padding(.vertical) }
                                }
                            }
                            footer
                            quoteRow(.index, index: true).help(list.quotes[StockSymbol.index.id]?.asOf ?? L("上证指数"))
                                .background(Color(nsColor: OrielPalette.field).opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 4).padding(.bottom, 3)
                        }.frame(width: max(area.size.width, 246), height: max(area.size.height, 120))
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { symbol in
                            searchRow(symbol, added: list.symbols.contains { $0.id == symbol.id })
                                .background(StockRowHoverArea { onStockHover(symbol, $0) }).onDisappear { onStockHover(symbol, false) }
                        }
                        if matches.isEmpty {
                            switch searchState {
                            case .failed:
                                orielNotice(L("搜索失败"), icon: "wifi.exclamationmark", actionTitle: L("重试")) { searchAttempt += 1 }.padding(.horizontal, 6).padding(.top, 6)
                            case .searching: Text(L("正在搜索…")).foregroundStyle(OrielPalette.mutedText).padding(.top, 10)
                            case .empty: Text(L("没有匹配的股票")).foregroundStyle(OrielPalette.mutedText).padding(.top, 10)
                            case .idle: EmptyView()
                            }
                        }
                    }
                }
            }
            if let undo = removedUndo {
                HStack(spacing: 6) {
                    Text(L("已移除 %@", undo.symbol.name)).font(.system(size: 11)).lineLimit(1).foregroundStyle(OrielPalette.text); Spacer(minLength: 0)
                    Button(L("撤销")) { clearUndo(); list.insert(undo.symbol, at: undo.index) }.font(.system(size: 11, weight: .semibold)).foregroundStyle(OrielPalette.tint)
                }.padding(.horizontal, 9).frame(height: 26).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 6).padding(.bottom, 4)
            }
        }
        .font(.system(size: 12)).buttonStyle(.plain)
        .task(id: SearchRequest(term: term, attempt: searchAttempt)) {
            let input = term; matches = []; guard !input.isEmpty else { searchState = .idle; return }; searchState = .searching
            do {
                try await Task.sleep(for: .milliseconds(250)); let res = try await search(input); try Task.checkCancellation()
                matches = res; searchState = .empty
            } catch { if !Task.isCancelled { searchState = .failed } }
        }
    }

    /// Source line plus quote freshness. Failures turn amber with a retry; success shows the last update time (delay note on hover).
    private var footer: some View {
        HStack(spacing: 4) {
            Text(L("腾讯财经")).fontWeight(.medium)
            Spacer(minLength: 4)
            switch list.status {
            case .refreshFailed, .loadFailed:
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8.5)).accessibilityHidden(true)
                    Text(list.statusText).minimumScaleFactor(0.8)
                    if list.status == .refreshFailed {
                        if list.loading { ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 14, height: 14) }
                        else { Button(L("重试")) { list.refresh() }.fontWeight(.semibold).foregroundStyle(OrielPalette.tint) }
                    }
                }.foregroundStyle(OrielPalette.warning).help(list.updatedText ?? list.statusText).layoutPriority(1)
            case .idle:
                Text(list.loading ? L("更新中…") : "")
            case .delayed:
                Text(list.updatedText ?? "").help(L("行情可能延时"))
            case .partial:
                Text(list.statusText).help(list.updatedText ?? list.statusText)
            }
        }.font(.system(size: 9.5)).foregroundStyle(OrielPalette.mutedText).lineLimit(1).padding(.horizontal, 7).frame(height: 20)
    }

    private var headerRow: some View {
        HStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(editing ? L("管理自选股") : L("我的自选")).lineLimit(1)
                if !editing {
                    Button { editing = true } label: { Image(systemName: "pencil").font(.system(size: 9.5, weight: .medium)).foregroundStyle(OrielPalette.mutedText).frame(width: 18, height: 18) }
                        .buttonStyle(OrielIconButtonStyle(size: 18)).help(L("管理自选股")).accessibilityLabel(L("编辑"))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if editing {
                Button { editing = false } label: { Text(L("完成")).fontWeight(.medium).foregroundStyle(OrielPalette.tint).padding(.horizontal, 6).frame(height: 20) }
                    .buttonStyle(OrielIconButtonStyle(size: 20))
            } else {
                ForEach(Column.allCases, id: \.self) { col in
                    Button { if sort == col { sort = ascending ? nil : col; ascending.toggle() } else { sort = col; ascending = false } } label: {
                        HStack(spacing: 2) { Text(L(col.rawValue)); Image(systemName: sort == col ? (ascending ? "chevron.up" : "chevron.down") : "arrow.up.arrow.down").font(.system(size: 8)) }
                    }.foregroundStyle(sort == col ? OrielPalette.text : OrielPalette.mutedText).frame(width: col == .percent ? 58 : 52, alignment: .trailing)
                        .help(sort == col ? (ascending ? L("升序 · 点击恢复默认") : L("降序 · 点击切换升序")) : L("点击排序"))
                        .accessibilityLabel(L(col.rawValue)).accessibilityValue(sort == col ? (ascending ? L("升序") : L("降序")) : L("未排序"))
                        .accessibilityAddTraits(sort == col ? .isSelected : [])
                }
            }
        }.font(.system(size: 10)).padding(.horizontal, 7).frame(height: 26)
    }

    @ViewBuilder
    private func searchRow(_ symbol: StockSymbol, added: Bool) -> some View {
        let row = HStack(spacing: 5) {
            badge(symbol); Text(symbol.name).foregroundStyle(OrielPalette.text).lineLimit(1); Text(symbol.code).foregroundStyle(OrielPalette.mutedText).font(.caption2); Spacer()
            if added {
                Text(L("已添加")).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText)
                Button { removeSymbol(symbol) } label: { Image(systemName: "minus.circle").foregroundStyle(OrielPalette.mutedText).frame(width: 22, height: 22) }
                    .buttonStyle(OrielIconButtonStyle()).accessibilityLabel(L("移除 %@", symbol.name)).help(L("移除"))
            } else { Image(systemName: "plus.circle").foregroundStyle(OrielPalette.tint) }
        }.padding(.horizontal, 7).frame(height: 28)
        if added { row } else { Button { add(symbol) } label: { row.contentShape(Rectangle()) }.accessibilityLabel(L("添加 %@", symbol.name)) }
    }

    private func add(_ symbol: StockSymbol) { if removedUndo?.symbol.id == symbol.id { clearUndo() }; list.add(symbol) }
    /// Return in the search field adds the first result that is not already in the watchlist.
    private func addFirstMatch() {
        guard let first = matches.first(where: { m in !list.symbols.contains { $0.id == m.id } }) else { return }; add(first)
    }
    private func refreshOrRetry() {
        guard !busy else { return }
        if term.isEmpty { list.refresh() } else { searchAttempt += 1 }
    }
    private func clearUndo() { undoTask?.cancel(); undoTask = nil; removedUndo = nil }
    private func removeSymbol(_ symbol: StockSymbol) {
        guard let index = list.remove(symbol) else { return }
        removedUndo = (symbol, index); undoTask?.cancel(); undoTask = Task { do { try await Task.sleep(for: .seconds(3)) } catch { return }; removedUndo = nil }
    }
    private func moveSymbol(at index: Int, by delta: Int) {
        let target = index + delta; guard list.symbols.indices.contains(index), list.symbols.indices.contains(target) else { return }
        list.move(fromOffsets: IndexSet(integer: index), toOffset: delta > 0 ? target + 1 : target)
    }
    /// Neutral market tag: field fill, secondary ink and a hairline, legible in both appearances (no saturated fills under tiny white text).
    private func badge(_ s: StockSymbol) -> some View {
        Text(s.market).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(OrielPalette.mutedText).lineLimit(1).fixedSize()
            .padding(.horizontal, 3).padding(.vertical, 1).frame(minWidth: 18)
            .background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color(nsColor: OrielPalette.border).opacity(0.35), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }

    /// VoiceOver reading of a quote row: "name, price, up 1.23%".
    private func spokenQuote(_ name: String, _ q: StockQuote?) -> String {
        guard let q, let pct = Double(q.percent) else { return L("%@，暂无报价", name) }
        let magnitude = q.percent.trimmingCharacters(in: CharacterSet(charactersIn: "+-")) + "%"
        return pct > 0 ? L("%@，%@，上涨 %@", name, q.price, magnitude) : pct < 0 ? L("%@，%@，下跌 %@", name, q.price, magnitude) : L("%@，%@，平盘", name, q.price)
    }

    private func quoteRow(_ symbol: StockSymbol, index: Bool = false, rowIndex: Int = 0, rowCount: Int = 0) -> some View {
        let q = list.quotes[symbol.id], move = Double(q?.change ?? "") ?? 0, ink: Color = move > 0 ? up : (move < 0 ? down : .primary)
        let name = index ? L(symbol.name) : symbol.name, managing = editing && !index
        func moveBtn(_ icon: String, _ label: String, _ delta: Int, disabled: Bool) -> some View {
            Button { moveSymbol(at: rowIndex, by: delta) } label: { Image(systemName: icon).font(.system(size: 10, weight: .medium)).foregroundStyle(OrielPalette.mutedText).frame(width: 22, height: 22) }
                .buttonStyle(OrielIconButtonStyle()).disabled(disabled).accessibilityLabel(label)
        }
        return HStack(spacing: 2) {
            HStack(spacing: 4) {
                if !index {
                    if editing {
                        Button { removeSymbol(symbol) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(Color(nsColor: .systemRed)).frame(width: 20, height: 20) }
                            .buttonStyle(OrielIconButtonStyle(size: 20)).accessibilityLabel(L("移除 %@", symbol.name))
                    } else { badge(symbol) }
                }
                Text(name).foregroundStyle(OrielPalette.text).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if managing {
                HStack(spacing: 4) { moveBtn("chevron.up", L("上移"), -1, disabled: rowIndex <= 0); moveBtn("chevron.down", L("下移"), 1, disabled: rowIndex + 1 >= rowCount) }
            } else {
                Group {
                    Text(q?.price ?? "—").frame(width: 52, alignment: .trailing); Text(signed(q?.change)).frame(width: 52, alignment: .trailing)
                    Text(q.map { signed($0.percent) + "%" } ?? "—").frame(width: 58, alignment: .trailing)
                }.lineLimit(1).minimumScaleFactor(0.75)
            }
        }.monospacedDigit().foregroundStyle(ink).padding(.horizontal, 7).frame(height: index ? 24 : 28)
            .accessibilityElement(children: managing ? .contain : .ignore)
            .accessibilityLabel(managing ? name : spokenQuote(name, q))
            .accessibilityHint(symbol.code + (q.map { " · " + $0.asOf } ?? ""))
    }

    private func signed(_ v: String?) -> String { guard let v, let n = Double(v) else { return "—" }; return n > 0 && !v.hasPrefix("+") ? "+" + v : v }
}

private struct StockRowHoverArea: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> TrackingView { let v = TrackingView(); v.changed = changed; return v }
    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }
    final class TrackingView: NSView {
        var changed: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with e: NSEvent) { changed?(true) }
        override func mouseExited(with e: NSEvent) { changed?(false) }
    }
}
