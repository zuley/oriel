import AppKit

@MainActor
final class WindowTabStrip: NSView {
    private static let spacing: CGFloat = 2, overflowWidth: CGFloat = 26, addWidth: CGFloat = 22
    private let selectTab: (Int) -> Void, closeTab: (Int) -> Void, addTab: () -> Void, moveTab: (Int, Int) -> Void
    private let addButton: NSButton, overflow: NSButton
    private var chips: [TabChip] = [], selectedNumber = 0, enabled = true
    private var dragState: DragState?, pendingTabs: (tabs: [ChromeTab], selected: Int)?
    var onOverflow: ((NSView) -> Void)?
    override var isFlipped: Bool { true }
    private struct DragState { let chip: TabChip, visibleIndices: [Int]; var order: [Int]; let originX: CGFloat, spanMaxX: CGFloat, initialSlot: Int; var currentSlot: Int; let widths: [CGFloat] }

    init(select: @escaping (Int) -> Void, close: @escaping (Int) -> Void, add: @escaping () -> Void, move: @escaping (Int, Int) -> Void = { _, _ in }) {
        selectTab = select; closeTab = close; addTab = add; moveTab = move
        addButton = Self.iconButton("plus", size: 11, tint: ChromePalette.secondary, label: L("新建页签"))
        overflow = Self.iconButton("ellipsis", size: 11, tint: ChromePalette.ink, label: L("全部页签"))
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.tabGroup); setAccessibilityLabel(L("页签"))
        addButton.target = self; addButton.action = #selector(addPressed); addSubview(addButton)
        overflow.target = self; overflow.action = #selector(overflowPressed); overflow.isHidden = true; addSubview(overflow)
    }
    required init?(coder: NSCoder) { nil }

    fileprivate static func iconButton(_ symbol: String, size: CGFloat, tint: NSColor, label: String?, hoverFill: Bool = true) -> NSButton {
        let b: NSButton = hoverFill ? TabStripIconButton() : NSButton(); b.image = NSImage.orielSymbol(symbol, label, size: size); b.imagePosition = .imageOnly; b.isBordered = false; b.contentTintColor = tint
        if let label { b.toolTip = label; b.setAccessibilityLabel(label) }; return b
    }
    func select(_ number: Int) { selectTab(number) }
    func relocalize() {
        setAccessibilityLabel(L("页签")); addButton.toolTip = L("新建页签"); addButton.setAccessibilityLabel(L("新建页签"))
        overflow.toolTip = L("全部页签"); overflow.setAccessibilityLabel(L("全部页签"))
    }

    func setTabs(_ tabs: [ChromeTab], selected: Int) {
        if dragState != nil, tabs.map(\.number) == chips.map(\.number) { pendingTabs = (tabs, selected); return }
        pendingTabs = nil; dragState = nil; selectedNumber = selected; chips.forEach { $0.removeFromSuperview() }
        chips = tabs.map { tab in
            let chip = TabChip(tab: tab, selected: tab.number == selected, select: selectTab, close: closeTab)
            chip.canDrag = { [weak self] in guard let self else { return false }; return enabled && chips.filter { !$0.isHidden }.count > 1 }
            chip.onDragBegan = { [weak self, weak chip] in if let self, let chip { beginDrag(chip) } }
            chip.onDragChanged = { [weak self] in self?.updateDrag(deltaX: $0) }; chip.onDragEnded = { [weak self] in self?.endDrag() }
            addSubview(chip, positioned: .below, relativeTo: overflow); return chip
        }
        setEnabled(enabled); needsLayout = true
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled; if !enabled { dragState = nil; pendingTabs = nil }
        addButton.isEnabled = enabled; overflow.isEnabled = enabled; chips.forEach { $0.setEnabled(enabled) }
    }

    override func layout() {
        super.layout(); guard dragState == nil else { return }
        guard let selected = chips.firstIndex(where: { $0.number == selectedNumber }) else { addButton.isHidden = true; overflow.isHidden = true; return }
        addButton.isHidden = false
        let sp = Self.spacing, widths = chips.map(\.preferredWidth), total = widths.reduce(0, +) + sp * CGFloat(chips.count - 1), tabSpace = max(0, bounds.width - Self.addWidth - sp)
        var visible = Set(chips.indices), selectedW = widths[selected]
        if total > tabSpace {
            let avail = max(0, tabSpace - Self.overflowWidth - sp); selectedW = min(widths[selected], max(0, avail)); visible = [selected]; var rem = avail - selectedW
            let nearest = chips.indices.sorted { let a = abs($0 - selected), b = abs($1 - selected); return a == b ? $0 < $1 : a < b }
            for i in nearest where i != selected && widths[i] + sp <= rem { visible.insert(i); rem -= widths[i] + sp }
        }
        var x: CGFloat = 0
        for (i, chip) in chips.enumerated() {
            chip.isHidden = !visible.contains(i); guard !chip.isHidden else { continue }
            let w = i == selected ? selectedW : widths[i]; chip.frame = NSRect(x: x, y: 0, width: w, height: bounds.height); x += w + sp
        }
        overflow.isHidden = visible.count == chips.count; overflow.frame = NSRect(x: bounds.width - Self.overflowWidth, y: 0, width: Self.overflowWidth, height: bounds.height - 1)
        let addLimit = (overflow.isHidden ? bounds.width : overflow.frame.minX - sp) - Self.addWidth
        addButton.frame = NSRect(x: min(x, addLimit), y: 0, width: Self.addWidth, height: bounds.height - 1)
    }

    @objc private func addPressed() { addTab() }
    @objc private func overflowPressed() { onOverflow?(overflow) }

    private func beginDrag(_ chip: TabChip) {
        let vis = chips.indices.filter { !chips[$0].isHidden }
        guard vis.count > 1, let idx = chips.firstIndex(where: { $0 === chip }), let slot = vis.firstIndex(of: idx) else { return }
        addSubview(chip, positioned: .below, relativeTo: overflow)
        dragState = DragState(chip: chip, visibleIndices: vis, order: Array(0..<vis.count), originX: chip.frame.minX,
                              spanMaxX: vis.last.map { chips[$0].frame.maxX } ?? chip.frame.maxX, initialSlot: slot, currentSlot: slot, widths: vis.map { chips[$0].frame.width })
    }
    private func slotCenter(_ slot: Int, in state: DragState) -> CGFloat {
        (0..<slot).reduce(CGFloat(0)) { $0 + state.widths[state.order[$1]] + Self.spacing } + state.widths[state.order[slot]] / 2
    }

    private func updateDrag(deltaX: CGFloat) {
        guard var s = dragState else { return }
        let x = min(max(0, s.originX + deltaX), max(0, s.spanMaxX - s.chip.frame.width)); s.chip.frame.origin.x = x; let mid = x + s.chip.frame.width / 2
        while s.currentSlot > 0, mid <= slotCenter(s.currentSlot - 1, in: s) { s.order.swapAt(s.currentSlot, s.currentSlot - 1); s.currentSlot -= 1 }
        while s.currentSlot + 1 < s.order.count, mid >= slotCenter(s.currentSlot + 1, in: s) { s.order.swapAt(s.currentSlot, s.currentSlot + 1); s.currentSlot += 1 }
        dragState = s; let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion; var nx: CGFloat = 0
        for (slot, item) in s.order.enumerated() {
            let chip = chips[s.visibleIndices[item]], w = s.widths[item]
            if slot != s.currentSlot {
                let target = NSRect(x: nx, y: 0, width: w, height: bounds.height)
                if chip.frame != target {
                    if animate { NSAnimationContext.runAnimationGroup { $0.duration = 0.12; $0.timingFunction = .init(name: .easeOut); chip.animator().frame = target } } else { chip.frame = target }
                }
            }
            nx += w + Self.spacing
        }
    }

    private func endDrag() {
        guard let s = dragState else { return }; dragState = nil; let pending = pendingTabs; pendingTabs = nil
        let target = s.visibleIndices[s.currentSlot], initial = s.visibleIndices[s.initialSlot]
        if let pending { setTabs(pending.tabs, selected: pending.selected) }
        if target != initial { moveTab(s.chip.number, target) } else if pending == nil { needsLayout = true; layoutSubtreeIfNeeded() }
    }
    func dragReorderForTesting(number: Int, deltaX: CGFloat) { layoutSubtreeIfNeeded(); guard let chip = chips.first(where: { $0.number == number }) else { return }; beginDrag(chip); updateDrag(deltaX: deltaX); endDrag() }
}

