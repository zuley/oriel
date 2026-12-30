import Combine
import SwiftUI

struct StockSymbol: Identifiable, Codable, Equatable, Sendable {
    let id: String, name: String
    var market: String { String(id.prefix(2)).uppercased() }
    var code: String { String(id.dropFirst(2)) }
    static let index = StockSymbol(id: "sh000001", name: "上证指数")
    static let initial = [StockSymbol(id: "sz300502", name: "新易盛"), StockSymbol(id: "hk02636", name: "传音控股"), StockSymbol(id: "sh600183", name: "生益科技"),
                          StockSymbol(id: "usSPCX", name: "SpaceX"), StockSymbol(id: "hk02513", name: "智谱"), StockSymbol(id: "sz002400", name: "省广集团")]
}

enum StockColorScheme: String, CaseIterable, Identifiable {
    case redUp = "红涨绿跌", greenUp = "绿涨红跌"
    var id: String { rawValue }
    var isRedUp: Bool { self == .redUp }
    /// Appearance-aware rise / fall inks. Light: ≥ 4.5:1 on #FEFEFE and #F1F1F1; dark: ≥ 4.5:1 on #1E1E1E and the #323232 field.
    static let riseRed = Color(nsColor: ink(light: 0xC9303A, dark: 0xFF6B6B)), fallGreen = Color(nsColor: ink(light: 0x0A7D44, dark: 0x34C77B))
    private static func ink(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        }
    }
    var up: Color { isRedUp ? Self.riseRed : Self.fallGreen }
    var down: Color { isRedUp ? Self.fallGreen : Self.riseRed }
}

struct StockQuote: Sendable { let providerCode, price, change, percent, asOf: String }
struct IntradaySession: Sendable { let points: [MinutePrice], previousClose: Double? }
struct MinutePrice: Sendable { let minute: Int, price: Double }

struct DailyCandle: Sendable {
    let date: String, open, close, high, low: Double
    static func parse(_ data: Data, key: String) throws -> [Self] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["code"] as? Int == 0,
              let series = (root["data"] as? [String: Any])?[key] as? [String: Any], let rows = (series["qfqday"] ?? series["day"]) as? [[Any]] else { throw URLError(.cannotParseResponse) }
        let candles = rows.compactMap { row -> Self? in
            guard row.count >= 5, let date = row[0] as? String, let f = Array(row[1...4]) as? [String] else { return nil }
            let p = f.compactMap(Double.init); guard p.count == 4, p.allSatisfy(\.isFinite), p[2] >= max(p[0], p[1]), p[3] <= min(p[0], p[1]) else { return nil }
            return Self(date: date, open: p[0], close: p[1], high: p[2], low: p[3])
        }
        guard !candles.isEmpty else { throw URLError(.cannotParseResponse) }; return Array(candles.sorted { $0.date < $1.date }.suffix(60))
    }
}

