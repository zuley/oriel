import CoreGraphics
import Foundation

public struct WindowSnapshot: Equatable, Sendable {
    public enum FoldingEdge: Equatable, Sendable { case top, bottom }
    public let id: UUID
    public internal(set) var frame: CGRect
    public let opacity: Double
    public internal(set) var isVisible, isLocked, automaticHiding: Bool
    public internal(set) var automaticFolding = false, isFolded = false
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
    private var previousPointer: CGPoint?, geometryWindowID: UUID?, visibleFrame: CGRect?
    public init() {}
    private func resetInteraction() { geometryWindowID = nil; previousPointer = nil }

    public func updateVisibleFrame(_ frame: CGRect) { guard frame.isValid else { return }; if visibleFrame != frame { previousPointer = nil }; visibleFrame = frame }

    @discardableResult
    public func create(frame: CGRect, opacity: Double = 1) -> UUID {
        if let snapshot { return snapshot.id }
        resetInteraction(); let id = UUID()
        snapshot = WindowSnapshot(id: id, frame: frame, opacity: opacity, isVisible: true, isLocked: false, automaticHiding: false); return id
    }

    public func setLocked(_ locked: Bool) {
        if locked && geometryWindowID != nil { resetInteraction() }
        snapshot?.isLocked = locked; if snapshot?.automaticFolding == true { previousPointer = nil }
        fitFoldingWindow(); if locked { snapshot?.isFolded = false }
    }

    public func updateFrame(_ frame: CGRect, for id: UUID) {
        guard let state = snapshot, state.id == id, state.frame != frame, frame.isValid else { return }
        previousPointer = nil; snapshot?.frame = frame; if geometryWindowID == nil { fitFoldingWindow() }
    }

    public func beginGeometryChange(for id: UUID) {
        guard let state = snapshot, state.id == id, state.isVisible, !state.isLocked else { return }
        geometryWindowID = id; previousPointer = nil; snapshot?.isFolded = false
    }

    public func endGeometryChange(pointer: CGPoint, for id: UUID) {
        guard let state = snapshot, state.id == id, geometryWindowID == id else { return }
        resetInteraction()
        if state.automaticHiding { snapshot?.isVisible = state.frame.insetBy(dx: -12, dy: -12).containsInclusive(pointer) }
        else if state.automaticFolding { samplePointer(pointer, for: id) }
    }

    public func setAutomaticHiding(_ enabled: Bool, pointer: CGPoint) {
        if enabled { fitFoldingWindow() }; guard let state = snapshot else { return }
        previousPointer = nil; snapshot?.automaticHiding = enabled
        if enabled { snapshot?.automaticFolding = false; snapshot?.isFolded = false; snapshot?.foldingEdge = .top }
        snapshot?.isVisible = !enabled || state.frame.insetBy(dx: -12, dy: -12).containsInclusive(pointer)
    }

    public func setAutomaticFolding(_ enabled: Bool, pointer: CGPoint) {
        if !enabled { fitFoldingWindow() }; guard let state = snapshot else { return }
        resetInteraction(); snapshot?.automaticFolding = enabled; if !state.automaticFolding { snapshot?.foldingEdge = .top }
        fitFoldingWindow(); let fitted = snapshot?.frame ?? state.frame
        snapshot?.isFolded = enabled && !state.isLocked && !fitted.insetBy(dx: -8, dy: -8).containsInclusive(pointer)
        if enabled { snapshot?.automaticHiding = false; snapshot?.isVisible = true; previousPointer = pointer } else { snapshot?.foldingEdge = .top }
    }

    public func samplePointer(_ pointer: CGPoint, for id: UUID, editing: Bool = false) {
        guard snapshot?.id == id, geometryWindowID != id else { return }; fitFoldingWindow(); guard let state = snapshot else { return }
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

    public func hide() { resetInteraction(); snapshot?.isVisible = false; snapshot?.automaticHiding = false; snapshot?.automaticFolding = false; snapshot?.isFolded = false }
    public func recover() {
        fitFoldingWindow(); resetInteraction(); snapshot?.isVisible = true; snapshot?.isLocked = false
        snapshot?.automaticHiding = false; snapshot?.automaticFolding = false; snapshot?.isFolded = false; snapshot?.foldingEdge = .top
    }
    public func close() { resetInteraction(); snapshot = nil; visibleFrame = nil }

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
        case pointer(CGPoint, editing: Bool), frame(CGRect), visibleFrame(CGRect), beginGeometry, endGeometry(pointer: CGPoint)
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
        case .visibleFrame(let f): c.updateVisibleFrame(f)
        case .beginGeometry: c.beginGeometryChange(for: id)
        case .endGeometry(let p): c.endGeometryChange(pointer: p, for: id)
        }
        if let h = hoveredWindow, snapshot(for: h)?.isVisible != true { hoveredWindow = nil }
    }
}
