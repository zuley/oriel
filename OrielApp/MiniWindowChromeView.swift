import AppKit
import QuartzCore

struct ChromeTab: Equatable { let number: Int, title: String, kind: PageKind? }
typealias ChromePalette = OrielPalette

@MainActor
final class MiniWindowChromeView: NSView {
    struct Actions {
        var addTab: () -> Void, selectTab: (Int) -> Void, moveTab: (Int, Int) -> Void = { _, _ in }, closeTab: (Int) -> Void
        var openPage: (PageKind) -> Void = { _ in }, dropNovel: ([URL]) -> Bool = { _ in false }, renameWindow: () -> Void = {}
        var windowSettings: (NSView) -> Void, settingsHover: (Bool) -> Void = { _ in }
        var toggleFolding: () -> Void = {}, toggleAutomaticHiding: () -> Void = {}, toggleAllSpaces: () -> Void = {}
        var toggleLock: () -> Void, hide: () -> Void, close: () -> Void, drag: (NSEvent) -> Void
    }

    private static let controlsDuration: TimeInterval = 0.16, contentTransitionKey = "oriel.contentSwitch", overflowFadeKey = "oriel.overflowFade"
    private let content = FlippedView(), home = ChromeHomeView(frame: .zero), surfaceHost = NSView()
    private let tabStrip: WindowTabStrip, tabSwitcher = TabSwitcherButton(), addTabButton: ChromeButton
    private let dragAction: (NSEvent) -> Void, closeTabAction: (Int) -> Void
    let edgeRevealButton: ChromeButton, spacesButton: ChromeButton, foldButton: ChromeButton, windowButton: ChromeButton
    private let lockButton: ChromeButton, closeButton: ChromeButton, hideButton: ChromeButton
    private var overflowButton: ChromeButton!, toolbarButtons: [ChromeButton] = []
    private var isLocked = false, automaticHiding = false, automaticFolding = false, appearsOnAllSpaces = false
    private var controlsExpanded = false, controlsCollapsing = false, controlsGeneration = 0, settingsPanelOpen = false
    private weak var transitioningTitle: NSView?, presentedContent: NSView?, hoveredButton: ChromeButton?
    private var transitioningTitleWidth: CGFloat = 0, controlsCloseTimer: Timer?, hoverTimer: Timer?
    private(set) var isFolded = false
    private var showingHome = true, expandedHeight: CGFloat = 360, tabs: [ChromeTab] = [], selectedTab = 0, presentedTab: Int?
    private var layoutState = ChromeLayout.make(width: 280, height: 360, tabCount: 0), currentBackgroundOpacity: CGFloat = 1
    private let hoverTip = ChromeTooltipView(frame: .zero), windowName = WindowNameLabel(labelWithString: "")

    override var isFlipped: Bool { true }
    var tabMode: ChromeLayout.TabMode { layoutState.tabMode }
    var contentTop: CGFloat { layoutState.contentTop }

