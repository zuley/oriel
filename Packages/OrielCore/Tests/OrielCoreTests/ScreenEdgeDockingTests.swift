import XCTest
import OrielCore

@MainActor
final class ScreenEdgeDockingTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)
    private let area = CGRect(x: 4, y: 64, width: 1192, height: 802)
    private let start = CGRect(x: 400, y: 200, width: 280, height: 360)
    private let left = CGRect(x: 12, y: 200, width: 280, height: 360)
    private let touch = CGPoint(x: 1, y: 380)

    private func makeWindow() -> (WindowBehaviorController, UUID) {
        let c = WindowBehaviorController()
        c.updateVisibleFrame(area, screenFrame: screen)
        return (c, c.create(frame: start, opacity: 0.75))
    }

    private func drag(_ c: WindowBehaviorController, _ id: UUID, to frame: CGRect, release: CGPoint? = nil, editing: Bool = false) {
        c.beginGeometryChange(for: id, dragging: true)
        c.updateFrame(frame, for: id)
        c.endGeometryChange(pointer: release ?? CGPoint(x: frame.midX, y: frame.maxY - 14), for: id, editing: editing)
    }

    func testAllFourEdgesConcealOnDropAndOnlyTheCorrespondingScreenSegmentWakes() throws {
        let cases: [(ScreenEdge, CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (.left,   CGPoint(x: 12, y: 200),  CGPoint(x: 4, y: 200),   CGPoint(x: 0, y: 199),    CGPoint(x: 0, y: 380)),
            (.right,  CGPoint(x: 974, y: 200), CGPoint(x: 916, y: 200), CGPoint(x: 1199, y: 561), CGPoint(x: 1199, y: 380)),
            (.top,    CGPoint(x: 300, y: 501), CGPoint(x: 300, y: 506), CGPoint(x: 299, y: 900),  CGPoint(x: 440, y: 900)),
            (.bottom, CGPoint(x: 300, y: 20),  CGPoint(x: 300, y: 64),  CGPoint(x: 581, y: 1),    CGPoint(x: 440, y: 1))
        ]
        for (edge, drop, aligned, miss, hit) in cases {
            let (c, id) = makeWindow()
            drag(c, id, to: CGRect(origin: drop, size: start.size))
            let hidden = try XCTUnwrap(c.snapshot)
            XCTAssertEqual(hidden.dockedEdge, edge)
            XCTAssertEqual(hidden.frame, CGRect(origin: aligned, size: start.size))
            XCTAssertTrue(hidden.automaticHiding)
            XCTAssertFalse(hidden.isVisible)
            let center = CGPoint(x: hidden.frame.midX, y: hidden.frame.midY)
            for point in [miss, center, aligned, CGPoint(x: hidden.frame.maxX, y: hidden.frame.maxY)] {
                c.samplePointer(point, for: id)
                XCTAssertEqual(c.snapshot, hidden, "Unexpected reveal on \(edge) at \(point)")
            }
            for _ in 0..<3 {
                c.samplePointer(hit, for: id)
                XCTAssertEqual(c.snapshot?.isVisible, true)
                c.samplePointer(center, for: id)
                XCTAssertEqual(c.snapshot?.presentationFrame, hidden.frame)
                XCTAssertEqual(c.snapshot?.isVisible, true)
                c.samplePointer(miss, for: id, editing: true)
                XCTAssertEqual(c.snapshot?.isVisible, true)
                c.samplePointer(CGPoint(x: 900, y: 850), for: id)
                XCTAssertEqual(c.snapshot, hidden)
            }
        }
    }

    func testReleaseAlreadyAtEdgeRequiresExitAndRetouch() {
        let (c, id) = makeWindow()
        drag(c, id, to: left, release: touch)
        for point in [touch, CGPoint(x: 0, y: 400), CGPoint(x: 2, y: 560), CGPoint(x: 3, y: 400)] {
            c.samplePointer(point, for: id)
            XCTAssertEqual(c.snapshot?.isVisible, false)
        }
        c.samplePointer(CGPoint(x: 2, y: 400), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, true)
    }

    func testTitleDragStopsAtTheUsableBoundaryBeforeReleaseAndCanMoveBackInside() {
        let (c, id) = makeWindow()
        c.beginGeometryChange(for: id, dragging: true)
        for (proposed, expected) in [
            (CGPoint(x: -180, y: 200), CGPoint(x: 4, y: 200)),
            (CGPoint(x: -200, y: 300), CGPoint(x: 4, y: 300)),
            (CGPoint(x: 1050, y: 200), CGPoint(x: 916, y: 200)),
            (CGPoint(x: 400, y: 800), CGPoint(x: 400, y: 506)),
            (CGPoint(x: 400, y: -350), CGPoint(x: 400, y: 64)),
            (CGPoint(x: -120, y: 730), CGPoint(x: 4, y: 506)),
            (CGPoint(x: 1120, y: -220), CGPoint(x: 916, y: 64)),
            (left.origin, left.origin),
            (start.origin, start.origin)
        ] {
            c.updateFrame(CGRect(origin: proposed, size: start.size), for: id)
            XCTAssertEqual(c.snapshot?.frame, CGRect(origin: expected, size: start.size))
            XCTAssertEqual(c.snapshot?.isVisible, true)
            XCTAssertNil(c.snapshot?.dockedEdge)
        }
        c.endGeometryChange(pointer: CGPoint(x: start.midX, y: start.maxY - 14), for: id)
        XCTAssertEqual(c.snapshot?.frame, start)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        XCTAssertNil(c.snapshot?.dockedEdge)
    }

    func testClampingBothAxesPreservesTheDragDirectionAtACorner() {
        let (c, id) = makeWindow()
        c.beginGeometryChange(for: id, dragging: true)
        c.updateFrame(CGRect(x: -12, y: 580, width: start.width, height: start.height), for: id)
        let corner = CGRect(x: area.minX, y: area.maxY - start.height, width: start.width, height: start.height)
        XCTAssertEqual(c.snapshot?.frame, corner)
        c.updateFrame(corner, for: id) // Final native frame notification.
        c.endGeometryChange(pointer: CGPoint(x: 90, y: screen.maxY), for: id)
        XCTAssertEqual(c.snapshot?.dockedEdge, .top)
        XCTAssertEqual(c.snapshot?.isVisible, false)
    }

    func testTilingFramesDuringTitleDragCannotReplaceTheLastMoveOrManualSize() {
        let (c, id) = makeWindow()
        let resized = CGRect(x: 400, y: 200, width: 339, height: 233)
        c.beginGeometryChange(for: id)
        c.updateFrame(resized, for: id)
        c.endGeometryChange(pointer: resized.origin, for: id)

        let drop = CGRect(x: area.maxX - resized.width - 3, y: 200, width: resized.width, height: resized.height)
        c.beginGeometryChange(for: id, dragging: true)
        c.updateFrame(drop, for: id)
        c.updateFrame(area, for: id)
        c.updateFrame(CGRect(origin: area.origin, size: CGSize(width: area.width / 2, height: area.height)), for: id)
        XCTAssertEqual(c.snapshot?.frame, drop)
        c.endGeometryChange(pointer: CGPoint(x: drop.midX, y: drop.maxY - 14), for: id)
        XCTAssertEqual(c.snapshot?.dockedEdge, .right)
        XCTAssertEqual(c.snapshot?.frame, drop.offsetBy(dx: 3, dy: 0))
        c.samplePointer(CGPoint(x: screen.maxX, y: drop.midY), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        XCTAssertEqual(c.snapshot?.presentationFrame.size, resized.size)
        drag(c, id, to: resized)
        XCTAssertEqual(c.snapshot?.frame, resized)
    }

    func testAligningToTheEdgeDoesNotShrinkAnOversizedWindow() {
        let c = WindowBehaviorController()
        let tall = CGRect(x: 300, y: area.minY, width: 240, height: area.height + 10)
        let id = c.create(frame: tall)
        c.updateVisibleFrame(area, screenFrame: screen)
        drag(c, id, to: tall.offsetBy(dx: -340, dy: 0))
        XCTAssertEqual(c.snapshot?.dockedEdge, .left)
        XCTAssertEqual(c.snapshot?.frame.size, tall.size)
        XCTAssertEqual(c.snapshot?.frame.maxY, area.maxY)
        c.samplePointer(touch, for: id)
        XCTAssertEqual(c.snapshot?.presentationFrame.size, tall.size)
    }

    func testMenuBarAndDockAreOnlyBridgesAfterReveal() {
        for (y, edge, gap) in [(506.0, 899.0, 884.0), (64.0, 1.0, 32.0)] {
            let (c, id) = makeWindow()
            drag(c, id, to: CGRect(x: 300, y: y, width: 280, height: 360))
            c.samplePointer(CGPoint(x: 440, y: gap), for: id)
            XCTAssertEqual(c.snapshot?.isVisible, false)
            for position in [edge, gap, y + 180] {
                c.samplePointer(CGPoint(x: 440, y: position), for: id)
                XCTAssertEqual(c.snapshot?.isVisible, true)
            }
        }
    }

    func testCreationTitleClicksResizesAndOrdinaryMovesDoNotDock() {
        let (c, id) = makeWindow()
        c.updateFrame(left, for: id)
        drag(c, id, to: left)
        XCTAssertNil(c.snapshot?.dockedEdge)
        c.beginGeometryChange(for: id)
        let resized = CGRect(x: 4, y: 200, width: 288, height: 360)
        c.updateFrame(resized, for: id)
        c.endGeometryChange(pointer: touch, for: id)
        XCTAssertNil(c.snapshot?.dockedEdge)
        c.beginGeometryChange(for: id, dragging: true)
        c.updateFrame(resized.offsetBy(dx: 8, dy: 0), for: id)
        c.samplePointer(.zero, for: id)
        XCTAssertNil(c.snapshot?.dockedEdge)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        c.updateFrame(resized.offsetBy(dx: 8.5, dy: 0), for: id)
        c.endGeometryChange(pointer: .zero, for: id)
        XCTAssertNil(c.snapshot?.dockedEdge)
        XCTAssertEqual(c.snapshot?.frame, resized.offsetBy(dx: 8.5, dy: 0))
        XCTAssertEqual(c.snapshot?.isVisible, true)
    }

    func testDraggingBackOutRestoresThePriorModeAndForgetsTheOldEdge() {
        for mode in ["normal", "fold", "hide"] {
            let (c, id) = makeWindow()
            let inside = CGPoint(x: 500, y: 350)
            if mode == "fold" { c.setAutomaticFolding(true, pointer: inside) }
            if mode == "hide" { c.setAutomaticHiding(true, pointer: inside) }
            let before = c.snapshot
            drag(c, id, to: left)
            XCTAssertEqual(c.snapshot?.automaticFolding, false)
            c.samplePointer(touch, for: id)
            drag(c, id, to: start)
            XCTAssertEqual(c.snapshot, before)
            c.samplePointer(touch, for: id)
            XCTAssertEqual(c.snapshot?.isVisible, mode != "hide")
            XCTAssertEqual(c.snapshot?.isFolded, mode == "fold")
        }
    }

    func testPullingTheAttachedSideInOrSwitchingModesDetachesTheWindow() {
        let (c, id) = makeWindow()
        drag(c, id, to: left)
        c.samplePointer(touch, for: id)
        c.beginGeometryChange(for: id)
        let resized = CGRect(x: 44, y: 200, width: 240, height: 360)
        c.updateFrame(resized, for: id)
        c.endGeometryChange(pointer: CGPoint(x: 44, y: 380), for: id)
        XCTAssertNil(c.snapshot?.dockedEdge)
        XCTAssertEqual(c.snapshot?.frame, resized)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        drag(c, id, to: CGRect(origin: left.origin, size: resized.size))
        XCTAssertEqual(c.snapshot?.dockedEdge, .left)
        c.setAutomaticFolding(true, pointer: .zero)
        XCTAssertNil(c.snapshot?.dockedEdge)
        XCTAssertEqual(c.snapshot?.isFolded, true)
        XCTAssertEqual(c.snapshot?.automaticHiding, false)
    }

    func testEditingLockResizeAndRedockingUseTheLatestSegment() {
        let (c, id) = makeWindow()
        drag(c, id, to: left, editing: true)
        c.samplePointer(.zero, for: id, editing: true)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        c.setLocked(true)
        c.samplePointer(.zero, for: id, editing: true)
        XCTAssertEqual(c.snapshot?.isVisible, false)
        c.samplePointer(touch, for: id)
        XCTAssertEqual(c.snapshot?.isLocked, true)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        c.setLocked(false)
        c.beginGeometryChange(for: id)
        c.updateFrame(CGRect(x: 4, y: 410, width: 150, height: 150), for: id)
        c.endGeometryChange(pointer: CGPoint(x: 154, y: 410), for: id)
        XCTAssertEqual(c.snapshot?.dockedEdge, .left)
        XCTAssertEqual(c.snapshot?.isVisible, true)
        c.samplePointer(touch, for: id)
        XCTAssertEqual(c.snapshot?.isVisible, false)
        c.samplePointer(CGPoint(x: 1, y: 500), for: id)
        drag(c, id, to: CGRect(x: 1080, y: 410, width: 150, height: 150))
        XCTAssertEqual(c.snapshot?.dockedEdge, .right)
        c.samplePointer(CGPoint(x: 1, y: 500), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, false)
        c.samplePointer(CGPoint(x: 1199, y: 500), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, true)
    }

    func testCornerOnNegativeDisplayAndScreenRemovalRefitWithoutStaleWake() {
        let (c, id) = makeWindow()
        c.beginGeometryChange(for: id, dragging: true)
        c.updateFrame(left.offsetBy(dx: -100, dy: 0), for: id)
        XCTAssertEqual(c.snapshot?.frame.minX, area.minX)
        c.updateVisibleFrame(CGRect(x: -1196, y: -96, width: 1192, height: 862),
                             screenFrame: CGRect(x: -1200, y: -100, width: 1200, height: 900))
        c.updateFrame(CGRect(x: -150, y: 200, width: 280, height: 360), for: id)
        XCTAssertEqual(c.snapshot?.frame, CGRect(x: -284, y: 200, width: 280, height: 360))
        c.updateFrame(CGRect(x: -1270, y: 410, width: 280, height: 360), for: id)
        XCTAssertEqual(c.snapshot?.frame, CGRect(x: -1196, y: 406, width: 280, height: 360))
        XCTAssertNil(c.snapshot?.dockedEdge)
        c.endGeometryChange(pointer: CGPoint(x: -1130, y: 756), for: id)
        XCTAssertEqual(c.snapshot?.dockedEdge, .left)
        XCTAssertEqual(c.snapshot?.frame, CGRect(x: -1196, y: 406, width: 280, height: 360))
        c.updateVisibleFrame(CGRect(x: 4, y: 4, width: 220, height: 180),
                             screenFrame: CGRect(x: 0, y: 0, width: 228, height: 212))
        XCTAssertEqual(c.snapshot?.frame, CGRect(x: 4, y: 4, width: 220, height: 180))
        c.samplePointer(CGPoint(x: -1199, y: 500), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, false)
        c.samplePointer(CGPoint(x: 0, y: 100), for: id)
        XCTAssertEqual(c.snapshot?.isVisible, true)
    }

    func testManualCommandsCancelDockingAndLateEventsStayIsolated() {
        let group = WindowGroupController()
        let a = group.create(frame: start), b = group.create(frame: start)
        let other = group.snapshot(for: b)
        group.send(.visibleFrame(area, screenFrame: screen), to: a)
        for command in [WindowGroupController.Command.recover, .automaticHiding(false, pointer: .zero), .hide, .close] {
            group.send(.recover, to: a)
            group.send(.frame(start), to: a)
            group.send(.beginDrag, to: a)
            group.send(.frame(left), to: a)
            group.send(.endGeometry(pointer: .zero), to: a)
            XCTAssertEqual(group.snapshot(for: a)?.dockedEdge, .left)
            group.send(command, to: a)
            let after = group.snapshot(for: a)
            XCTAssertNil(after?.dockedEdge)
            group.send(.pointer(touch, editing: false), to: a)
            group.send(.pointer(.zero, editing: false), to: a)
            group.send(.endGeometry(pointer: .zero), to: a)
            XCTAssertEqual(group.snapshot(for: a), after)
            XCTAssertEqual(group.snapshot(for: b), other)
        }
    }
}
