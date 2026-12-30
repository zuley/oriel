import AppKit

@MainActor
enum PageIcon {
    static func image(_ kind: PageKind, size: CGFloat = 14, color: NSColor = ChromePalette.ink) -> NSImage {
        if let name = kind.symbolName, let base = NSImage(systemSymbolName: name, accessibilityDescription: kind.title) {
            let cfg = NSImage.SymbolConfiguration(pointSize: size - 1, weight: .regular).applying(.init(paletteColors: [color]))
            let img = base.withSymbolConfiguration(cfg) ?? base; img.isTemplate = false; return img
        }
        let scale: CGFloat = 2, px = Int(size * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return NSImage(size: NSSize(width: size, height: size)) }
        rep.size = NSSize(width: size, height: size); NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ctx
        let flip = NSAffineTransform(); flip.scaleX(by: scale, yBy: -scale); flip.translateX(by: 0, yBy: -size); flip.concat()
        ChromeSymbol.stocks.draw(in: NSRect(x: 0, y: 0, width: size, height: size), color: color)
        NSGraphicsContext.restoreGraphicsState(); let img = NSImage(size: NSSize(width: size, height: size)); img.addRepresentation(rep); return img
    }
}

@MainActor
final class ChromeHomeView: NSView {
    var onOpenPage: ((PageKind) -> Void)?, onDropNovel: (([URL]) -> Bool)?
    private var tiles: [(kind: PageKind, button: HomeTileButton)] = []
    private let welcome = NSTextField(labelWithAttributedString: ChromeHomeView.welcomeText())
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tiles = PageKind.allCases.map { kind in let b = HomeTileButton(kind: kind); b.target = self; b.action = #selector(tilePressed(_:)); addSubview(b); return (kind, b) }
        addSubview(welcome); registerForDraggedTypes([.fileURL]); setActionsEnabled(true)
    }
    required init?(coder: NSCoder) { nil }

