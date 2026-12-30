import CoreGraphics
import Foundation

public struct WindowSnapshot: Equatable, Sendable {
    public enum FoldingEdge: Equatable, Sendable { case top, bottom }
    public let id: UUID
    public internal(set) var frame: CGRect
    public let opacity: Double
    public internal(set) var isVisible, isLocked: Bool
    public internal(set) var isFolded = false
    public internal(set) var dockedEdge: ScreenEdge?
    // Docking temporarily takes precedence over the user's toolbar selection.
    enum Behavior: Sendable { case normal, hide, fold }
    var behavior: Behavior = .normal
    public var automaticHiding: Bool { dockedEdge != nil || behavior == .hide }
    public var automaticFolding: Bool { dockedEdge == nil && behavior == .fold }
    public internal(set) var foldingEdge: FoldingEdge = .top
    public var foldedFrame: CGRect { let h = min(28, frame.height); return CGRect(x: frame.minX, y: foldingEdge == .top ? frame.maxY - h : frame.minY, width: frame.width, height: h) }
    public var presentationFrame: CGRect { isFolded ? foldedFrame : frame }
}

private extension CGRect {
    var isValid: Bool { origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 }
    func containsInclusive(_ p: CGPoint) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
}

@MainActor
public final class WindowBehaviorController {
    public private(set) var snapshot: WindowSnapshot?
    private var previousPointer: CGPoint?, visibleFrame: CGRect?, screenFrame: CGRect?
    private struct GeometryChange {
        let id: UUID
        let dragOrigin: CGPoint?
        var dragTarget: CGRect?
    }
    private var geometry: GeometryChange?
    public init() {}
    private func resetInteraction() { geometry = nil; previousPointer = nil }

    public func updateVisibleFrame(_ frame: CGRect, screenFrame: CGRect? = nil) {
        let screen = screenFrame ?? frame
        guard frame.isValid, screen.isValid, visibleFrame != frame || self.screenFrame != screen else { return }
        let displayChanged = self.screenFrame != screen
        previousPointer = nil; visibleFrame = frame; self.screenFrame = screen
        if geometry == nil { fitDockedWindow(constrainSize: displayChanged) }
    }

    @discardableResult
    public func create(frame: CGRect, opacity: Double = 1) -> UUID {
        if let snapshot { return snapshot.id }
        resetInteraction(); let id = UUID()
        snapshot = WindowSnapshot(id: id, frame: frame, opacity: opacity, isVisible: true, isLocked: false); return id
    }

    public func setLocked(_ locked: Bool) {
        if locked && geometry != nil { resetInteraction(); fitDockedWindow() }
        snapshot?.isLocked = locked; if snapshot?.automaticFolding == true { previousPointer = nil }
        fitFoldingWindow(); if locked { snapshot?.isFolded = false }
    }

    public func updateFrame(_ frame: CGRect, for id: UUID) {
        guard let state = snapshot, state.id == id, state.frame != frame, frame.isValid else { return }
        var target = frame
        if geometry?.dragOrigin != nil {
            // Ignore tiling requests. Retain the original direction at a clamped corner.
            guard frame.size == state.frame.size else { return }
            geometry?.dragTarget = frame
            if let area = visibleFrame { target = ScreenEdge.constrained(frame, to: area) }
        }
        previousPointer = nil; snapshot?.frame = target
        if geometry == nil { fitDockedWindow(); fitFoldingWindow() }
    }

    public func beginGeometryChange(for id: UUID, dragging: Bool = false) {
        guard let state = snapshot, state.id == id, state.isVisible, !state.isLocked, geometry == nil else { return }
        geometry = GeometryChange(id: id, dragOrigin: dragging ? state.frame.origin : nil)
        previousPointer = nil; snapshot?.isFolded = false
    }

    public func endGeometryChange(pointer: CGPoint, for id: UUID, editing: Bool = false) {
        guard let state = snapshot, state.id == id, let gesture = geometry, gesture.id == id else { return }
        resetInteraction()
        if let area = visibleFrame, let target = gesture.dragTarget, target.origin != gesture.dragOrigin {
            snapshot?.dockedEdge = ScreenEdge.nearest(to: target, in: area)
            if snapshot?.dockedEdge != nil {
                fitDockedWindow()
                // Dropping with the pointer already against the edge is not a new touch.
                previousPointer = pointer
                snapshot?.isVisible = editing
                return
            }
        } else if let area = visibleFrame, let edge = state.dockedEdge {
            // Resizing can detach an edge, but must not dock or conceal a window.
            if edge.gap(from: state.frame, to: area) <= ScreenEdge.snapDistance {
                fitDockedWindow()
                return
            }
            snapshot?.dockedEdge = nil
        }
        guard let state = snapshot else { return }
        if state.automaticHiding { snapshot?.isVisible = state.frame.insetBy(dx: -12, dy: -12).containsInclusive(pointer) }
        else if state.automaticFolding { samplePointer(pointer, for: id, editing: editing) }
    }