enum TencentMarket {
    private static func fetch(_ base: String, query: [(String, String)] = []) async throws -> Data {
        var url = URL(string: base)
        if !query.isEmpty { var comps = URLComponents(string: base)!; comps.queryItems = query.map { .init(name: $0.0, value: $0.1) }; url = comps.url }
        guard let url else { throw URLError(.badURL) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10); req.setValue("https://gu.qq.com/", forHTTPHeaderField: "Referer")
        let (data, res) = try await URLSession.shared.data(for: req)
        guard (res as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { throw URLError(.badServerResponse) }; return data
    }

    static func quotes(for symbols: [StockSymbol]) async throws -> [String: StockQuote] {
        let ids = symbols.map(\.id), enc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        var quotes: [String: StockQuote] = [:]
        for start in stride(from: 0, to: ids.count, by: 40) {
            let batch = ids[start..<min(start + 40, ids.count)], bytes = try await fetch("https://qt.gtimg.cn/q=" + batch.joined(separator: ","))
            guard let text = String(data: bytes, encoding: .init(rawValue: enc)) else { throw URLError(.cannotDecodeContentData) }
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.components(separatedBy: "=\""); guard parts.count == 2, parts[0].hasPrefix("v_") else { continue }
                let id = String(parts[0].dropFirst(2)), f = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\";")).components(separatedBy: "~")
                guard batch.contains(id), f.count > 32, let p = Double(f[3]), p.isFinite, p > 0, Double(f[31])?.isFinite == true, Double(f[32])?.isFinite == true else { continue }
                quotes[id] = StockQuote(providerCode: f[2], price: f[3], change: f[31], percent: f[32], asOf: f[30])
            }
        }
        guard !quotes.isEmpty else { throw URLError(.cannotParseResponse) }; return quotes
    }

    private static func chartKey(for symbol: StockSymbol, quote: StockQuote?) async throws -> String {
        guard symbol.market == "US" else { return symbol.id }
        let code: String? = if let quote { quote.providerCode } else { try await quotes(for: [symbol])[symbol.id]?.providerCode }
        guard let code, !code.isEmpty else { throw URLError(.cannotParseResponse) }; return "us" + code
    }

    static func intraday(for symbol: StockSymbol, quote: StockQuote?) async throws -> IntradaySession {
        let key = try await chartKey(for: symbol, quote: quote)
        let data = try await fetch("https://web.ifzq.gtimg.cn/appstock/app/\(symbol.market == "US" ? "UsMinute" : "minute")/query", query: [("code", key)])
        struct Env: Decodable { struct Series: Decodable { struct S: Decodable { let data: [String] }; let qt: [String: [String]]?, data: S }; let code: Int, data: [String: Series] }
        let res = try JSONDecoder().decode(Env.self, from: data); guard res.code == 0, let session = res.data[key] else { throw URLError(.cannotParseResponse) }
        let points = session.data.data.compactMap { row -> MinutePrice? in
            let f = row.split(separator: " ")
            guard f.count >= 2, f[0].count == 4, let h = Int(f[0].prefix(2)), (0..<24).contains(h), let m = Int(f[0].suffix(2)), (0..<60).contains(m),
                  let p = Double(f[1]), p.isFinite, p > 0 else { return nil }
            return MinutePrice(minute: h * 60 + m, price: p)
        }
        guard !points.isEmpty else { throw URLError(.cannotParseResponse) }
        let prev = session.qt?[key].flatMap { $0.count > 4 ? Double($0[4]).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } : nil }
        return IntradaySession(points: points.sorted { $0.minute < $1.minute }, previousClose: prev)
    }

    static func dailyCandles(for symbol: StockSymbol, quote: StockQuote?) async throws -> [DailyCandle] {
        let key = try await chartKey(for: symbol, quote: quote)
        return try DailyCandle.parse(try await fetch("https://web.ifzq.gtimg.cn/appstock/app/\(symbol.market == "US" ? "usfqkline" : "fqkline")/get", query: [("param", key + ",day,,,60,qfq")]), key: key)
    }

    static func search(_ query: String) async throws -> [StockSymbol] {
        let data = try await fetch("https://smartbox.gtimg.cn/s3/", query: [("t", "all"), ("q", query)])
        guard let raw = String(data: data, encoding: .utf8), let a = raw.firstIndex(of: "\""), let b = raw.lastIndex(of: "\""), a < b else { throw URLError(.cannotParseResponse) }
        var seen = Set<String>()
        return try JSONDecoder().decode(String.self, from: Data(raw[a...b].utf8)).split(separator: "^").compactMap { row in
            let f = row.components(separatedBy: "~"); guard f.count >= 3 else { return nil }; let market = f[0]; var code = f[1].uppercased()
            switch market {
            case "sh", "sz", "hk": guard code.allSatisfy(\.isNumber) else { return nil }
            case "us": if let dot = code.lastIndex(of: "."), ["N", "OQ", "O", "A", "PS", "AM"].contains(String(code[code.index(after: dot)...])) { code = String(code[..<dot]) }
            default: return nil
            }
            guard !code.isEmpty, code.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 45 }), seen.insert(market + code).inserted else { return nil }
            return StockSymbol(id: market + code, name: f[2])
        }
    }
}