@MainActor
private final class TabChip: NSView {
    let number: Int
    private let tab: ChromeTab, selected: Bool, titleButton = TabTitleButton(), closeButton: NSButton, selectTab: (Int) -> Void, closeTab: (Int) -> Void
    private var enabled = true, tracking: NSTrackingArea?
    private var hovered = false { didSet { refresh() } }
    var canDrag: (() -> Bool)?, onDragBegan: (() -> Void)?, onDragChanged: ((CGFloat) -> Void)?, onDragEnded: (() -> Void)?
    private static let closeWidth: CGFloat = 18, leadInset: CGFloat = 8
    override var isFlipped: Bool { true }
    private var font: NSFont { .systemFont(ofSize: 11.5, weight: selected ? .semibold : .regular) }
    var preferredWidth: CGFloat { min(140, max(64, ceil(NSAttributedString(string: tab.title, attributes: [.font: font]).size().width) + 6 + Self.closeWidth + Self.leadInset)) }

    init(tab: ChromeTab, selected: Bool, select: @escaping (Int) -> Void, close: @escaping (Int) -> Void) {
        number = tab.number; self.tab = tab; self.selected = selected; selectTab = select; closeTab = close
        closeButton = WindowTabStrip.iconButton("xmark", size: 9, tint: selected ? OrielPalette.onAccent : ChromePalette.secondary, label: L("关闭%@", tab.title), hoverFill: false)
        super.init(frame: .zero); wantsLayer = true; layer?.cornerRadius = 5
        titleButton.title = tab.title; titleButton.font = font; titleButton.alignment = .left; titleButton.imagePosition = .noImage
        titleButton.contentTintColor = selected ? OrielPalette.onAccent : ChromePalette.secondary; titleButton.cell?.lineBreakMode = .byTruncatingTail
        // VoiceOver: each chip is a radio button inside the tab group (value 1 = selected); closing stays reachable as a custom action
        // because the visual close button only appears on hover.
        titleButton.setAccessibilityRole(.radioButton); titleButton.setAccessibilityLabel(tab.title); titleButton.setAccessibilityValue(selected ? 1 : 0)
        closeButton.isHidden = true
        for b in [titleButton, closeButton] as [NSButton] { b.isBordered = false; b.target = self; addSubview(b) }
        titleButton.action = #selector(selectPressed); closeButton.action = #selector(closePressed)
        titleButton.canDrag = { [weak self] in self?.canDrag?() ?? false }; titleButton.onDragBegan = { [weak self] in self?.onDragBegan?() }
        titleButton.onDragChanged = { [weak self] in self?.onDragChanged?($0) }; titleButton.onDragEnded = { [weak self] in self?.onDragEnded?() }
        titleButton.onClick = { [weak self] in self?.selectPressed() }
        titleButton.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: L("关闭%@", tab.title)) { [weak self] in
            guard let self, enabled else { return false }; closePressed(); return true
        }])
    }
    required init?(coder: NSCoder) { nil }
    func setEnabled(_ enabled: Bool) { self.enabled = enabled; titleButton.isEnabled = enabled; closeButton.isEnabled = enabled; refresh() }

    private func refresh() {
        closeButton.isHidden = !(hovered && enabled)
        // Locked: the current tab keeps a darker neutral chip and ink text so it stays identifiable (≥ 4.5:1) while everything else greys out.
        let tint: NSColor = enabled ? (selected ? OrielPalette.onAccent : ChromePalette.secondary) : (selected ? ChromePalette.ink : ChromePalette.disabled)
        titleButton.contentTintColor = tint; closeButton.contentTintColor = tint
        let fill = selected ? (enabled ? OrielPalette.accentFill : ChromePalette.pressed) : (hovered && enabled ? ChromePalette.hover : OrielPalette.field)
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = fill.cgColor }; needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect])
        hovered = window.map { !isHiddenOrHasHiddenAncestor && visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { titleButton.mouseDown(with: e) }
    override func layout() {
        super.layout()
        titleButton.frame = NSRect(x: Self.leadInset, y: 0, width: max(0, bounds.width - Self.closeWidth - Self.leadInset), height: bounds.height)
        closeButton.frame = NSRect(x: bounds.width - Self.closeWidth, y: 0, width: Self.closeWidth, height: bounds.height)
    }
    @objc private func selectPressed() { selectTab(number) }
    @objc private func closePressed() { closeTab(number) }
}