    init(actions: Actions) {
        tabStrip = WindowTabStrip(select: actions.selectTab, close: actions.closeTab, add: actions.addTab, move: actions.moveTab)
        dragAction = actions.drag; closeTabAction = actions.closeTab
        closeButton = ChromeButton(symbol: .close, label: L("关闭小窗")) { _ in actions.close() }
        hideButton = ChromeButton(symbol: .minus, label: L("隐藏小窗")) { _ in actions.hide() }
        addTabButton = ChromeButton(symbol: .add, label: L("新建页签")) { _ in actions.addTab() }
        foldButton = ChromeButton(symbol: .fold, label: L("开启悬停展开")) { _ in actions.toggleFolding() }
        edgeRevealButton = ChromeButton(symbol: .eye, label: L("边缘唤醒")) { _ in actions.toggleAutomaticHiding() }
        spacesButton = ChromeButton(symbol: .spaces, label: L("在所有桌面显示")) { _ in actions.toggleAllSpaces() }
        windowButton = ChromeButton(symbol: .settings, label: L("窗口设置"), action: actions.windowSettings)
        lockButton = ChromeButton(symbol: .lock, label: L("锁定穿透")) { _ in actions.toggleLock() }
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 360))
        overflowButton = ChromeButton(symbol: .more, label: L("更多窗口操作")) { [weak self] _ in guard let self else { return }; setControlsExpanded(!controlsExpanded) }
        home.onOpenPage = actions.openPage; home.onDropNovel = actions.dropNovel
        wantsLayer = true; refreshBackgroundLayer(); layer?.cornerRadius = 8; layer?.masksToBounds = true; autoresizingMask = [.width, .height]
        toolbarButtons = [closeButton, hideButton, addTabButton, foldButton, edgeRevealButton, spacesButton, windowButton, lockButton, overflowButton]
        for b in toolbarButtons {
            b.wantsLayer = true
            b.onHover = { [weak self, weak b] entered in
                guard let self, let b else { return }
                if isRightControl(b) { if entered { cancelControlsClose(); if b === overflowButton { setControlsExpanded(true) } } else { scheduleControlsClose() } }
                if b === windowButton { dismissTooltip(); actions.settingsHover(entered); return }
                if b === overflowButton { dismissTooltip(); return }
                if entered { scheduleTooltip(for: b) } else if hoveredButton === b { dismissTooltip() }
            }
            addSubview(b)
        }
        windowName.font = .systemFont(ofSize: 11, weight: .medium); windowName.textColor = OrielPalette.secondary; windowName.alignment = .center
        windowName.lineBreakMode = .byTruncatingTail; windowName.maximumNumberOfLines = 1; windowName.setAccessibilityLabel(L("窗口名称")); windowName.wantsLayer = true
        windowName.onRename = { [weak self] in if let self, !isLocked { actions.renameWindow() } }; addSubview(windowName)
        tabSwitcher.isHidden = true; tabSwitcher.wantsLayer = true; tabSwitcher.target = self; tabSwitcher.action = #selector(switcherPressed); addSubview(tabSwitcher)
        addSubview(content); content.wantsLayer = true; content.addSubview(home); surfaceHost.wantsLayer = true; addSubview(surfaceHost)
        tabStrip.isHidden = true; tabStrip.onOverflow = { [weak self] in self?.presentTabMenu(from: $0) }; addSubview(tabStrip)
        hoverTip.isHidden = true; addSubview(hoverTip); showHome(); update(isLocked: false, automaticHiding: false); setAppearsOnAllSpaces(false)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if transitioningTitle != nil, abs(bounds.width - transitioningTitleWidth) > 0.5 { interruptTitleTransition() }
        let pageHeight = isFolded ? expandedHeight : bounds.height, layout = makeLayout(height: pageHeight, expanded: controlsExpanded || controlsCollapsing)
        // 展开动画结束会再次布局。按钮位置未变时保留等待中的悬停提示。
        if !hoverTip.isHidden || layout != layoutState || bounds.height != expandedHeight { dismissTooltip() }
        if !isFolded { expandedHeight = bounds.height }
        layoutState = layout
        let frames = [layout.close, layout.hide, layout.addTab, layout.fold, layout.edgeReveal, layout.spaces, layout.window, layout.lock, layout.overflow]
        for (b, f) in zip(toolbarButtons, frames) {
            if b === addTabButton && transitioningTitle === tabSwitcher { continue }
            if b === overflowButton && transitioningTitle != nil && !isLocked { b.frame = ChromeLayout.lockFrame(forWidth: bounds.width); b.isHidden = false; continue }
            b.frame = f; b.isHidden = f.isEmpty || (isLocked && b === lockButton) || (isFolded && b === addTabButton)
        }
        let showsSwitcher = !isFolded && layout.tabMode == .switcher && layout.title != nil
        if transitioningTitle !== tabSwitcher { tabSwitcher.isHidden = !showsSwitcher }
        if transitioningTitle !== windowName { windowName.isHidden = layout.title == nil || showsSwitcher }
        if let title = layout.title {
            if transitioningTitle !== windowName { windowName.frame = title }
            if transitioningTitle !== tabSwitcher { tabSwitcher.frame = title.insetBy(dx: 0, dy: -2) }
        }
        tabStrip.isHidden = isFolded || layout.tabMode != .strip; tabStrip.frame = layout.tabStrip
        let top = layout.contentTop
        content.frame = NSRect(x: 6, y: top, width: max(0, bounds.width - 12), height: max(0, pageHeight - top - 6))
        home.frame = content.bounds; surfaceHost.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, pageHeight - top))
        content.needsDisplay = true; home.needsDisplay = true; window?.invalidateCursorRects(for: self)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        dismissTooltip(); let p = convert(event.locationInWindow, from: nil)
        guard p.y >= 6, p.y < 28, p.x >= 6, p.x < bounds.width - 6 else { super.mouseDown(with: event); return }; dragAction(event)
    }
    override func mouseDragged(with event: NSEvent) { dragAction(event) }
    override func mouseUp(with event: NSEvent) { dragAction(event) }
    override func resetCursorRects() {
        super.resetCursorRects(); var start: CGFloat = 6, occupied = toolbarButtons.filter { !$0.isHidden }.map(\.frame)
        if !tabSwitcher.isHidden { occupied.append(tabSwitcher.frame) }
        for f in occupied.sorted(by: { $0.minX < $1.minX }) {
            if f.minX > start { addCursorRect(NSRect(x: start, y: 6, width: f.minX - start, height: 22), cursor: .openHand) }; start = max(start, f.maxX)
        }
    }

    func showHome() { showingHome = true; surfaceHost.isHidden = true; content.isHidden = isFolded; home.isHidden = false }
    func setFolded(_ folded: Bool) {
        guard isFolded != folded else { return }; interruptTitleTransition(); if folded { layoutSubtreeIfNeeded() }
        isFolded = folded; content.isHidden = folded || !showingHome; surfaceHost.isHidden = folded || showingHome
        if folded { cancelContentTransition(); dismissTooltip() }; needsLayout = true; if !folded { animateContentSwitchIfNeeded(force: true) }
    }
    func setWindowName(_ name: String) { windowName.stringValue = name; windowName.toolTip = name; needsLayout = true }
    func setTabs(_ tabs: [ChromeTab], selected: Int) {
        if self.tabs != tabs { interruptControlsCollapse(); interruptTitleTransition() }
        self.tabs = tabs; selectedTab = selected; tabStrip.setTabs(tabs, selected: selected); tabSwitcher.configure(tabs.first { $0.number == selected })
        needsLayout = true; animateContentSwitchIfNeeded()
    }

    private func animateContentSwitchIfNeeded(force: Bool = false) {
        let container = showingHome ? content : surfaceHost, page = showingHome ? home : surfaceHost.subviews.first
        let changed = force || presentedTab != selectedTab || presentedContent !== page, hadContent = presentedTab != nil
        presentedTab = selectedTab; presentedContent = page; guard changed else { return }
        let layer = container.layer, from = layer?.animation(forKey: Self.contentTransitionKey) != nil ? layer?.presentation()?.opacity : nil
        cancelContentTransition()
        guard hadContent, !isFolded, window?.isVisible == true, !container.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer, layer.opacity > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = from ?? layer.opacity * 0.6; fade.toValue = layer.opacity
        fade.duration = 0.16; fade.timingFunction = CAMediaTimingFunction(name: .easeOut); layer.add(fade, forKey: Self.contentTransitionKey)
    }
    private func cancelContentTransition() { content.layer?.removeAnimation(forKey: Self.contentTransitionKey); surfaceHost.layer?.removeAnimation(forKey: Self.contentTransitionKey) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { cancelContentTransition() } }
    func showTerminal(_ terminal: NSView) { showSurface(terminal, inset: 4, background: OrielPalette.terminal) }
    func showReadingSurface(_ view: NSView) { showSurface(view, inset: 0, background: .clear) }
    private func showSurface(_ view: NSView, inset: CGFloat, background: NSColor) {
        showingHome = false; content.isHidden = true; surfaceHost.layer?.backgroundColor = background.cgColor; surfaceHost.isHidden = isFolded
        layoutSubtreeIfNeeded(); view.frame = surfaceHost.bounds.insetBy(dx: inset, dy: inset); view.autoresizingMask = [.width, .height]
        if view.superview !== surfaceHost { surfaceHost.subviews = [view] }
    }
    /// The interactive unlock control in the child panel replaces this toolbar button while locked.
    var lockControlOpacity: CGFloat { lockButton.restingOpacity }
    func setContentOpacity(background: CGFloat, content: CGFloat, revealToolbar: Bool = false) {
        if self.content.alphaValue != content || surfaceHost.alphaValue != content { cancelContentTransition() }
        currentBackgroundOpacity = background; tabStrip.alphaValue = background; let tb = revealToolbar ? 1 : background
        tabSwitcher.alphaValue = tb; windowName.alphaValue = tb; refreshBackgroundLayer(); toolbarButtons.forEach { $0.restingOpacity = tb }
        self.content.alphaValue = content; surfaceHost.alphaValue = content; home.setBackgroundOpacity(background)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshBackgroundLayer(); hoverTip.refreshAppearance(); toolbarButtons.forEach { $0.needsDisplay = true } }
    private func refreshBackgroundLayer() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = ChromePalette.background.withAlphaComponent(currentBackgroundOpacity).cgColor } }

    func update(isLocked: Bool, automaticHiding: Bool, automaticFolding: Bool = false) {
        let changed = self.isLocked != isLocked || self.automaticHiding != automaticHiding || self.automaticFolding != automaticFolding
        if changed { interruptControlsCollapse(); interruptTitleTransition() }
        self.automaticHiding = automaticHiding; self.automaticFolding = automaticFolding
        if self.isLocked != isLocked {
            dismissTooltip(); if isLocked { cancelContentTransition() }; self.isLocked = isLocked
            if isLocked { cancelControlsClose(); controlsExpanded = false; overflowButton.layer?.removeAnimation(forKey: Self.overflowFadeKey); overflowButton.setActive(false, label: L("更多窗口操作")) }
            tabStrip.setEnabled(!isLocked); tabSwitcher.isEnabled = !isLocked; home.setActionsEnabled(!isLocked); lockButton.isHidden = isLocked; needsLayout = true
        }
        toolbarButtons.forEach { $0.isEnabled = !isLocked }
        edgeRevealButton.setActive(automaticHiding, label: automaticHiding ? L("关闭边缘唤醒") : L("开启边缘唤醒"))
        edgeRevealButton.setAccessibilityValue(automaticHiding ? L("边缘唤醒已开启") : L("边缘唤醒已关闭"))
        foldButton.setActive(automaticFolding, label: automaticFolding ? L("关闭悬停展开") : L("开启悬停展开"))
        windowButton.setAccessibilityHelp(L("透明度设置")); lockButton.setActive(isLocked, label: isLocked ? L("解除锁定穿透") : L("锁定穿透"))
        if changed { needsLayout = true }
    }
    func setAppearsOnAllSpaces(_ enabled: Bool) {
        if appearsOnAllSpaces != enabled { interruptControlsCollapse(); interruptTitleTransition(); appearsOnAllSpaces = enabled; needsLayout = true }
        spacesButton.setActive(enabled, label: enabled ? L("仅在当前桌面显示") : L("在所有桌面显示")); spacesButton.setAccessibilityValue(enabled ? L("所有桌面") : L("当前桌面"))
    }
    func relocalize() {
        let keys = ["关闭小窗", "隐藏小窗", "新建页签", "开启悬停展开", "边缘唤醒", "在所有桌面显示", "窗口设置", "锁定穿透", "更多窗口操作"]
        for (b, k) in zip(toolbarButtons, keys) { b.setLabel(L(k)) }
        windowName.setAccessibilityLabel(L("窗口名称")); update(isLocked: isLocked, automaticHiding: automaticHiding, automaticFolding: automaticFolding); setAppearsOnAllSpaces(appearsOnAllSpaces)
        overflowButton.setActive(controlsExpanded, label: controlsExpanded ? L("收起窗口操作") : L("更多窗口操作")); tabStrip.relocalize(); home.relocalize()
    }
    func setSettingsPanelOpen(_ open: Bool) { settingsPanelOpen = open; if open { setControlsExpanded(true) } else { scheduleControlsClose() } }
    private func isRightControl(_ b: ChromeButton) -> Bool { b === foldButton || b === edgeRevealButton || b === spacesButton || b === windowButton || b === lockButton || b === overflowButton }
    private func makeLayout(height: CGFloat, expanded: Bool) -> ChromeLayout {
        ChromeLayout.make(width: bounds.width, height: height, tabCount: tabs.count, showsSingleTab: tabs.count == 1 && tabs[0].kind != nil,
                          controlsExpanded: expanded, automaticFolding: automaticFolding, automaticHiding: automaticHiding, allSpaces: appearsOnAllSpaces, locked: isLocked)
    }

    private func interruptTitleTransition() {
        guard let t = transitioningTitle else { return }; t.layer?.removeAllAnimations(); t.alphaValue = 1
        if t === tabSwitcher { addTabButton.layer?.removeAllAnimations(); addTabButton.alphaValue = 1 }
        overflowButton.layer?.removeAnimation(forKey: Self.overflowFadeKey); transitioningTitle = nil; needsLayout = true
    }
    private func animateOverflow(from: Float, to: Float) {
        guard let layer = overflowButton.layer else { return }; layer.removeAnimation(forKey: Self.overflowFadeKey)
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = from; f.toValue = to; f.duration = Self.controlsDuration
        f.timingFunction = CAMediaTimingFunction(name: to == 0 ? .easeOut : .easeIn); f.fillMode = .forwards; f.isRemovedOnCompletion = false; layer.add(f, forKey: Self.overflowFadeKey)
    }
    private func animateTitleView(_ view: NSView, to frame: CGRect?) {
        guard let frame else { if !view.isHidden { view.animator().alphaValue = 0 }; return }
        if view.isHidden { view.frame = frame; view.alphaValue = 0; view.isHidden = false }
        view.animator().frame = frame; if view.alphaValue < 1 { view.animator().alphaValue = 1 }
    }
    private func animateTitle(to target: ChromeLayout, view title: NSView) {
        animateTitleView(title, to: target.title.map { target.tabMode == .switcher ? $0.insetBy(dx: 0, dy: -2) : $0 })
        if title === tabSwitcher { animateTitleView(addTabButton, to: target.addTab.isEmpty ? nil : target.addTab) }
    }
    private func finishTitleTransition(generation: Int) {
        guard controlsGeneration == generation else { return }; let t = transitioningTitle; transitioningTitle = nil; t?.alphaValue = 1
        if t === tabSwitcher { addTabButton.alphaValue = 1 }; needsLayout = true; layoutSubtreeIfNeeded(); overflowButton.layer?.removeAnimation(forKey: Self.overflowFadeKey)
    }
    private func interruptControlsCollapse() {
        guard controlsCollapsing else { return }; controlsGeneration += 1; controlsCollapsing = false; interruptTitleTransition()
        [foldButton, edgeRevealButton, spacesButton, windowButton, lockButton].forEach { $0.layer?.removeAllAnimations(); $0.alphaValue = 1 }
    }

    private func setControlsExpanded(_ expanded: Bool) {
        guard !isLocked, expanded || !settingsPanelOpen, controlsExpanded != expanded else { return }
        cancelControlsClose(); if expanded { interruptControlsCollapse() }; interruptTitleTransition(); layoutSubtreeIfNeeded()
        let animate = window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, title = layoutState.tabMode == .switcher ? tabSwitcher : windowName
        if animate { transitioningTitle = title; transitioningTitleWidth = bounds.width }
        let prevFrames = Dictionary(uniqueKeysWithValues: toolbarButtons.filter { !$0.isHidden && isRightControl($0) && $0 !== overflowButton }.map { (ObjectIdentifier($0), $0.frame) })
        let origin = layoutState.overflow.midX, newlyVisible = expanded ? toolbarButtons.filter(\.isHidden) : []
        controlsExpanded = expanded; controlsGeneration += 1; let gen = controlsGeneration; overflowButton.setActive(expanded, label: expanded ? L("收起窗口操作") : L("更多窗口操作"))
        if !expanded, animate { animateControlsClosed(title: title, generation: gen); return }
        needsLayout = true; layoutSubtreeIfNeeded(); guard expanded, animate else { return }; animateOverflow(from: 1, to: 0)
        NSAnimationContext.runAnimationGroup({ $0.duration = Self.controlsDuration; $0.timingFunction = CAMediaTimingFunction(name: .easeOut); animateTitle(to: layoutState, view: title) }) {
            [weak self] in MainActor.assumeIsolated { self?.finishTitleTransition(generation: gen) }
        }
        for b in toolbarButtons where !b.isHidden && isRightControl(b) && b !== overflowButton {
            guard let layer = b.layer else { continue }
            let slide = CABasicAnimation(keyPath: "transform.translation.x"); slide.fromValue = (prevFrames[ObjectIdentifier(b)]?.midX ?? origin) - b.frame.midX; slide.toValue = 0
            slide.duration = Self.controlsDuration; slide.timingFunction = CAMediaTimingFunction(name: .easeOut); layer.add(slide, forKey: "oriel.controlReveal")
            if newlyVisible.contains(where: { $0 === b }) { let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 0; fade.toValue = 1; fade.duration = Self.controlsDuration; layer.add(fade, forKey: "oriel.controlFade") }
        }
    }

    private func animateControlsClosed(title: NSView, generation: Int) {
        let target = makeLayout(height: isFolded ? expandedHeight : bounds.height, expanded: false)
        let dests: [(ChromeButton, CGRect)] = [(foldButton, target.fold), (edgeRevealButton, target.edgeReveal), (spacesButton, target.spaces), (windowButton, target.window), (lockButton, target.lock)]
        controlsCollapsing = true; overflowButton.frame = target.overflow; overflowButton.isHidden = false; animateOverflow(from: 0, to: 1)
        NSAnimationContext.runAnimationGroup({
            $0.duration = Self.controlsDuration; $0.timingFunction = CAMediaTimingFunction(name: .easeIn); animateTitle(to: target, view: title)
            for (b, d) in dests where !b.isHidden { b.animator().frame = d.isEmpty ? CGRect(x: target.overflow.midX - b.frame.width / 2, y: 0, width: b.frame.width, height: b.frame.height) : d; if d.isEmpty { b.animator().alphaValue = 0 } }
        }) { [weak self] in
            MainActor.assumeIsolated { guard let self, self.controlsGeneration == generation, !self.controlsExpanded else { return }; self.controlsCollapsing = false; self.finishTitleTransition(generation: generation); dests.forEach { $0.0.alphaValue = 1 } }
        }
    }

    private func cancelControlsClose() { controlsCloseTimer?.invalidate(); controlsCloseTimer = nil }
    private func scheduleControlsClose() {
        guard controlsExpanded, !settingsPanelOpen else { return }; cancelControlsClose()
        controlsCloseTimer = Timer.common(interval: 0.18) { [weak self] in
            guard let self else { return }; controlsCloseTimer = nil; guard !settingsPanelOpen, let window else { return }
            let p = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            let r = [layoutState.fold, layoutState.edgeReveal, layoutState.spaces, layoutState.window, layoutState.lock, layoutState.overflow].filter { !$0.isEmpty }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -4, dy: -5)
            if !r.contains(p) { setControlsExpanded(false) }
        }
    }

    @objc private func switcherPressed() { presentTabMenu(from: tabSwitcher) }
    private func presentTabMenu(from anchor: NSView) { guard !isLocked, !tabs.isEmpty else { return }; makeTabMenu().popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: anchor.bounds.maxY + 2), in: anchor) }
    func makeTabMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        menu.add(windowName.stringValue.isEmpty ? L("小窗") : windowName.stringValue, enabled: false); menu.addItem(.separator())
        tabs.forEach { menu.add($0.title, target: self, action: #selector(tabMenuSelected(_:)), tag: $0.number, state: $0.number == selectedTab ? .on : .off) }
        menu.addItem(.separator()); menu.add(L("关闭当前页签"), target: self, action: #selector(tabMenuClosed(_:)), tag: selectedTab, enabled: !isLocked && tabs.contains { $0.number == selectedTab })
        return menu
    }
    @objc private func tabMenuSelected(_ sender: NSMenuItem) { tabStrip.select(sender.tag) }
    @objc private func tabMenuClosed(_ sender: NSMenuItem) { if !isLocked, tabs.contains(where: { $0.number == sender.tag }) { closeTabAction(sender.tag) } }
    static func lockControlFrame(for width: CGFloat) -> NSRect { ChromeLayout.lockFrame(forWidth: width) }
    static func makeLockRecoveryControl(unlock: @escaping () -> Void) -> ChromeButton {
        let b = ChromeButton(symbol: .lock, label: L("取消穿透")) { _ in unlock() }
        b.frame = NSRect(x: 0, y: 0, width: 28, height: 28); b.setActive(true, label: L("取消穿透")); b.toolTip = L("取消穿透"); return b
    }
    func dismissTooltip() { hoverTimer?.invalidate(); hoverTimer = nil; hoveredButton = nil; hoverTip.isHidden = true }
    private func scheduleTooltip(for button: ChromeButton) {
        dismissTooltip(); guard button.isEnabled else { return }; hoveredButton = button
        hoverTimer = Timer.common(interval: 0.3) { [weak self, weak button] in
            guard let self, let button, button.isEnabled, hoveredButton === button, !button.isHidden, window?.isVisible == true,
                  let text = button.hintText else { return }
            hoverTimer = nil; let sz = hoverTip.configure(text, maxWidth: bounds.width - 8), inset = min(8, max(0, (bounds.width - sz.width) / 2))
            hoverTip.frame = NSRect(x: min(max(inset, button.frame.midX - sz.width / 2), bounds.width - sz.width - inset), y: 30, width: sz.width, height: sz.height); hoverTip.isHidden = false
        }
    }
}

@MainActor private final class FlippedView: NSView { override var isFlipped: Bool { true } }
@MainActor private final class WindowNameLabel: NSTextField {
    var onRename: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onRename?() } else { nextResponder?.mouseDown(with: event) } }
    override func mouseDragged(with event: NSEvent) { nextResponder?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }
}