@MainActor
final class StockWatchlist: ObservableObject {
    /// `idle` until the first request settles; `delayed` is the normal success state (free quotes may lag).
    enum Status {
        case idle, delayed, partial, refreshFailed, loadFailed
        var text: String {
            switch self {
            case .idle: ""
            case .delayed: L("行情可能延时")
            case .partial: L("部分行情缺失")
            case .refreshFailed: L("刷新失败 · 显示上次报价")
            case .loadFailed: L("行情加载失败")
            }
        }
        var isFailure: Bool { self == .refreshFailed || self == .loadFailed }
    }
    @Published private(set) var symbols: [StockSymbol]
    @Published private(set) var quotes: [String: StockQuote] = [:]
    @Published private(set) var status: Status = .idle
    @Published private(set) var loading = false
    /// Wall-clock time of the last successful quote fetch; survives later failures so the footer can say how old the prices are.
    @Published private(set) var lastUpdated: Date?
    var statusText: String { status.text }
    /// "Updated HH:mm:ss" for the footer, nil before the first success.
    var updatedText: String? { lastUpdated.map { L("更新于 %@", Self.clockText($0)) } }
    nonisolated static func clockText(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
    private let defaults: UserDefaults, fetchQuotes: @Sendable ([StockSymbol]) async throws -> [String: StockQuote], key = "watchlist.symbols.v1"
    private var visibilityOwners = Set<String>(), ticker: Task<Void, Never>?, request: Task<Void, Never>?, lastQuoteUpdate: ContinuousClock.Instant?
    private static let interval: Duration = .seconds(30)

    init(defaults: UserDefaults = .standard, fetchQuotes: @escaping @Sendable ([StockSymbol]) async throws -> [String: StockQuote] = TencentMarket.quotes(for:)) {
        self.defaults = defaults; self.fetchQuotes = fetchQuotes
        symbols = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([StockSymbol].self, from: $0) } ?? StockSymbol.initial
    }
    func setVisible(_ visible: Bool, owner: String = "panel") {
        if visible { visibilityOwners.insert(owner) } else { visibilityOwners.remove(owner) }
        let any = !visibilityOwners.isEmpty; guard any != (ticker != nil) else { return }
        if any {
            let rem = lastQuoteUpdate.map { Self.interval - $0.duration(to: .now) } ?? .zero; if rem <= .zero { refresh() }
            ticker = Task { [weak self] in
                var delay = rem > .zero ? rem : Self.interval
                while !Task.isCancelled { do { try await Task.sleep(for: delay) } catch { return }; if self?.loading == false { self?.refresh() }; delay = Self.interval }
            }
        } else { ticker?.cancel(); ticker = nil; request?.cancel(); loading = false }
    }
    func toggle(_ symbol: StockSymbol) { if remove(symbol) == nil { add(symbol) } }
    func add(_ symbol: StockSymbol) { guard !symbols.contains(where: { $0.id == symbol.id }) else { return }; symbols.append(symbol); persistAndRefresh() }
    @discardableResult func remove(_ symbol: StockSymbol) -> Int? {
        guard let i = symbols.firstIndex(where: { $0.id == symbol.id }) else { return nil }; symbols.remove(at: i); persistAndRefresh(); return i
    }
    func insert(_ symbol: StockSymbol, at index: Int) {
        guard !symbols.contains(where: { $0.id == symbol.id }) else { return }; symbols.insert(symbol, at: min(max(0, index), symbols.count)); persistAndRefresh()
    }
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let count = symbols.count, moving = source.sorted().compactMap { symbols.indices.contains($0) ? symbols[$0] : nil }; guard !moving.isEmpty else { return }
        for i in source.sorted(by: >) where symbols.indices.contains(i) { symbols.remove(at: i) }
        symbols.insert(contentsOf: moving, at: min(max(0, destination - source.filter { $0 < destination }.count), count - moving.count)); persist()
    }
    private func persist() { defaults.set(try? JSONEncoder().encode(symbols), forKey: key) }
    private func persistAndRefresh() { persist(); lastQuoteUpdate = nil; refresh() }
    func refresh() {
        request?.cancel(); loading = true; let items = symbols.filter { $0.id != StockSymbol.index.id } + [.index]
        request = Task { [weak self, items, fetchQuotes] in
            do {
                let res = try await fetchQuotes(items); try Task.checkCancellation()
                self?.quotes = res; self?.lastQuoteUpdate = .now; self?.lastUpdated = Date(); self?.status = res.count < items.count ? .partial : .delayed
            } catch { guard !Task.isCancelled else { return }; self?.status = self?.quotes.isEmpty == false ? .refreshFailed : .loadFailed }
            self?.loading = false
        }
    }
}

private enum StockChartPeriod: String, CaseIterable { case intraday = "分时", daily = "日 K" }

@MainActor
final class StockChartHover: ObservableObject {
    enum Series { case intraday(IntradaySession), daily([DailyCandle]) }
    @Published fileprivate private(set) var period = StockChartPeriod.intraday
    @Published private(set) var series: Series?
    @Published private(set) var failed = false
    private var symbol: StockSymbol?, quote: StockQuote?, task: Task<Void, Never>?, leaveTask: Task<Void, Never>?
    private var insideRow = false, panel: NSPanel?, cache: [String: (expires: Date, series: Series)] = [:]
    var containsPointer: Bool { panel?.frame.contains(NSEvent.mouseLocation) == true }

