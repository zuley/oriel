import AppKit
import OrielCore
import XCTest

@MainActor
final class MiniWindowDockingTests: XCTestCase {
    private func waitForPanel(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                              until condition: () -> Bool) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func testDockSlideKeepsTheFrameContentAndFocusStableAcrossReversals() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let area = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let body = CGRect(x: area.minX, y: floor(area.midY) - 100, width: 212, height: 200)
        let frame = body.insetBy(dx: -4, dy: -4)
        let controller = WindowBehaviorController()
        let id = controller.create(frame: body.offsetBy(dx: 40, dy: 0))
        controller.updateVisibleFrame(area, screenFrame: screen.frame)
        let panel = MiniPanel(frame: frame, library: NovelLibrary(root: root, defaults: defaults),
            watchlist: StockWatchlist(defaults: defaults), preferences: AppPreferences(defaults: defaults),
            actions: .init(toggleLock: {}, unlock: {}, toggleAutomaticHiding: {}, hide: {}, close: {},
                           frameChanged: { _ in }, geometryInteractionChanged: { _ in }))
        defer { panel.dispose() }
        let priorKeyWindow = NSApp.keyWindow
        let chrome = try XCTUnwrap(panel.chrome)
        let layer = try XCTUnwrap(panel.contentView?.layer)
        let key = "oriel.screenEdgeSlide"
        func apply() throws { panel.apply(try XCTUnwrap(controller.snapshot)) }
        func sample(_ point: CGPoint) throws {
            controller.samplePointer(point, for: id)
            try apply()
        }
        try apply()
        controller.beginGeometryChange(for: id, dragging: true)
        controller.updateFrame(body, for: id)
        try apply()
        controller.endGeometryChange(pointer: CGPoint(x: body.midX, y: body.maxY - 14), for: id)
        try apply()
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canManageTabs)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let slide = try XCTUnwrap(layer.animation(forKey: key) as? CABasicAnimation)
            XCTAssertEqual((slide.toValue as? NSValue)?.caTransform3DValue.m41, -frame.width)
        }
        waitForPanel("Slide must order the panel out") { !panel.isVisible && layer.animation(forKey: key) == nil }
        let edge = CGPoint(x: screen.frame.minX, y: body.midY)
        try sample(edge)
        waitForPanel("Touching the edge must reveal the panel") { panel.isVisible && layer.animation(forKey: key) == nil }
        try sample(CGPoint(x: body.maxX + 40, y: body.midY))
        try sample(edge)
        waitForPanel("An interrupted hide must not order out the revealed panel") { panel.isVisible && layer.animation(forKey: key) == nil }
        XCTAssertEqual(panel.frame, frame)
        XCTAssertTrue(panel.chrome === chrome)
        XCTAssertTrue(panel.canManageTabs)
        XCTAssertTrue(NSApp.keyWindow === priorKeyWindow)
        try sample(CGPoint(x: body.maxX + 40, y: body.midY))
        controller.recover()
        try apply()
        XCTAssertNil(layer.animation(forKey: key))
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
    }

    private func makeSession(frame: CGRect) throws -> (MiniWindowSession, MiniPanel, URL, AppPreferences) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let preferences = AppPreferences(defaults: defaults)
        let session = MiniWindowSession(number: 1, frame: frame, group: WindowGroupController(),
            library: NovelLibrary(root: root.appending(path: "Books"), defaults: defaults),
            watchlist: StockWatchlist(defaults: defaults), preferences: preferences,
            notes: NotesWorkspace(root: root.appending(path: "Notes"), automaticSaving: false),
            noteIsOpenElsewhere: { _, _ in false }, focusNoteElsewhere: { _, _ in false },
            onStateChange: {}, onLabelChange: {}, onClose: { _ in })
        addTeardownBlock { @MainActor in
            session.dispose()
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? MiniPanel }.first { $0.currentState?.id == session.id })
        return (session, panel, root, preferences)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in panel: MiniPanel? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel?.windowNumber ?? 0, context: nil,
            eventNumber: 1, clickCount: type == .leftMouseDown ? 1 : 0, pressure: 0))
    }

    private func movePointer(to point: CGPoint) throws {
        // Dispatch only within this test process, without moving the hardware pointer.
        NSApp.sendEvent(try mouseEvent(.mouseMoved, at: point))
    }

    func testApplyingDefaultsKeepsWindowBehaviorAndVisibility() throws {
        _ = NSApplication.shared
        let area = try XCTUnwrap(NSScreen.main).visibleFrame
        let (session, panel, _, preferences) = try makeSession(frame: CGRect(x: area.midX, y: area.midY, width: 240, height: 180))
        session.setAppearsOnAllSpaces(true)
        session.setAutomaticFolding(true)
        session.setLocked(true)
        preferences.backgroundOpacity = 0.35
        session.applyDefaults()
        XCTAssertEqual(session.snapshot?.automaticFolding, true)
        XCTAssertEqual(session.snapshot?.isLocked, true)
        XCTAssertTrue(session.appearsOnAllSpaces)
        XCTAssertEqual(panel.chrome.windowButton.restingOpacity, OrielPalette.effectiveOpacity(0.35))

        session.setAutomaticHiding(true)
        let visible = session.snapshot?.isVisible
        session.applyDefaults()
        XCTAssertEqual(session.snapshot?.automaticHiding, true)
        XCTAssertEqual(session.snapshot?.isVisible, visible)
        session.hide()
        preferences.width = 315
        session.applyDefaults()
        XCTAssertEqual(session.snapshot?.isVisible, false)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(session.snapshot?.isLocked, true)
        XCTAssertEqual(session.snapshot?.frame.width, preferences.width - 8)
    }

    func testLockRecoveryTracksEffectiveToolbarOpacity() throws {
        _ = NSApplication.shared
        let area = try XCTUnwrap(NSScreen.main).visibleFrame
        let (session, panel, _, preferences) = try makeSession(frame: CGRect(x: area.midX, y: area.midY, width: 240, height: 180))
        session.setEmphasis(.highlighted)
        session.setLocked(true)
        let unlock = try XCTUnwrap(panel.childWindows?.compactMap { $0.contentView as? ChromeButton }.first)
        XCTAssertGreaterThanOrEqual(unlock.restingOpacity, 0.9)
        XCTAssertEqual(unlock.restingOpacity, panel.chrome.windowButton.restingOpacity)
        session.setEmphasis(.normal)
        preferences.backgroundOpacity = 0.2
        session.applyDefaults()
        XCTAssertEqual(unlock.restingOpacity, OrielPalette.effectiveOpacity(0.2))
        XCTAssertEqual(unlock.restingOpacity, panel.chrome.windowButton.restingOpacity)
    }

    private func drag(_ panel: MiniPanel, to origin: CGPoint, beforeRelease: () -> Void = {}) throws {
        let title = CGPoint(x: panel.frame.width / 2, y: panel.frame.height - 18)
        panel.chrome.mouseDown(with: try mouseEvent(.leftMouseDown, at: title, in: panel))
        XCTAssertEqual(panel.geometryInteraction, .dragging)
        let pointer = CGPoint(x: origin.x + title.x, y: origin.y + title.y)
        panel.chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: panel.convertPoint(fromScreen: pointer), in: panel))
        beforeRelease()
        panel.chrome.mouseUp(with: try mouseEvent(.leftMouseUp, at: panel.convertPoint(fromScreen: pointer), in: panel))
        XCTAssertNil(panel.geometryInteraction)
    }

    func testDraggingTheTitleStopsAtEachEdgeWhileTheMouseIsStillDown() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let area = screen.visibleFrame
        let start = CGRect(x: floor(area.midX) - 140, y: floor(area.midY) - 180, width: 280, height: 360)
        let (session, panel, _, _) = try makeSession(frame: start)
        panel.contentView?.layoutSubtreeIfNeeded()
        let title = CGPoint(x: start.midX, y: start.maxY - 18)
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            panel.sendEvent(try mouseEvent(type, at: panel.convertPoint(fromScreen: point), in: panel))
        }
        try send(.leftMouseDown, title)
        XCTAssertEqual(panel.geometryInteraction, .dragging)
        for (point, origin) in [
            (CGPoint(x: area.minX + 10, y: title.y), CGPoint(x: area.minX, y: start.minY)),
            (CGPoint(x: area.minX + 1, y: title.y - 25), CGPoint(x: area.minX, y: start.minY - 25)),
            (CGPoint(x: area.maxX - 1, y: title.y), CGPoint(x: area.maxX - start.width, y: start.minY)),
            (CGPoint(x: title.x, y: area.maxY - 1), CGPoint(x: start.minX, y: area.maxY - start.height)),
            (CGPoint(x: title.x, y: area.minY + 1), CGPoint(x: start.minX, y: area.minY)),
            (CGPoint(x: area.minX + 1, y: area.minY + 1), area.origin),
            (title, start.origin)
        ] {
            try send(.leftMouseDragged, point)
            let expected = CGRect(origin: origin, size: start.size)
            XCTAssertEqual(panel.frame, expected)
            XCTAssertEqual(session.snapshot?.frame, expected.insetBy(dx: 4, dy: 4))
            XCTAssertTrue(panel.isVisible)
            XCTAssertNil(session.snapshot?.dockedEdge)
            XCTAssertEqual(panel.geometryInteraction, .dragging)
        }
        try send(.leftMouseUp, title)
        XCTAssertNil(panel.geometryInteraction)
        XCTAssertEqual(panel.frame, start)
        XCTAssertNil(session.snapshot?.dockedEdge)

        let bottom = CGPoint(x: title.x, y: area.minY + 1)
        try send(.leftMouseDown, title)
        try send(.leftMouseDragged, bottom)
        XCTAssertEqual(panel.frame.minY, area.minY)
        XCTAssertEqual(session.snapshot?.isVisible, true)
        try send(.leftMouseUp, bottom)
        XCTAssertEqual(session.snapshot?.dockedEdge, .bottom)
        XCTAssertEqual(session.snapshot?.isVisible, false)
        XCTAssertEqual(panel.frame.size, start.size)
    }

    func testDockRejectsTilingBeforeAndAfterReleaseButAllowsUserResizing() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let area = screen.visibleFrame
        let start = CGRect(x: floor(area.midX) - 173, y: floor(area.midY) - 120, width: 347, height: 241)
        let (session, panel, _, preferences) = try makeSession(frame: start)
        let drop = CGRect(x: area.maxX - start.width - 4, y: start.minY, width: start.width, height: start.height)
        let aligned = drop.offsetBy(dx: 4, dy: 0)
        try drag(panel, to: drop.origin) {
            // A tiler can write AXPosition and AXSize separately, in that order.
            panel.setAccessibilityFrame(CGRect(x: area.minX, y: area.maxY - start.height, width: start.width, height: start.height))
            panel.setAccessibilityFrame(area)
            panel.setFrame(area, display: true)
            panel.setFrameOrigin(CGPoint(x: area.minX - 100, y: start.minY))
            XCTAssertEqual(panel.frame, drop)
            XCTAssertEqual(panel.chrome.bounds.size, start.insetBy(dx: 4, dy: 4).size)
        }
        XCTAssertEqual(session.snapshot?.dockedEdge, .right)
        XCTAssertEqual(session.snapshot?.isVisible, false)
        panel.setFrame(area, display: true)
        XCTAssertEqual(panel.frame, aligned)
        waitForPanel("Docked panel should order out") { !panel.isVisible }

        panel.setFrameOrigin(area.origin)
        panel.setContentSize(CGSize(width: area.width / 2, height: area.height))
        XCTAssertEqual(panel.frame, aligned)
        XCTAssertEqual(session.snapshot?.frame, aligned.insetBy(dx: 4, dy: 4))
        try movePointer(to: CGPoint(x: screen.frame.maxX - 1, y: aligned.midY))
        XCTAssertTrue(panel.isVisible)
        panel.setFrame(area, display: true)
        XCTAssertEqual(panel.frame, aligned)
        XCTAssertEqual(panel.chrome.bounds.size, start.insetBy(dx: 4, dy: 4).size)

        let handle = CGPoint(x: 2, y: start.height / 2)
        panel.startEdgeResize(try mouseEvent(.leftMouseDown, at: handle, in: panel))
        panel.dragEdge(.left, event: try mouseEvent(.leftMouseDragged, at: CGPoint(x: -38, y: handle.y), in: panel))
        panel.endEdgeResize()
        XCTAssertEqual(panel.frame.width, start.width + 40)
        XCTAssertEqual(panel.frame.maxX, area.maxX)
        XCTAssertEqual(session.snapshot?.dockedEdge, .right)

        try drag(panel, to: start.origin)
        XCTAssertNil(session.snapshot?.dockedEdge)
        XCTAssertEqual(panel.frame.size, CGSize(width: start.width + 40, height: start.height))
        try drag(panel, to: CGPoint(x: area.minX, y: start.minY))
        XCTAssertEqual(panel.frame.size, CGSize(width: start.width + 40, height: start.height))
        session.applyDefaults()
        XCTAssertEqual(panel.frame.size, CGSize(width: preferences.width, height: preferences.height))
        XCTAssertEqual(session.snapshot?.dockedEdge, .left)
    }

    func testDroppingFocusedNoteSavesAndConcealsButPreservesActiveComposition() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let area = screen.visibleFrame
        let base = CGRect(x: floor(area.midX) - 140, y: floor(area.midY) - 140, width: 280, height: 280)
        let left = CGPoint(x: area.minX + 4, y: base.minY)
        let (session, panel, root, _) = try makeSession(frame: base)
        panel.openPage(.notes)
        panel.contentView?.layoutSubtreeIfNeeded()
        let note = try XCTUnwrap((panel.selected.current as? NotesPage)?.session.document)
        let editor = try XCTUnwrap(note.editorView?.documentView as? NotesTextView)
        panel.makeFirstResponder(editor)
        waitForPanel("Note editor should have input focus") { panel.hasEditingFocus }
        let selection = NSRange(location: NSNotFound, length: 0)
        editor.insertText("已输入", replacementRange: selection)
        try drag(panel, to: left)
        XCTAssertEqual(session.snapshot?.dockedEdge, .left)
        XCTAssertEqual(session.snapshot?.isVisible, false)
        XCTAssertEqual(session.menuTitle, L("%@ · 已隐藏", session.name))
        XCTAssertEqual(NotesWorkspace(root: root.appending(path: "Notes")).list().first?.text, "已输入")

        try movePointer(to: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
        XCTAssertEqual(session.snapshot?.isVisible, false)
        try movePointer(to: CGPoint(x: screen.frame.minX, y: panel.frame.midY))
        XCTAssertEqual(session.snapshot?.isVisible, true)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(editor === note.editorView?.documentView)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(editor)
        editor.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
        try drag(panel, to: base.origin)
        XCTAssertNil(session.snapshot?.dockedEdge)
        try drag(panel, to: left)
        XCTAssertEqual(session.snapshot?.dockedEdge, .left)
        XCTAssertEqual(session.snapshot?.isVisible, true)
        XCTAssertTrue(editor.hasMarkedText())
    }
}