@MainActor
final class ChromeTooltipView: NSView {
    private let label = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); wantsLayer = true; layer?.cornerRadius = 5
        label.font = .systemFont(ofSize: 11); label.alignment = .center; label.maximumNumberOfLines = 1
        label.cell?.wraps = false; label.cell?.usesSingleLineMode = true; label.lineBreakMode = .byClipping; addSubview(label); setAccessibilityElement(false); refreshAppearance()
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }
    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = (dark ? OrielPalette.surface : OrielPalette.ink).withAlphaComponent(0.96).cgColor
            layer?.borderWidth = dark ? 0.5 : 0; layer?.borderColor = dark ? OrielPalette.border.withAlphaComponent(0.45).cgColor : nil; label.textColor = dark ? OrielPalette.ink : .white
        }
    }
    func configure(_ text: String, maxWidth: CGFloat) -> NSSize {
        label.stringValue = text
        // 按单行实际宽度排版，窄窗只收紧留白，避免最后一个字被截掉。
        let size = label.cell?.cellSize ?? label.intrinsicContentSize
        let w = ceil(size.width), h = ceil(size.height)
        let padding = min(8, max(0, floor((maxWidth - w) / 2)))
        label.frame = NSRect(x: padding, y: 5, width: w, height: h)
        return NSSize(width: w + 2 * padding, height: h + 10)
    }
}