    public func setAutomaticHiding(_ enabled: Bool, pointer: CGPoint) {
        if enabled { fitFoldingWindow() }; guard let state = snapshot else { return }
        previousPointer = nil; snapshot?.dockedEdge = nil
        if enabled || state.automaticHiding { snapshot?.behavior = enabled ? .hide : .normal }
        if enabled { snapshot?.isFolded = false; snapshot?.foldingEdge = .top }
        snapshot?.isVisible = !enabled || state.frame.insetBy(dx: -12, dy: -12).containsInclusive(pointer)
    }

    public func setAutomaticFolding(_ enabled: Bool, pointer: CGPoint) {
        if !enabled { fitFoldingWindow() }; guard let state = snapshot else { return }
        resetInteraction()
        if enabled { snapshot?.dockedEdge = nil; snapshot?.behavior = .fold }
        else if state.automaticFolding { snapshot?.behavior = .normal }
        if !state.automaticFolding { snapshot?.foldingEdge = .top }
        fitFoldingWindow(); let fitted = snapshot?.frame ?? state.frame
        snapshot?.isFolded = enabled && !state.isLocked && !fitted.insetBy(dx: -8, dy: -8).containsInclusive(pointer)
        if enabled { snapshot?.isVisible = true; previousPointer = pointer } else { snapshot?.foldingEdge = .top }
    }

    public func samplePointer(_ pointer: CGPoint, for id: UUID, editing: Bool = false) {
        guard snapshot?.id == id, geometry == nil else { return }; fitFoldingWindow(); guard let state = snapshot else { return }
        if let edge = state.dockedEdge, let screenFrame {
            defer { previousPointer = pointer }
            if editing && state.isVisible && !state.isLocked { return }
            let strip = edge.wakeStrip(for: state.frame, on: screenFrame)
            if state.isVisible {
                // Keep the path from the physical edge across the Dock or menu bar open.
                let hold = state.frame.union(strip).insetBy(dx: -8, dy: -8).intersection(screenFrame)
                snapshot?.isVisible = hold.containsInclusive(pointer)
            } else if strip.containsInclusive(pointer), previousPointer.map(strip.containsInclusive) != true {
                snapshot?.isVisible = true
            }
            return
        }
        if state.automaticFolding {
            guard state.isVisible, !state.isLocked else { return }; defer { previousPointer = pointer }
            if editing { snapshot?.isFolded = false; return }
            let hit = state.isFolded ? state.presentationFrame : state.frame.insetBy(dx: -8, dy: -8)
            let crossed = state.isFolded && state.frame.containsInclusive(pointer) && previousPointer.map { segmentIntersects(state.foldedFrame, from: $0, to: pointer) } == true
            snapshot?.isFolded = !hit.containsInclusive(pointer) && !crossed; return
        }
        guard state.automaticHiding else { return }; defer { previousPointer = pointer }
        if editing && state.isVisible && !state.isLocked { return }
        let outer = state.frame.insetBy(dx: -12, dy: -12), inner = state.frame.insetBy(dx: 12, dy: 12)
        // Only the strict interior is excluded from waking; edges and corners stay active.
        let insideInner = pointer.x > inner.minX && pointer.x < inner.maxX && pointer.y > inner.minY && pointer.y < inner.maxY
        let enteredFromOutside = previousPointer.map { !outer.containsInclusive($0) } ?? false
        snapshot?.isVisible = outer.containsInclusive(pointer) && (state.isVisible || !insideInner || enteredFromOutside)
    }

    public func hide() { resetInteraction(); snapshot?.isVisible = false; snapshot?.behavior = .normal; snapshot?.dockedEdge = nil; snapshot?.isFolded = false }
    public func recover() {
        fitFoldingWindow(); resetInteraction(); snapshot?.isVisible = true; snapshot?.isLocked = false
        snapshot?.behavior = .normal; snapshot?.dockedEdge = nil; snapshot?.isFolded = false; snapshot?.foldingEdge = .top
    }
    public func close() { resetInteraction(); snapshot = nil; visibleFrame = nil; screenFrame = nil }

