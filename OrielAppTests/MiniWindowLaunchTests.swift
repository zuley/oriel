import AppKit
import XCTest

@MainActor
final class MiniWindowLaunchTests: XCTestCase {
    func testLaunchOnlyShowsOneMiniWindowAndReopenPreservesIt() throws {
        _ = NSApplication.shared
        let model = AppModel.shared
        defer { model.windows.forEach { $0.dispose() } }
        let prior = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))

        model.openMiniWindow()
        let session = try XCTUnwrap(model.windows.first)
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? MiniPanel }.first { $0.currentState?.id == session.id })
        let screen = try XCTUnwrap(panel.screen)
        let frame = panel.frame
        XCTAssertEqual(NSApp.windows.filter { $0.isVisible && !prior.contains(ObjectIdentifier($0)) }, [panel])
        XCTAssertTrue(screen.visibleFrame.contains(frame))
        XCTAssertEqual(frame.width, min(model.preferences.width, screen.visibleFrame.width))
        XCTAssertEqual(frame.height, min(model.preferences.height, screen.visibleFrame.height))

        session.rename("阅读")
        model.openMiniWindow()
        XCTAssertEqual(model.windows.map(\.id), [session.id])
        XCTAssertEqual(panel.frame, frame)
        session.hide()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(session.menuTitle, L("%@ · 已隐藏", "阅读"))
        model.openMiniWindow()
        XCTAssertEqual(model.windows.map(\.id), [session.id])
        XCTAssertEqual(session.menuTitle, "阅读")
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.frame, frame)

        session.close()
        XCTAssertTrue(model.windows.isEmpty)
        model.openMiniWindow()
        XCTAssertEqual(model.windows.count, 1)
        XCTAssertNotEqual(model.windows.first?.id, session.id)
        XCTAssertEqual(model.windows.first?.snapshot?.isVisible, true)
    }

    func testExplicitNewWindowStillWorksAndReopenPrefersAVisibleWindow() throws {
        _ = NSApplication.shared
        let model = AppModel.shared
        defer { model.windows.forEach { $0.dispose() } }
        model.openMiniWindow()
        let first = try XCTUnwrap(model.windows.first)
        model.create()
        let second = try XCTUnwrap(model.windows.last)
        XCTAssertNotEqual(first.id, second.id)
        second.hide()
        model.openMiniWindow()
        XCTAssertEqual(model.windows.map(\.id), [first.id, second.id])
        XCTAssertEqual(first.snapshot?.isVisible, true)
        XCTAssertEqual(second.snapshot?.isVisible, false)
    }

    func testSettingsCannotRestoreOnLaunchAndClosingThemLeavesMiniWindowAlone() throws {
        _ = NSApplication.shared
        let model = AppModel.shared
        defer { model.windows.forEach { $0.dispose() } }
        model.openMiniWindow()
        let session = try XCTUnwrap(model.windows.first)
        let settings = AppSettingsWindow(model: model)
        let window = try XCTUnwrap(settings.window)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isRestorable)
        XCTAssertEqual(window.title, "Oriel · " + L("设置"))
        window.orderFrontRegardless()
        XCTAssertTrue(window.isVisible)
        window.close()
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(model.windows.map(\.id), [session.id])
        XCTAssertEqual(session.snapshot?.isVisible, true)
    }

    func testOnlyTrackingWindowListSamplesResources() throws {
        _ = NSApplication.shared
        let model = AppModel.shared
        defer { model.windows.forEach { $0.dispose() } }
        model.openMiniWindow()
        let id = try XCTUnwrap(model.windows.first?.id)
        let menu = NSMenu()
        let center = NotificationCenter.default
        center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        XCTAssertFalse(ResourceSampler.shared.isRunning)
        XCTAssertTrue(ResourceSampler.shared.windows.isEmpty)
        // SwiftUI can supply the menu items after tracking has already started.
        menu.addItem(withTitle: L("新建小窗"), action: nil, keyEquivalent: "")
        let deadline = Date().addingTimeInterval(1)
        while !ResourceSampler.shared.isRunning && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNotNil(ResourceSampler.shared.windows[id])
        let submenu = NSMenu()
        center.post(name: NSMenu.didBeginTrackingNotification, object: submenu)
        center.post(name: NSMenu.didEndTrackingNotification, object: submenu)
        XCTAssertTrue(ResourceSampler.shared.isRunning)
        center.post(name: NSMenu.didEndTrackingNotification, object: menu)
        XCTAssertFalse(ResourceSampler.shared.isRunning)
        XCTAssertTrue(ResourceSampler.shared.windows.isEmpty)
    }
}
