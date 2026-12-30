import AppKit
import XCTest

private actor QuoteSource {
    var requests: [[String]] = []

    func load(_ symbols: [StockSymbol]) -> [String: StockQuote] {
        requests.append(symbols.map(\.id))
        let quote = StockQuote(providerCode: "000001", price: "10", change: "1", percent: "1", asOf: "20261106150000")
        return [StockSymbol.index.id: quote]
    }
}

/// Returns a quote for every requested symbol until switched to failing.
private actor FailureGate {
    var failing = false
    func setFailing(_ value: Bool) { failing = value }
    func load(_ symbols: [StockSymbol]) throws -> [String: StockQuote] {
        if failing { throw URLError(.notConnectedToInternet) }
        let quote = StockQuote(providerCode: "000001", price: "10", change: "-1", percent: "-1", asOf: "now")
        return Dictionary(uniqueKeysWithValues: symbols.map { ($0.id, quote) })
    }
}

@MainActor
final class StockWatchlistTests: XCTestCase {
    func testCompactRefreshUpdatesQuotesEvenWithARetainedSearch() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = QuoteSource(), commands = StocksCommands()
        let list = StockWatchlist(defaults: defaults) { symbols in await source.load(symbols) }
        let searched = expectation(description: "Search ran in the full list")
        let content = pageHostingView(StocksView(list: list, commands: commands, search: { term in
            XCTAssertEqual(term, "sample")
            searched.fulfill()
            return []
        }))
        let panel = NSPanel(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 310),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        panel.orderFrontRegardless()
        defer { panel.contentView = nil; panel.close() }

        func searchField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == L("代码 / 名称 / 拼音") { return field }
            return view.subviews.lazy.compactMap(searchField).first
        }
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(condition())
        }
        try await waitFor { searchField(content) != nil }
        let field = try XCTUnwrap(searchField(content))
        panel.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("sample", replacementRange: editor.selectedRange())
        await fulfillment(of: [searched], timeout: 3)
        XCTAssertNil(list.lastUpdated)
        panel.setContentSize(NSSize(width: 175, height: 145))
        content.layoutSubtreeIfNeeded()
        try await waitFor { searchField(content) == nil }
        commands.requestRefresh()
        try await waitFor { list.lastUpdated != nil }
        let requests = await source.requests
        XCTAssertEqual(requests.count, 1)
        panel.setContentSize(NSSize(width: 300, height: 310))
        try await waitFor { searchField(content)?.stringValue == "sample" }
    }

    func testRapidRevealReusesSuccessfulQuoteWhileExplicitRefreshAndNewSymbolsFetch() async throws {
        let source = QuoteSource()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = StockWatchlist(defaults: defaults) { symbols in await source.load(symbols) }
        defer { list.setVisible(false) }
        list.setVisible(true)
        try await settled(list)
        for _ in 0..<12 { list.setVisible(false); list.setVisible(true) }
        try await settled(list)
        let afterReveals = await source.requests
        XCTAssertEqual(afterReveals.count, 1)

        list.refresh()
        try await settled(list)
        list.toggle(StockSymbol(id: "usAAPL", name: "Apple"))
        try await settled(list)
        let afterChanges = await source.requests
        XCTAssertEqual(afterChanges.count, 3)
        XCTAssertTrue(try XCTUnwrap(afterChanges.last).contains("usAAPL"))
    }

    func testClosingOneSurfaceDoesNotCancelAnotherVisibleSurface() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = StockWatchlist(defaults: defaults) { _ in
            try await Task.sleep(for: .milliseconds(100))
            return [StockSymbol.index.id: StockQuote(providerCode: "000001", price: "11", change: "1", percent: "1", asOf: "now")]
        }
        list.setVisible(true, owner: "panel")
        list.setVisible(true, owner: "management")
        list.setVisible(false, owner: "panel")
        XCTAssertTrue(list.loading)
        try await settled(list)
        XCTAssertEqual(list.quotes[StockSymbol.index.id]?.price, "11")
        list.setVisible(false, owner: "management")
        XCTAssertFalse(list.loading)
    }

    func testAddRemoveInsertAndMovePreserveOrderAndPersist() async throws {
        let source = QuoteSource()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = StockWatchlist(defaults: defaults) { symbols in await source.load(symbols) }
        defer { list.setVisible(false) }

        let apple = StockSymbol(id: "usAAPL", name: "Apple")
        list.add(apple)
        list.add(apple) // duplicate add is ignored
        XCTAssertEqual(list.symbols.filter { $0.id == "usAAPL" }.count, 1)
        try await settled(list)

        let targetIndex = 2
        let target = list.symbols[targetIndex]
        XCTAssertEqual(list.remove(target), targetIndex)
        XCTAssertFalse(list.symbols.contains(target))
        try await settled(list)

        list.insert(target, at: targetIndex)
        XCTAssertEqual(list.symbols[targetIndex], target)
        try await settled(list)

        let first = list.symbols[0]
        list.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(list.symbols[1], first)

        let reloaded = StockWatchlist(defaults: defaults) { symbols in await source.load(symbols) }
        XCTAssertEqual(reloaded.symbols, list.symbols)
    }

    func testStatusStartsIdleAndRecordsTheLastSuccessfulUpdate() async throws {
        let source = QuoteSource()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = StockWatchlist(defaults: defaults) { symbols in await source.load(symbols) }
        defer { list.setVisible(false) }
        XCTAssertEqual(list.status, .idle, "No delay note before the first load.")
        XCTAssertNil(list.lastUpdated)
        XCTAssertNil(list.updatedText)

        let before = Date()
        list.setVisible(true)
        try await settled(list)
        XCTAssertEqual(list.status, .partial, "Only the index came back for a multi-symbol request.")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(list.lastUpdated), before)
        XCTAssertNotNil(list.updatedText)
    }

    func testFailuresKeepLastQuotesAndTimestampOrReportLoadFailure() async throws {
        let gate = FailureGate()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = StockWatchlist(defaults: defaults) { symbols in try await gate.load(symbols) }
        defer { list.setVisible(false) }
        list.refresh()
        try await settled(list)
        XCTAssertEqual(list.status, .delayed)
        let stamp = try XCTUnwrap(list.lastUpdated)

        await gate.setFailing(true)
        list.refresh()
        try await settled(list)
        XCTAssertEqual(list.status, .refreshFailed)
        XCTAssertTrue(list.status.isFailure)
        XCTAssertFalse(list.quotes.isEmpty, "Last quotes stay on screen after a failed refresh.")
        XCTAssertEqual(list.lastUpdated, stamp)

        let fresh = StockWatchlist(defaults: defaults) { symbols in try await gate.load(symbols) }
        defer { fresh.setVisible(false) }
        fresh.refresh()
        try await settled(fresh)
        XCTAssertEqual(fresh.status, .loadFailed)
        XCTAssertNil(fresh.lastUpdated)
    }

    func testClockTextIsZeroPadded24Hour() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15, minute: 4, second: 5)))
        XCTAssertEqual(StockWatchlist.clockText(date, calendar: calendar), "15:04:05")
    }

    private func settled(_ list: StockWatchlist) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while list.loading, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(list.loading)
    }
}