    private func fitDockedWindow(constrainSize: Bool = false) {
        guard let state = snapshot, let edge = state.dockedEdge, let area = visibleFrame else { return }
        var frame = state.frame
        if constrainSize {
            frame.size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        }
        snapshot?.frame = edge.align(frame, in: area)
    }

    private func fitFoldingWindow() {
        guard let state = snapshot, state.automaticFolding, let screen = visibleFrame else { return }
        let bar = state.foldedFrame, w = min(state.frame.width, screen.width), h = min(state.frame.height, screen.height)
        let bh = min(28, h), x = min(max(bar.minX, screen.minX), screen.maxX - w), barY = min(max(bar.minY, screen.minY), screen.maxY - bh), down = barY + bh - h, up = barY
        let edge: WindowSnapshot.FoldingEdge = (state.foldingEdge == .bottom && up + h <= screen.maxY) ? .bottom
            : (down >= screen.minY ? .top : (up + h <= screen.maxY ? .bottom : (screen.maxY - barY >= barY + bh - screen.minY ? .bottom : .top)))
        let fitted = CGRect(x: x, y: min(max(edge == .bottom ? up : down, screen.minY), screen.maxY - h), width: w, height: h)
        if fitted != state.frame || edge != state.foldingEdge { previousPointer = nil }
        snapshot?.frame = fitted; snapshot?.foldingEdge = edge
    }

    private func segmentIntersects(_ rect: CGRect, from a: CGPoint, to b: CGPoint) -> Bool {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return false }; var lo: CGFloat = 0, hi: CGFloat = 1
        for (o, d, minB, maxB) in [(a.x, b.x - a.x, rect.minX, rect.maxX), (a.y, b.y - a.y, rect.minY, rect.maxY)] {
            if d == 0 { if o < minB || o > maxB { return false } }
            else { let t0 = (minB - o) / d, t1 = (maxB - o) / d; lo = max(lo, min(t0, t1)); hi = min(hi, max(t0, t1)); if lo > hi { return false } }
        }
        return true
    }
}

@MainActor
public final class WindowGroupController {
    public enum Emphasis: Equatable { case normal, highlighted, dimmed }
    public enum Command {
        case setLocked(Bool), hide, recover, close
        case automaticHiding(Bool, pointer: CGPoint), automaticFolding(Bool, pointer: CGPoint)
        case pointer(CGPoint, editing: Bool), frame(CGRect), visibleFrame(CGRect, screenFrame: CGRect? = nil)
        case beginDrag, beginGeometry, endGeometry(pointer: CGPoint, editing: Bool = false)
    }
    private var hoveredWindow: UUID?, controllers: [UUID: WindowBehaviorController] = [:], order: [UUID] = []
    public init() {}
    public var snapshots: [WindowSnapshot] { order.compactMap { controllers[$0]?.snapshot } }
    public func snapshot(for id: UUID) -> WindowSnapshot? { controllers[id]?.snapshot }
    public func hover(_ id: UUID?) { hoveredWindow = id.flatMap { snapshot(for: $0)?.isVisible == true ? $0 : nil } }
    public func endHover(_ id: UUID) { if hoveredWindow == id { hoveredWindow = nil } }
    public func emphasis(for id: UUID) -> Emphasis { hoveredWindow.map { id == $0 ? .highlighted : .dimmed } ?? .normal }

    @discardableResult
    public func create(frame: CGRect) -> UUID { let c = WindowBehaviorController(), id = c.create(frame: frame); controllers[id] = c; order.append(id); return id }

    public func send(_ command: Command, to id: UUID) {
        guard let c = controllers[id] else { return }
        switch command {
        case .setLocked(let v): c.setLocked(v)
        case .hide: c.hide()
        case .recover: c.recover()
        case .close: c.close(); controllers.removeValue(forKey: id); order.removeAll { $0 == id }
        case .automaticHiding(let v, let p): c.setAutomaticHiding(v, pointer: p)
        case .automaticFolding(let v, let p): c.setAutomaticFolding(v, pointer: p)
        case .pointer(let p, let e): c.samplePointer(p, for: id, editing: e)
        case .frame(let f): c.updateFrame(f, for: id)
        case .visibleFrame(let f, let screen): c.updateVisibleFrame(f, screenFrame: screen)
        case .beginDrag: c.beginGeometryChange(for: id, dragging: true)
        case .beginGeometry: c.beginGeometryChange(for: id)
        case .endGeometry(let p, let editing): c.endGeometryChange(pointer: p, for: id, editing: editing)
        }
        if let h = hoveredWindow, snapshot(for: h)?.isVisible != true { hoveredWindow = nil }
    }
}