@MainActor
final class ChromeButton: NSButton {
    private let symbol: ChromeSymbol, onPress: (NSView) -> Void
    private var tracking: NSTrackingArea?, hovered = false, active = false
    var restingOpacity: CGFloat = 1 { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    var iconOpacity: CGFloat { hovered && isEnabled ? 1 : restingOpacity }
    var onHover: ((Bool) -> Void)?
    var hintText: String? {
        switch symbol {
        case .close: L("关闭")
        case .minus: L("隐藏")
        case .add: L("新建页签")
        case .fold: active ? L("保持展开") : L("悬停展开")
        case .eye: active ? L("保持显示") : L("边缘唤醒")
        case .spaces: active ? L("仅当前桌面") : L("所有桌面")
        case .lock where !active: L("点击穿透")
        default: nil
        }
    }
    var isWindowControl: Bool { symbol == .minus || symbol == .close }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    fileprivate init(symbol: ChromeSymbol, label: String, action: @escaping (NSView) -> Void) {
        self.symbol = symbol; onPress = action; super.init(frame: .zero)
        title = ""; isBordered = false; setButtonType(.momentaryChange); target = self; self.action = #selector(pressed)
        setLabel(label); focusRingType = .none
    }
    required init?(coder: NSCoder) { nil }
    func setActive(_ value: Bool, label: String) { if active != value { active = value; needsDisplay = true }; setAccessibilityValue(value ? L("已开启") : L("已关闭")); setLabel(label) }
    fileprivate func setLabel(_ text: String) { setAccessibilityLabel(text); setAccessibilityHelp(text) }
    @objc private func pressed() { onHover?(false); onPress(self) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTracking(&tracking, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]) }
    override func mouseEntered(with e: NSEvent) { hovered = true; needsDisplay = true; onHover?(true) }
    override func mouseExited(with e: NSEvent) { hovered = false; needsDisplay = true; onHover?(false) }
    override func becomeFirstResponder() -> Bool { let r = super.becomeFirstResponder(); needsDisplay = true; return r }
    override func resignFirstResponder() -> Bool { let r = super.resignFirstResponder(); needsDisplay = true; return r }