    private static func welcomeText() -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineSpacing = 3
        let font = (L10n.effective == .en ? NSFont(name: "Georgia", size: 22) : NSFont(name: "STSongti-SC-Regular", size: 22)) ?? .systemFont(ofSize: 22)
        return NSAttributedString(string: L("每有会意，\n便欣然忘食。"), attributes: [.font: font, .foregroundColor: ChromePalette.ink, .paragraphStyle: p])
    }
    func relocalize() {
        welcome.attributedStringValue = Self.welcomeText()
        for (k, b) in tiles { b.title = k.title; b.setAccessibilityLabel(k.title); b.toolTip = b.isEnabled ? L("打开%@", k.title) : nil; b.needsDisplay = true }
    }
    func setBackgroundOpacity(_ background: CGFloat) { tiles.forEach { $0.button.restingFill = background }; needsDisplay = true }
    func setActionsEnabled(_ enabled: Bool) { tiles.forEach { $0.button.isEnabled = enabled; $0.button.toolTip = enabled ? L("打开%@", $0.kind.title) : nil } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); welcome.attributedStringValue = Self.welcomeText(); tiles.forEach { $0.button.needsDisplay = true }; needsDisplay = true }
    @objc private func tilePressed(_ sender: HomeTileButton) { onOpenPage?(sender.kind) }

    private var novelTile: HomeTileButton? { tiles.first { $0.kind == .novel }?.button }
    private func incomingBooks(_ sender: NSDraggingInfo) -> [URL]? {
        guard novelTile?.isEnabled == true, let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy({ ["epub", "txt"].contains($0.pathExtension.lowercased()) }) else { return nil }
        return urls
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { guard incomingBooks(sender) != nil else { return [] }; novelTile?.dropTarget = true; return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { novelTile?.dropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { novelTile?.dropTarget = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { novelTile?.dropTarget = false; return incomingBooks(sender).map { onDropNovel?($0) == true } ?? false }

    override func layout() {
        super.layout()
        if bounds.width < 216 || bounds.height < 190 {
            welcome.isHidden = true; let n = CGFloat(tiles.count), side = min(40, bounds.height, max(0, bounds.width - 2 * (n - 1)) / n), total = n * side + 2 * (n - 1)
            for (i, (_, b)) in tiles.enumerated() { b.compact = true; b.frame = NSRect(x: bounds.midX - total / 2 + CGFloat(i) * (side + 2), y: bounds.midY - side / 2, width: side, height: side) }
            return
        }
        // One row when every tile fits at full width (wide windows), otherwise rows of three.
        let m: CGFloat = 12, th: CGFloat = 72, gap: CGFloat = 6, all = tiles.count
        let cols = bounds.width - 2 * m >= CGFloat(all) * 76 + CGFloat(all - 1) * gap ? all : 3, rows = Int((CGFloat(all) / CGFloat(cols)).rounded(.up))
        let tw = min(76, (bounds.width - 2 * m - CGFloat(cols - 1) * gap) / CGFloat(cols)), gh = CGFloat(rows) * th + CGFloat(rows - 1) * gap
        let wh = ceil(welcome.intrinsicContentSize.height), wgap: CGFloat = 14, showW = gh + wh + wgap <= bounds.height - 2 * m
        var y = max(m, (bounds.height - gh - (showW ? wh + wgap : 0)) / 2); welcome.isHidden = !showW
        if showW { welcome.frame = NSRect(x: m, y: y, width: bounds.width - 2 * m, height: wh); y += wh + wgap }
        for r in 0..<rows {
            let first = r * cols, count = min(cols, tiles.count - first), rx = (bounds.width - CGFloat(count) * tw - CGFloat(count - 1) * gap) / 2
            for c in 0..<count { let b = tiles[first + c].button; b.compact = false; b.frame = NSRect(x: rx + CGFloat(c) * (tw + gap), y: y + CGFloat(r) * (th + gap), width: tw, height: th) }
        }
    }
}

@MainActor
private final class HomeTileButton: NSButton {
    let kind: PageKind
    var compact = false { didSet { needsDisplay = true } }
    var restingFill: CGFloat = 1 { didSet { needsDisplay = true } }
    var dropTarget = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var isEnabled: Bool { didSet { needsDisplay = true; if !isEnabled { hovered = false }; window?.invalidateCursorRects(for: self) } }

    init(kind: PageKind) {
        self.kind = kind; super.init(frame: .zero)
        isBordered = false; title = kind.title; font = .systemFont(ofSize: 12); setAccessibilityLabel(kind.title); focusRingType = .exterior; setButtonType(.momentaryChange)
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect]) }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func resetCursorRects() { super.resetCursorRects(); if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func cursorUpdate(with e: NSEvent) { (isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set() }
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8) }
    override func drawFocusRingMask() { shape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        (OrielPalette.field.blended(withFraction: 0.25, of: OrielPalette.sidebar) ?? OrielPalette.field).withAlphaComponent(restingFill).setFill(); shape.fill()
        if isEnabled && (hovered || isHighlighted || dropTarget) { (dropTarget ? OrielPalette.selection : (isHighlighted ? ChromePalette.pressed : ChromePalette.hover)).setFill(); shape.fill() }
        let tint = isEnabled ? ChromePalette.ink : ChromePalette.disabled, iconSize: CGFloat = compact ? 18 : 20, iconY = compact ? bounds.midY - iconSize / 2 : bounds.midY - 20
        PageIcon.image(kind, size: iconSize, color: tint).draw(in: NSRect(x: bounds.midX - iconSize / 2, y: iconY, width: iconSize, height: iconSize), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        guard !compact else { return }
        let label = NSAttributedString(string: kind.title, attributes: [.font: font ?? .systemFont(ofSize: 12), .foregroundColor: tint]), sz = label.size()
        label.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY + 13 - sz.height / 2))
    }
}
