import AppKit

@MainActor
final class WindowSettingsPanel: NSPanel {
    var onDismiss: (() -> Void)?, onPointerEntered: (() -> Void)?, onPointerExited: (() -> Void)?
    private var pointerTracking: NSTrackingArea?, localMonitor: Any?, globalMonitor: Any?, activationObserver: NSObjectProtocol?
    init() { super.init(contentRect: NSRect(x: 0, y: 0, width: 224, height: 72), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false); title = L("透明度设置"); configureFloating(shadow: true) }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(below anchor: NSView) {
        guard let owner = anchor.window, let content = contentViewController?.view else { return }
        let af = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil)), sz = content.frame.size, sc = owner.screen?.visibleFrame ?? owner.frame
        let x = min(max(af.maxX - sz.width, sc.minX + 4), sc.maxX - sz.width - 4), rawY = af.minY - sz.height - 4
        let y = min(max(rawY < sc.minY + 4 ? af.maxY + 4 : rawY, sc.minY + 4), sc.maxY - sz.height - 4)
        setFrame(NSRect(origin: NSPoint(x: x, y: y), size: sz), display: false)
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        content.addTrackingArea(tracking); pointerTracking = tracking; owner.addChildWindow(self, ordered: .above); orderFront(nil)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self, weak anchor] e in
            guard let self else { return e }
            if e.type == .keyDown { if e.keyCode == 53 { performClose(nil); return nil } }
            else if e.window !== self {
                if let anchor, e.window === anchor.window, anchor.bounds.contains(anchor.convert(e.locationInWindow, from: nil)) { return e }
                performClose(nil)
            }
            return e
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in self?.performClose(nil) }
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.performClose(nil) } }
    }
    override func mouseEntered(with event: NSEvent) { onPointerEntered?() }
    override func mouseExited(with event: NSEvent) { onPointerExited?() }
    override func performClose(_ sender: Any?) {
        if let pointerTracking { contentViewController?.view.removeTrackingArea(pointerTracking) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        pointerTracking = nil; localMonitor = nil; globalMonitor = nil; activationObserver = nil; parent?.removeChildWindow(self); orderOut(nil)
        onDismiss?(); onDismiss = nil; onPointerEntered = nil; onPointerExited = nil
    }
}

@MainActor
final class OpacitySliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let y = rect.midY, knob = knobRect(flipped: flipped), track = rect.insetBy(dx: knob.width / 2, dy: 0)
        let thumbX = min(max(knob.midX, track.minX), track.maxX), accent = OrielPalette.accent, gray = OrielPalette.border
        gray.setFill(); NSRect(x: track.minX, y: y - 1.5, width: track.width, height: 3).fill()
        accent.setFill(); NSRect(x: track.minX, y: y - 1.5, width: thumbX - track.minX, height: 3).fill()
        for t in 0...4 { let x = track.minX + CGFloat(t) * track.width / 4; (x <= thumbX ? accent : gray).setFill(); NSRect(x: x - 0.5, y: y - 3, width: 1, height: 6).fill() }
    }
    override func drawKnob(_ knobRect: NSRect) {
        let path = NSBezierPath(roundedRect: NSRect(x: knobRect.midX - 3.5, y: knobRect.midY - 8, width: 7, height: 16), xRadius: 3.5, yRadius: 3.5)
        NSGraphicsContext.saveGraphicsState(); let s = NSShadow(); s.shadowColor = NSColor.black.withAlphaComponent(0.15); s.shadowBlurRadius = 2; s.shadowOffset = NSSize(width: 0, height: -1); s.set()
        NSColor.white.setFill(); path.fill(); NSGraphicsContext.restoreGraphicsState(); OrielPalette.border.setStroke(); path.lineWidth = 0.5; path.stroke()
    }
}

@MainActor
final class WindowSettingsController: NSViewController {
    private let backgroundSlider = NSSlider(), contentSlider = NSSlider(), changed: (Double, Double) -> Void
    init(background: Double, content: Double, changed: @escaping (Double, Double) -> Void) {
        self.changed = changed; super.init(nibName: nil, bundle: nil)
        for (slider, val) in [(backgroundSlider, background), (contentSlider, content)] { slider.cell = OpacitySliderCell(); slider.minValue = 0; slider.maxValue = 1; slider.altIncrementValue = 0.1; slider.doubleValue = val }
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        let frame = NSRect(x: 0, y: 0, width: 224, height: 72), controls: NSView
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: frame); glass.style = .regular; glass.cornerRadius = 8; controls = NSView(frame: frame); glass.contentView = controls; view = glass
        } else {
            let mat = NSVisualEffectView(frame: frame); mat.material = .menu; mat.blendingMode = .behindWindow; mat.state = .active
            mat.wantsLayer = true; mat.layer?.cornerRadius = 8; mat.layer?.masksToBounds = true; controls = mat; view = mat
        }
        // Short visible labels sized to the longest one (English "Background" no longer clips); VoiceOver keeps the full name.
        let rows = [(L("内容"), L("内容透明度"), contentSlider, 44 as CGFloat), (L("背景"), L("背景透明度"), backgroundSlider, 12)]
        let labels = rows.map { row -> NSTextField in let l = NSTextField(labelWithString: row.0); l.font = .systemFont(ofSize: 12, weight: .medium); return l }
        let labelWidth = min(90, max(40, ceil(labels.map(\.intrinsicContentSize.width).max() ?? 40)))
        for ((_, title, slider, y), label) in zip(rows, labels) {
            label.textColor = OrielPalette.ink; label.lineBreakMode = .byTruncatingTail; label.setAccessibilityElement(false)
            label.frame = NSRect(x: 12, y: y, width: labelWidth, height: 17)
            slider.frame = NSRect(x: 12 + labelWidth + 6, y: y - 3, width: max(60, frame.width - labelWidth - 30), height: 23); slider.isContinuous = true
            slider.target = self; slider.action = #selector(sliderChanged); slider.setAccessibilityLabel(title); slider.setAccessibilityHelp(L("向左变透明，向右变清晰"))
            controls.addSubview(label); controls.addSubview(slider)
        }
    }
    @objc private func sliderChanged() { changed(backgroundSlider.doubleValue, contentSlider.doubleValue) }
}