@MainActor
private final class TabTitleButton: NSButton {
    var canDrag: (() -> Bool)?, onDragBegan: (() -> Void)?, onDragChanged: ((CGFloat) -> Void)?, onDragEnded: (() -> Void)?, onClick: (() -> Void)?
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { super.mouseDown(with: event); return }
        guard canDrag?() == true else { onClick?(); return }
        let startX = event.locationInWindow.x; var dragging = false
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            if next.type == .leftMouseDragged {
                let dx = next.locationInWindow.x - startX; if !dragging && abs(dx) >= 4 { dragging = true; self.onDragBegan?() }; if dragging { self.onDragChanged?(dx) }
            } else if next.type == .leftMouseUp { if dragging { dragging = false; self.onDragEnded?() } else { self.onClick?() }; stop.pointee = true }
        }
        if dragging { onDragEnded?() }
    }
}

/// Borderless icon button for the tab strip (+ and ···) with the same neutral hover / pressed fill as the toolbar.
@MainActor
private final class TabStripIconButton: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var isEnabled: Bool { didSet { if !isEnabled { hovered = false }; needsDisplay = true } }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]) }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || isHighlighted) {
            (isHighlighted ? ChromePalette.pressed : ChromePalette.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
}

@MainActor
final class TabSwitcherButton: NSButton {
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    init() { super.init(frame: .zero); isBordered = false; setButtonType(.momentaryChange); focusRingType = .exterior; setAccessibilityRole(.popUpButton); setAccessibilityLabel(L("切换页签")); toolTip = L("切换页签") }
    required init?(coder: NSCoder) { nil }
    func configure(_ tab: ChromeTab?) { title = tab?.title ?? ""; setAccessibilityValue(title); setAccessibilityLabel(L("切换页签")); toolTip = L("切换页签"); needsDisplay = true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]) }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        (isEnabled && (hovered || isHighlighted) ? (isHighlighted ? ChromePalette.pressed : ChromePalette.hover) : OrielPalette.field).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 5, yRadius: 5).fill()
        let tint = isEnabled ? ChromePalette.ink : ChromePalette.disabled, p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: tint, .paragraphStyle: p])
        let cw: CGFloat = 12, tw = min(ceil(text.size().width), max(0, bounds.width - cw - 16)), h = text.size().height
        var x = max(8, (bounds.width - (tw + cw)) / 2); text.draw(in: NSRect(x: x, y: bounds.midY - h / 2, width: tw, height: h)); x += tw + 3
        let c = NSBezierPath(); c.lineWidth = 1.2; c.lineCapStyle = .round; c.lineJoinStyle = .round
        c.move(to: NSPoint(x: x + 1, y: bounds.midY - 1.5)); c.line(to: NSPoint(x: x + 4.5, y: bounds.midY + 1.5)); c.line(to: NSPoint(x: x + 8, y: bounds.midY - 1.5))
        tint.setStroke(); c.stroke()
    }
}
