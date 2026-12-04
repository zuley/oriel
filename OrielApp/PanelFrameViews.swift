import AppKit

struct PanelResizeEdge: OptionSet {
    let rawValue: Int
    static let left = Self(rawValue: 1), right = Self(rawValue: 2), top = Self(rawValue: 4), bottom = Self(rawValue: 8)
    @MainActor var cursor: NSCursor {
        if #available(macOS 15, *) {
            let p: NSCursor.FrameResizePosition = switch self {
            case .left: .left; case .right: .right; case .top: .top; case .bottom: .bottom
            case [.left, .top]: .topLeft; case [.right, .top]: .topRight; case [.left, .bottom]: .bottomLeft; default: .bottomRight
            }
            return .frameResize(position: p, directions: .all)
        }
        if isDisjoint(with: [.left, .right]) { return .resizeUpDown }
        if isDisjoint(with: [.top, .bottom]) { return .resizeLeftRight }
        let src = NSCursor.resizeLeftRight.image, center = NSPoint(x: 16, y: 16)
        let img = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in
            let t = NSAffineTransform(); t.translateX(by: center.x, yBy: center.y); t.rotate(byDegrees: (self == [.bottom, .left] || self == [.top, .right]) ? 45 : -45); t.concat()
            src.draw(in: NSRect(x: -src.size.width / 2, y: -src.size.height / 2, width: src.size.width, height: src.size.height)); return true
        }
        return NSCursor(image: img, hotSpot: center)
    }
}

enum BackgroundResizeCursor {
    private typealias MainConn = @convention(c) () -> Int32
    private typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    static func allow(_ enabled: Bool) {
        let sym = UnsafeMutableRawPointer(bitPattern: -2)
        guard let cf = dlsym(sym, "CGSMainConnectionID"), let pf = dlsym(sym, "CGSSetConnectionProperty") else { return }
        let c = unsafeBitCast(cf, to: MainConn.self)(); _ = unsafeBitCast(pf, to: SetProp.self)(c, c, "SetsCursorInBackground" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
    }
}

@MainActor
final class PanelResizeHandle: NSView {
    let edge: PanelResizeEdge
    private let resizeCursor: NSCursor
    init(_ edge: PanelResizeEdge) {
        self.edge = edge; resizeCursor = edge.cursor; super.init(frame: .zero); setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }
    private func showCursor() {
        guard let panel = window as? MiniPanel, panel.isVisible, !panel.ignoresMouseEvents else { return }
        if let p = superview?.convert(panel.mouseLocationOutsideOfEventStream, from: nil), (superview as? PanelShadowView)?.hasControl(at: p) == true { releaseCursor(); return }
        if panel.hoveredResizeHandle == nil { BackgroundResizeCursor.allow(true) }; panel.hoveredResizeHandle = self; resizeCursor.set()
    }
    func releaseCursor() { guard let panel = window as? MiniPanel, panel.hoveredResizeHandle === self else { return }; panel.hoveredResizeHandle = nil; NSCursor.arrow.set(); BackgroundResizeCursor.allow(false) }
    override func mouseEntered(with e: NSEvent) { showCursor() }
    override func mouseMoved(with e: NSEvent) { showCursor() }
    override func mouseExited(with e: NSEvent) { releaseCursor() }
    override func cursorUpdate(with e: NSEvent) { showCursor() }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { (window as? MiniPanel)?.startEdgeResize(e) }
    override func mouseDragged(with e: NSEvent) { (window as? MiniPanel)?.dragEdge(edge, event: e) }
    override func mouseUp(with e: NSEvent) { (window as? MiniPanel)?.endEdgeResize() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        switch NSApp.currentEvent?.type { case .scrollWheel, .rightMouseDown, .rightMouseUp: nil; default: (superview as? PanelShadowView)?.hasControl(at: point) == true ? nil : super.hitTest(point) }
    }
}

@MainActor
final class PanelShadowView: NSView {
    weak var chrome: MiniWindowChromeView?
    var highlighted = false { didSet { needsDisplay = true } }
    var shadowStrength: CGFloat = 1 { didSet { needsDisplay = true } }
    var bodyRect: NSRect { bounds.insetBy(dx: 4, dy: 4) }
    private var handles: [PanelResizeHandle] = []

    func hasControl(at point: NSPoint) -> Bool {
        var v = chrome?.hitTest(point); while let c = v { if c is NSButton || c is NSScroller { return true }; v = c.superview }; return false
    }
    func installResizeHandles() {
        handles = ([.left, .right, .top, .bottom, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]] as [PanelResizeEdge]).map(PanelResizeHandle.init)
        handles.forEach { addSubview($0) }; needsLayout = true
    }
    override func layout() {
        super.layout(); let corner: CGFloat = 20, band: CGFloat = 14, topBand: CGFloat = 12, toolbarBottom = bodyRect.maxY - 28
        for h in handles {
            h.isHidden = chrome?.isFolded == true; if h.isHidden { continue }
            let e = h.edge, l = e.contains(.left), r = e.contains(.right), t = e.contains(.top), b = e.contains(.bottom), isCorner = (l || r) && (t || b)
            let w = isCorner ? corner : (l || r ? band : bounds.width - 2 * corner), x = l ? bounds.minX : (r ? bounds.maxX - w : bounds.minX + corner)
            let (y, ht): (CGFloat, CGFloat) = t ? (bounds.maxY - topBand, topBand) : (b ? (bounds.minY, isCorner ? corner : band) : (bounds.minY + corner, toolbarBottom - (bounds.minY + corner)))
            h.frame = NSRect(x: x, y: y, width: w, height: ht)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        for (i, a) in ([0.125, 0.075, 0.03, 0.006] as [CGFloat]).enumerated() {
            let d = CGFloat(i) + 0.5, ring = NSBezierPath(roundedRect: bodyRect.insetBy(dx: -d, dy: -d), xRadius: 8 + d, yRadius: 8 + d)
            ring.lineWidth = 1; NSColor.black.withAlphaComponent(a * shadowStrength).setStroke(); ring.stroke()
        }
        if highlighted { let ring = NSBezierPath(roundedRect: bodyRect.insetBy(dx: -1, dy: -1), xRadius: 9, yRadius: 9); ring.lineWidth = 2; OrielPalette.accent.setStroke(); ring.stroke() }
    }
}