    func enter(_ symbol: StockSymbol, quote: StockQuote?, parent: NSPanel) {
        if containsPointer { return }; leaveTask?.cancel(); if self.symbol?.id == symbol.id { insideRow = true; return }
        dismiss(); insideRow = true; self.symbol = symbol; self.quote = quote; period = .intraday
        task = Task { [weak self, weak parent] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, let parent, parent.isVisible, !parent.ignoresMouseEvents else { return }
            let popup = makePanel(parent: parent); popup.contentView = NSHostingView(rootView: StockChartView(symbol: symbol, chart: self))
            panel = popup; parent.addChildWindow(popup, ordered: .above); popup.orderFrontRegardless(); load(.intraday)
        }
    }
    fileprivate func load(_ period: StockChartPeriod) {
        guard let symbol else { return }; task?.cancel(); self.period = period; failed = false; cache = cache.filter { $0.value.expires > Date() }
        let key = symbol.id + ":" + period.rawValue, cached = cache[key]; series = cached?.series; if cached != nil && period == .daily { return }
        task = Task { [weak self, quote] in
            var delay = cached?.expires.timeIntervalSinceNow ?? 0
            while !Task.isCancelled {
                do {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }; try Task.checkCancellation()
                    let res: Series = period == .intraday ? .intraday(try await TencentMarket.intraday(for: symbol, quote: quote)) : .daily(try await TencentMarket.dailyCandles(for: symbol, quote: quote))
                    try Task.checkCancellation(); guard let self else { return }
                    delay = period == .intraday ? 30 : 300; self.cache[key] = (Date().addingTimeInterval(delay), res); self.series = res; self.failed = false
                } catch { guard !Task.isCancelled else { return }; self?.series = nil; self?.failed = true; delay = 30 }
                if period == .daily { return }
            }
        }
    }
    func exit(_ id: String) { guard symbol?.id == id else { return }; insideRow = false; if panel == nil { dismiss() } else { scheduleDismiss() } }
    fileprivate func popupHover(_ inside: Bool) { if inside { insideRow = false; leaveTask?.cancel() } else if !insideRow { scheduleDismiss() } }
    private func scheduleDismiss() {
        leaveTask?.cancel(); leaveTask = Task { [weak self] in do { try await Task.sleep(for: .milliseconds(180)) } catch { return }; if self?.containsPointer == false { self?.dismiss() } }
    }
    func dismiss() {
        guard symbol != nil else { return }; leaveTask?.cancel(); task?.cancel(); insideRow = false; symbol = nil
        if let p = panel { p.parent?.removeChildWindow(p); p.orderOut(nil); p.contentView = nil; panel = nil }; series = nil; failed = false
    }
    private func makePanel(parent: NSPanel) -> NSPanel {
        let ptr = NSEvent.mouseLocation, vis = (NSScreen.screens.first { $0.frame.contains(ptr) } ?? parent.screen)?.visibleFrame ?? parent.frame
        let sz = CGSize(width: min(244, vis.width), height: min(126, vis.height)), right = ptr.x + 6, x = right + sz.width <= vis.maxX ? right : ptr.x - 6 - sz.width
        let frame = NSRect(x: min(max(x, vis.minX), vis.maxX - sz.width), y: min(max(ptr.y + 10 - sz.height, vis.minY), vis.maxY - sz.height), width: sz.width, height: sz.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.configureFloating(shadow: true); p.level = parent.level; p.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]; p.appearance = parent.effectiveAppearance; return p
    }
}

