import SwiftUI

struct StocksView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var list: StockWatchlist
    var onStockHover: (StockSymbol, Bool) -> Void = { _, _ in }
    @State private var compactSymbolID: String?
    @State private var query = ""
    @State private var matches: [StockSymbol] = []
    @State private var searchStatus = ""
    @State private var searchAttempt = 0
    private struct SearchRequest: Equatable { let term: String; let attempt: Int }
    @State private var editing = false
    @State private var sort: Column?
    @State private var ascending = false
    @State private var removedUndo: (symbol: StockSymbol, index: Int)?
    @State private var undoTask: Task<Void, Never>?

    private enum Column: String, CaseIterable {
        case price = "最新价", change = "涨跌额", percent = "涨跌幅"

        func number(_ quote: StockQuote?) -> Double? {
            guard let quote else { return nil }
            switch self {
            case .price: return Double(quote.price)
            case .change: return Double(quote.change)
            case .percent: return Double(quote.percent)
            }
        }
    }

    private static let riseRed = Color(red: 0.88, green: 0.24, blue: 0.26)
    private static let fallGreen = Color(red: 0.08, green: 0.62, blue: 0.34)
    private var up: Color { preferences.stockColorScheme.isRedUp ? Self.riseRed : Self.fallGreen }
    private var down: Color { preferences.stockColorScheme.isRedUp ? Self.fallGreen : Self.riseRed }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sorted: [StockSymbol] {
        guard let sort else { return list.symbols }
        return list.symbols.sorted { lhs, rhs in
            guard let l = sort.number(list.quotes[lhs.id]) else { return false }
            guard let r = sort.number(list.quotes[rhs.id]) else { return true }
            return ascending ? l < r : l > r
        }
    }

    var body: some View {
        GeometryReader { area in
            if area.size.height < 120 || area.size.width < 210 {
                compactQuote
            } else {
                fullList
            }
        }
        .foregroundStyle(OrielPalette.text)
        .tint(OrielPalette.tint)
        .accentColor(OrielPalette.tint)
        .onDisappear {
            undoTask?.cancel()
            undoTask = nil
        }
    }

    private var compactQuote: some View {
        let symbols = list.symbols.isEmpty ? [StockSymbol.index] : list.symbols
        let symbol = symbols.first { $0.id == compactSymbolID } ?? symbols[0]
        let quote = list.quotes[symbol.id]
        let percent = quote.map { signed($0.percent) + "%" } ?? "—"
        let change = Double(quote?.percent ?? "") ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            Menu(symbol.name) {
                ForEach(symbols) { item in
                    Button(item.name) { compactSymbolID = item.id }
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .font(.system(size: 10, weight: .medium))
            HStack(spacing: 4) {
                Text(quote?.price ?? "—")
                Text(percent).foregroundStyle(change > 0 ? up : change < 0 ? down : Color.primary)
            }
            .font(.system(size: 10)).monospacedDigit()
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var fullList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(OrielPalette.mutedText)
                    TextField(L("代码 / 名称 / 拼音"), text: $query).textFieldStyle(.plain)
                        .accessibilityLabel(L("搜索股票"))
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel(L("清除搜索"))
                    }
                }
                .padding(.horizontal, 7).frame(height: 25).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 5))
                Button {
                    if term.isEmpty { list.refresh() } else { searchAttempt += 1 }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 25)
                        .background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 5))
                }
                .disabled(term.isEmpty && list.loading)
                .help(term.isEmpty ? L("刷新行情") : L("重新搜索"))
                .accessibilityLabel(term.isEmpty ? L("刷新行情") : L("重新搜索"))
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            if term.isEmpty {
                GeometryReader { area in
                    ScrollView(area.size.height < 120 ? [.horizontal, .vertical] : .horizontal, showsIndicators: false) {
                        VStack(spacing: 0) {
                            headerRow
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    let rows = editing ? list.symbols : sorted
                                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, symbol in
                                        quoteRow(symbol, rowIndex: index, rowCount: rows.count)
                                            .background {
                                                if !editing {
                                                    StockRowHoverArea { onStockHover(symbol, $0) }
                                                        .onDisappear { onStockHover(symbol, false) }
                                                }
                                            }
                                    }
                                    if rows.isEmpty { Text(L("搜索股票以加入自选")).foregroundStyle(OrielPalette.mutedText).padding(.vertical) }
                                }
                            }
                            HStack {
                                Text(L("腾讯财经")).fontWeight(.medium)
                                Spacer()
                                Text(list.loading ? L("更新中…") : list.statusText)
                            }.font(.system(size: 9.5)).foregroundStyle(OrielPalette.mutedText).padding(.horizontal, 7).frame(height: 20)
                            quoteRow(.index, index: true)
                                .help(list.quotes[StockSymbol.index.id]?.asOf ?? L("上证指数"))
                                .background(Color(nsColor: OrielPalette.field).opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                                .padding(.horizontal, 4)
                                .padding(.bottom, 3)
                        }
                        .frame(width: max(area.size.width, 246), height: max(area.size.height, 120))
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { symbol in
                            let added = list.symbols.contains(where: { $0.id == symbol.id })
                            searchRow(symbol, added: added)
                                .background(StockRowHoverArea { onStockHover(symbol, $0) })
                                .onDisappear { onStockHover(symbol, false) }
                        }
                        if matches.isEmpty { Text(searchStatus).foregroundStyle(OrielPalette.mutedText).padding(.top, 10) }
                    }
                }
            }
            if let undo = removedUndo {
                HStack(spacing: 6) {
                    Text(L("已移除 %@", undo.symbol.name))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(OrielPalette.text)
                    Spacer(minLength: 0)
                    Button(L("撤销")) {
                        undoTask?.cancel()
                        undoTask = nil
                        list.insert(undo.symbol, at: undo.index)
                        removedUndo = nil
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(OrielPalette.tint)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
        }
        .font(.system(size: 12)).buttonStyle(.plain)
        .task(id: SearchRequest(term: term, attempt: searchAttempt)) {
            let input = term
            matches = []
            guard !input.isEmpty else { return }
            searchStatus = L("正在搜索…")
            do {
                try await Task.sleep(for: .milliseconds(250))
                let result = try await TencentMarket.search(input)
                try Task.checkCancellation()
                matches = result
                searchStatus = L("没有匹配的股票")
            } catch {
                if !Task.isCancelled { searchStatus = L("搜索失败，点刷新重试") }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(editing ? L("管理自选股") : L("我的自选"))
                    .lineLimit(1)
                if !editing {
                    Button { editing = true } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(OrielPalette.mutedText)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .help(L("管理自选股"))
                    .accessibilityLabel(L("编辑"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editing {
                Button { editing = false } label: {
                    Text(L("完成"))
                        .fontWeight(.medium)
                        .foregroundStyle(OrielPalette.tint)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
            } else {
                ForEach(Column.allCases, id: \.self) { col in
                    Button {
                        if sort == col {
                            if !ascending { ascending = true }
                            else { sort = nil; ascending = false }
                        } else {
                            sort = col
                            ascending = false
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(L(col.rawValue))
                            Image(systemName: sort == col ? (ascending ? "chevron.up" : "chevron.down") : "arrow.up.arrow.down")
                                .font(.system(size: 8))
                        }
                    }
                    .foregroundStyle(sort == col ? OrielPalette.text : OrielPalette.mutedText)
                    .frame(width: col == .percent ? 58 : 52, alignment: .trailing)
                    .help(sort == col ? (ascending ? L("升序 · 点击恢复默认") : L("降序 · 点击切换升序")) : L("点击排序"))
                }
            }
        }
        .font(.system(size: 10)).padding(.horizontal, 7).frame(height: 26)
    }

    @ViewBuilder
    private func searchRow(_ symbol: StockSymbol, added: Bool) -> some View {
        if added {
            HStack(spacing: 5) {
                badge(symbol)
                Text(symbol.name).foregroundStyle(OrielPalette.text).lineLimit(1)
                Text(symbol.code).foregroundStyle(OrielPalette.mutedText).font(.caption2)
                Spacer()
                Text(L("已添加"))
                    .font(.system(size: 10))
                    .foregroundStyle(OrielPalette.mutedText)
                Button { removeSymbol(symbol) } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(OrielPalette.mutedText)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L("移除") + symbol.name)
                .help(L("移除"))
            }
            .padding(.horizontal, 7).frame(height: 28)
        } else {
            Button {
                if removedUndo?.symbol.id == symbol.id {
                    undoTask?.cancel()
                    undoTask = nil
                    removedUndo = nil
                }
                list.add(symbol)
            } label: {
                HStack(spacing: 5) {
                    badge(symbol)
                    Text(symbol.name).foregroundStyle(OrielPalette.text).lineLimit(1)
                    Text(symbol.code).foregroundStyle(OrielPalette.mutedText).font(.caption2)
                    Spacer()
                    Image(systemName: "plus.circle").foregroundStyle(OrielPalette.tint)
                }.padding(.horizontal, 7).frame(height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel(L("添加") + symbol.name)
        }
    }

    private func removeSymbol(_ symbol: StockSymbol) {
        guard let index = list.remove(symbol) else { return }
        removedUndo = (symbol, index)
        undoTask?.cancel()
        undoTask = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            removedUndo = nil
        }
    }

    private func moveSymbol(at index: Int, by delta: Int) {
        let target = index + delta
        guard list.symbols.indices.contains(index), list.symbols.indices.contains(target) else { return }
        list.move(fromOffsets: IndexSet(integer: index), toOffset: delta > 0 ? target + 1 : target)
    }

    private func badge(_ symbol: StockSymbol) -> some View {
        Text(symbol.market).font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white).padding(.horizontal, 2.5).padding(.vertical, 1)
            .background(symbol.market == "HK" ? Color.orange : symbol.market == "US" ? Color.blue : Self.riseRed,
                        in: RoundedRectangle(cornerRadius: 2))
    }

    private func quoteRow(_ symbol: StockSymbol, index: Bool = false, rowIndex: Int = 0, rowCount: Int = 0) -> some View {
        let quote = list.quotes[symbol.id]
        let move = Double(quote?.change ?? "") ?? 0
        let ink = move > 0 ? up : (move < 0 ? down : .primary)
        return HStack(spacing: 2) {
            HStack(spacing: 4) {
                if !index {
                    if editing {
                        Button { removeSymbol(symbol) } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(Self.riseRed)
                                .frame(width: 18, height: 20)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L("移除") + symbol.name)
                    } else { badge(symbol) }
                }
                Text(index ? L(symbol.name) : symbol.name).foregroundStyle(OrielPalette.text).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if editing && !index {
                HStack(spacing: 4) {
                    Button { moveSymbol(at: rowIndex, by: -1) } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .medium))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .disabled(rowIndex <= 0)
                    .foregroundStyle(rowIndex <= 0 ? Color(nsColor: OrielPalette.disabled) : OrielPalette.mutedText)
                    .accessibilityLabel(L("上移"))
                    Button { moveSymbol(at: rowIndex, by: 1) } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .disabled(rowIndex + 1 >= rowCount)
                    .foregroundStyle(rowIndex + 1 >= rowCount ? Color(nsColor: OrielPalette.disabled) : OrielPalette.mutedText)
                    .accessibilityLabel(L("下移"))
                }
            } else {
                Text(quote?.price ?? "—").frame(width: 52, alignment: .trailing)
                Text(signed(quote?.change)).frame(width: 52, alignment: .trailing)
                Text(quote.map { signed($0.percent) + "%" } ?? "—").frame(width: 58, alignment: .trailing)
            }
        }
        .monospacedDigit().foregroundStyle(ink)
        .padding(.horizontal, 7).frame(height: index ? 24 : 28)
        .accessibilityHint(symbol.code + (quote.map { " · " + $0.asOf } ?? ""))
    }

    private func signed(_ value: String?) -> String {
        guard let value, let number = Double(value) else { return "—" }
        return number > 0 && !value.hasPrefix("+") ? "+" + value : value
    }
}

/// Track the whole row even when another app owns keyboard focus.
private struct StockRowHoverArea: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.changed = changed
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }

    final class TrackingView: NSView {
        var changed: ((Bool) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }
}