    override func draw(_ dirtyRect: NSRect) {
        let opacity = iconOpacity; guard opacity > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState(); ctx.setAlpha(opacity); ctx.beginTransparencyLayer(auxiliaryInfo: nil); defer { ctx.endTransparencyLayer(); ctx.restoreGState() }
        if isWindowControl {
            let closing = symbol == .close, fill = isEnabled ? (closing ? NSColor(srgbRed: 1, green: 95 / 255, blue: 87 / 255, alpha: 1) : NSColor(srgbRed: 254 / 255, green: 188 / 255, blue: 46 / 255, alpha: 1)) : ChromePalette.disabled
            let circle = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 5, y: bounds.midY - 5, width: 10, height: 10))
            (isEnabled && isHighlighted ? (fill.blended(withFraction: 0.15, of: .black) ?? fill) : fill).setFill(); circle.fill()
            (fill.blended(withFraction: 0.18, of: .black) ?? fill).setStroke(); circle.lineWidth = 0.7; circle.stroke()
            if isEnabled && (hovered || isHighlighted) { symbol.draw(in: NSRect(x: bounds.midX - 3.5, y: bounds.midY - 3.5, width: 7, height: 7), color: closing ? NSColor(srgbRed: 0.48, green: 0.08, blue: 0.04, alpha: 1) : NSColor(srgbRed: 0.55, green: 0.32, blue: 0.02, alpha: 1)) }
        } else {
            if isEnabled && !active && (hovered || isHighlighted) { (isHighlighted ? ChromePalette.pressed : ChromePalette.hover).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 3), xRadius: 4, yRadius: 4).fill() }
            let tint = isEnabled && active ? OrielPalette.accent : (isEnabled ? ChromePalette.ink : ChromePalette.disabled)
            (symbol == .fold && active ? ChromeSymbol.unfold : symbol).draw(in: NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14), color: tint)
        }
        if window?.firstResponder === self { OrielPalette.accent.setStroke(); let f = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5); f.lineWidth = 1.5; f.stroke() }
    }
}