private struct StockChartView: View {
    @ObservedObject private var l10n = Localization.shared
    @ObservedObject private var preferences = AppPreferences.shared
    let symbol: StockSymbol
    @ObservedObject var chart: StockChartHover
    private var up: Color { preferences.stockColorScheme.up }
    private var down: Color { preferences.stockColorScheme.down }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                ForEach(StockChartPeriod.allCases, id: \.self) { period in
                    Button { chart.load(period) } label: {
                        Text(L(period.rawValue)).font(.system(size: 10, weight: .medium)).padding(.horizontal, 7).frame(height: 18)
                            .background(chart.period == period ? Color(nsColor: OrielPalette.selection) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }.buttonStyle(.plain).accessibilityAddTraits(chart.period == period ? .isSelected : [])
                }
            }
            ZStack {
                switch chart.series {
                case .daily(let c): daily(c)
                case .intraday(let s): intraday(s)
                case nil: if chart.failed { orielIconButton("arrow.clockwise", L("重试")) { chart.load(chart.period) } } else { ProgressView().controlSize(.small) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(7).foregroundStyle(OrielPalette.text).tint(OrielPalette.tint).background(Color(nsColor: OrielPalette.surface), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: OrielPalette.divider)) }.onHover { chart.popupHover($0) }
    }
    private func intraday(_ session: IntradaySession) -> some View {
        let pts = session.points, hk = symbol.market == "HK", lunch = hk ? 720 : 690
        func tm(_ m: Int) -> Int { symbol.market == "US" ? m : m - max(0, min(780, m) - lunch) }
        let start = tm(min(570, pts.first?.minute ?? 570)), end = tm(max(hk || symbol.market == "US" ? 960 : 900, pts.last?.minute ?? 0))
        return priceChart(low: pts.map(\.price).min() ?? 0, high: pts.map(\.price).max() ?? 0, reference: session.previousClose) { ctx, size, y in
            var last = CGPoint.zero
            let line = Path { path in for (i, p) in pts.enumerated() { last = CGPoint(x: 1 + CGFloat(tm(p.minute) - start) / CGFloat(max(1, end - start)) * (size.width - 2), y: y(p.price)); if i == 0 { path.move(to: last) } else { path.addLine(to: last) } } }
            ctx.stroke(line, with: .color(OrielPalette.tint), lineWidth: 1.2)
            if pts.count == 1 { ctx.fill(Path(ellipseIn: CGRect(x: last.x - 1, y: last.y - 1, width: 2, height: 2)), with: .color(OrielPalette.tint)) }
        }.accessibilityLabel(L("%@ 分时走势", symbol.name))
    }
    private func daily(_ candles: [DailyCandle]) -> some View {
        priceChart(low: candles.map(\.low).min() ?? 0, high: candles.map(\.high).max() ?? 0, reference: nil) { ctx, size, y in
            guard !candles.isEmpty else { return }; let step = size.width / CGFloat(candles.count), w = min(8, max(1, step * 0.68))
            for (i, bar) in candles.enumerated() {
                let x = (CGFloat(i) + 0.5) * step, color: Color = bar.close == bar.open ? .gray : (bar.close > bar.open ? up : down)
                ctx.stroke(Path { $0.move(to: .init(x: x, y: y(bar.high))); $0.addLine(to: .init(x: x, y: y(bar.low))) }, with: .color(color), lineWidth: 1)
                ctx.fill(Path(CGRect(x: x - w / 2, y: min(y(bar.open), y(bar.close)), width: w, height: max(1, abs(y(bar.open) - y(bar.close))))), with: .color(color))
            }
        }.accessibilityLabel(L("%@ 日 K 线", symbol.name))
    }
    private func priceChart(low: Double, high: Double, reference: Double?, draw: @escaping (GraphicsContext, CGSize, (Double) -> CGFloat) -> Void) -> some View {
        let radius = reference.map { max(abs(high - $0), abs(low - $0)) } ?? 0, bottom = reference.map { max(0, $0 - radius) } ?? low, top = reference.map { $0 + radius } ?? high, span = top - bottom
        let ticks = span > 0 ? (0...4).map { top - span * Double($0) / 4 } : [top]
        let fmt = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(max(symbol.market == "HK" ? 3 : 2, span > 0 ? min(8, Int(ceil(-log10(span / 4)))) : 0)))
        return Canvas { ctx, size in
            let labels = ticks.map { price -> GraphicsContext.ResolvedText in
                let t = price.formatted(fmt), c: Color = reference.flatMap { t != $0.formatted(fmt) ? (price > $0 ? up : down) : nil } ?? .secondary
                return ctx.resolve(Text(t).font(.system(size: 9)).monospacedDigit().foregroundStyle(c))
            }
            let sizes = labels.map { $0.measure(in: size) }, inset = ceil((sizes.map(\.height).max() ?? 0) / 2), w = max(0, size.width - (sizes.map(\.width).max() ?? 0) - 5)
            func y(_ price: Double) -> CGFloat { span > 0 ? inset + (top - price) / span * max(0, size.height - 2 * inset) : size.height / 2 }
            for (tick, label) in zip(ticks, labels) { let h = y(tick); ctx.stroke(Path { $0.move(to: .init(x: 0, y: h)); $0.addLine(to: .init(x: w, y: h)) }, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5); ctx.draw(label, at: CGPoint(x: size.width, y: h), anchor: .trailing) }
            draw(ctx, CGSize(width: w, height: size.height), y)
        }
    }
}