@MainActor
enum ChromeSymbol: Equatable {
    case add, fold, unfold, eye, spaces, settings, lock, more, minus, close, stocks
    func draw(in rect: NSRect, color: NSColor) {
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        let t = NSAffineTransform(); t.translateX(by: rect.minX, yBy: rect.minY); t.scaleX(by: rect.width / 20, yBy: rect.height / 20); t.concat()
        color.setStroke(); color.setFill(); let path = NSBezierPath(); path.lineWidth = 1.35; path.lineCapStyle = .round; path.lineJoinStyle = .round
        func line(_ pts: (CGFloat, CGFloat)...) { guard let first = pts.first else { return }; path.move(to: NSPoint(x: first.0, y: first.1)); pts.dropFirst().forEach { path.line(to: NSPoint(x: $0.0, y: $0.1)) } }
        func rrect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) { path.appendRoundedRect(NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r) }
        switch self {
        case .add: line((3, 10), (17, 10)); line((10, 3), (10, 17))
        case .fold: rrect(3.5, 8.5, 13, 3, 1.5); line((10, 1), (10, 6.5)); line((6.5, 3), (10, 6.5), (13.5, 3)); line((10, 19), (10, 13.5)); line((6.5, 17), (10, 13.5), (13.5, 17))
        case .unfold: line((6, 6), (3, 6), (3, 14), (6, 14)); line((14, 6), (17, 6), (17, 14), (14, 14)); line((10, 7), (10, 1)); line((6.5, 4.5), (10, 1), (13.5, 4.5)); line((10, 13), (10, 19)); line((6.5, 15.5), (10, 19), (13.5, 15.5))
        case .eye:
            path.move(to: NSPoint(x: 1, y: 10)); path.curve(to: NSPoint(x: 19, y: 10), controlPoint1: NSPoint(x: 5, y: 2), controlPoint2: NSPoint(x: 15, y: 2))
            path.curve(to: NSPoint(x: 1, y: 10), controlPoint1: NSPoint(x: 15, y: 18), controlPoint2: NSPoint(x: 5, y: 18)); path.appendOval(in: NSRect(x: 7, y: 7, width: 6, height: 6)); NSBezierPath(ovalIn: NSRect(x: 9, y: 9, width: 2, height: 2)).fill()
        case .spaces: rrect(2, 4, 11, 11, 1.5); rrect(7, 7, 11, 11, 1.5)
        case .settings: line((2, 6), (10, 6)); line((14, 6), (18, 6)); line((2, 14), (5, 14)); line((9, 14), (18, 14)); path.appendOval(in: NSRect(x: 10, y: 4, width: 4, height: 4)); path.appendOval(in: NSRect(x: 5, y: 12, width: 4, height: 4))
        case .lock: rrect(3.5, 8.5, 13, 10, 2); path.move(to: NSPoint(x: 6, y: 8.5)); path.line(to: NSPoint(x: 6, y: 6)); path.curve(to: NSPoint(x: 14, y: 6), controlPoint1: NSPoint(x: 6, y: 0.5), controlPoint2: NSPoint(x: 14, y: 0.5)); path.line(to: NSPoint(x: 14, y: 8.5)); line((10, 12), (10, 15))
        case .more: [4.5, 10.0, 15.5].forEach { NSBezierPath(ovalIn: NSRect(x: $0 - 1.25, y: 8.75, width: 2.5, height: 2.5)).fill() }
        case .minus: line((2, 10), (18, 10))
        case .close: line((4, 4), (16, 16)); line((16, 4), (4, 16))
        case .stocks: rrect(2, 1.5, 16, 17, 4); line((2.5, 6), (17.5, 6)); line((4, 14), (7, 11.5), (10, 13), (15, 8.5)); line((11.5, 8.5), (15, 8.5), (15, 12))
        }
        path.stroke()
    }
}
