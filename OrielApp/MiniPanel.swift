import AppKit
import Combine
import OrielCore
import OrielReading
import QuartzCore

@MainActor
final class MiniPanel: NSPanel, NSWindowDelegate, PageHost {
    struct Actions {
        let toggleLock: () -> Void, unlock: () -> Void, toggleAutomaticHiding: () -> Void
        var toggleAllSpaces: () -> Void = {}, recover: () -> Void = {}
        let hide: () -> Void, close: () -> Void, frameChanged: (CGRect) -> Void, geometryInteractionChanged: (GeometryInteraction?) -> Void
        var toggleAutomaticFolding: () -> Void = {}, renameWindow: () -> Void = {}
        var noteIsOpenElsewhere: (UUID) -> Bool = { _ in false }, focusNoteElsewhere: (UUID) -> Bool = { _ in false }
        var transparencyRecoveryChanged: (Bool) -> Void = { _ in }
        var selectedTitleChanged: () -> Void = {}
    }
    enum GeometryInteraction: Equatable { case dragging, resizing }

    let actions: Actions, pages: PageFactory, windowTabs = WindowTabs()
    private(set) var chrome: MiniWindowChromeView!, currentState: WindowSnapshot?, geometryInteraction: GeometryInteraction?, isDisposed = false
    var selected: WindowTab { windowTabs.selected }
    var presented: TabPage?, noteChanges: AnyCancellable?, noteRefreshPending = false
    weak var hoveredResizeHandle: PanelResizeHandle?
    private var titleDrag: (frame: NSRect, anchor: NSPoint, pointer: NSPoint)?
    private var resizeStart: (frame: NSRect, pointer: NSPoint)?, dragCompletionTimer: Timer?, lockRecoveryPanel: LockRecoveryPanel?
    private let settingsPanel = WindowSettingsPanel()
    private var settingsCloseTimer: Timer?, backgroundOpacity = 0.75, contentOpacity = 0.75
    private var emphasis: WindowGroupController.Emphasis = .normal, revealingToolbar = false
    private var lastSelectedTitle: String?
    private var trackingMenus = Set<ObjectIdentifier>(), applyingPresentationFrame = false, expandedMinimumHeight: CGFloat = 90
    private static let slideKey = "oriel.screenEdgeSlide"
    private var slideGeneration = 0

    var bodyFrame: NSRect {
        let body = convertToScreen(chrome.convert(chrome.bounds, to: nil))
        guard let state = currentState, state.isFolded else { return body }
        return NSRect(x: body.minX, y: state.foldingEdge == .bottom ? body.minY : body.maxY - state.frame.height, width: body.width, height: state.frame.height)
    }
    var dragPointer: CGPoint? { titleDrag?.pointer }
    var presentationScreen: NSScreen? {
        if let pointer = dragPointer, let display = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            return display
        }
        let body = convertToScreen(chrome.convert(chrome.bounds, to: nil))
        let y = currentState?.isFolded == true ? body.midY : (currentState?.foldingEdge == .bottom ? body.minY + 14 : body.maxY - 14)
        return NSScreen.screens.first { $0.frame.contains(NSPoint(x: body.midX, y: y)) } ?? screen ?? NSScreen.main
    }
    var hasEditingFocus: Bool { isKeyWindow && firstResponder.flatMap { selected.current?.hasEditingFocus($0) } == true }
    var keepsWindowVisible: Bool { attachedSheet != nil || settingsPanel.isVisible || selected.current?.keepsWindowVisible == true || !trackingMenus.isEmpty }
    var canManageTabs: Bool { !isDisposed && isVisible && currentState?.isVisible == true && currentState?.isLocked == false }
    var hostWindow: NSPanel { self }
    var isGeometryInteracting: Bool { geometryInteraction != nil }

    init(frame: CGRect, library: NovelLibrary, watchlist: StockWatchlist, preferences: AppPreferences, notes: NotesWorkspace = .shared, actions: Actions) {
        self.actions = actions; pages = PageFactory(library: library, watchlist: watchlist, notes: notes)
        backgroundOpacity = preferences.backgroundOpacity; contentOpacity = preferences.contentOpacity
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        // 点击小窗任意位置都接管键盘（仍不激活 App），否则 ⌘Q 等系统快捷键会落到下方的前台应用。
        title = L("Oriel 迷你窗"); configureFloating(); becomesKeyOnlyIfNeeded = false; isMovable = true; isMovableByWindowBackground = false; acceptsMouseMovedEvents = true
        contentMinSize = CGSize(width: min(frame.width, 120), height: min(frame.height, 90)); expandedMinimumHeight = contentMinSize.height
        chrome = MiniWindowChromeView(actions: .init(
            addTab: { [weak self] in self?.addTab() }, selectTab: { [weak self] in self?.selectTab(number: $0) },
            moveTab: { [weak self] n, i in self?.moveTab(number: n, to: i) }, closeTab: { [weak self] in self?.closeTab(number: $0) },
            openPage: { [weak self] in self?.openPage($0) },
            dropNovel: { [weak self] urls in guard let self, canManageTabs else { return false }; openPage(.novel); (selected.current as? NovelPage)?.openFiles(urls); return true },
            renameWindow: actions.renameWindow, windowSettings: { [weak self] in self?.showSettings(from: $0) },
            settingsHover: { [weak self] in self?.settingsHoverChanged($0) }, toggleFolding: actions.toggleAutomaticFolding,
            toggleAutomaticHiding: actions.toggleAutomaticHiding, toggleAllSpaces: actions.toggleAllSpaces,
            toggleLock: actions.toggleLock, hide: actions.hide, close: actions.close, drag: { [weak self] in self?.handleTitleDrag($0) }))
        let shadow = PanelShadowView(frame: NSRect(origin: .zero, size: frame.size))
        shadow.wantsLayer = true
        contentView = shadow; chrome.frame = shadow.bodyRect; shadow.chrome = chrome; shadow.addSubview(chrome); shadow.installResizeHandles()
        applyTransparency(); refreshTabs(); showHome(); delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(menuBegan(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEnded(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityDisplayChanged(_:)), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// Reduce Transparency / Increase Contrast changed: re-apply opacity with the accessibility floor.
    @objc private func accessibilityDisplayChanged(_ n: Notification) { guard !isDisposed else { return }; applyTransparency() }

    @objc private func menuBegan(_ n: Notification) {
        if let m = n.object as? NSMenu, canManageTabs, !trackingMenus.isEmpty || frame.contains(NSEvent.mouseLocation) { trackingMenus.insert(ObjectIdentifier(m)) }
    }
    @objc private func menuEnded(_ n: Notification) { if let m = n.object as? NSMenu { trackingMenus.remove(ObjectIdentifier(m)) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, event.charactersIgnoringModifiers?.lowercased() == "q" {
            NSApp.terminate(nil); return true  // 走 applicationShouldTerminate，CloseGuard 照常确认
        }
        return handleTabKeyEquivalent(event) || super.performKeyEquivalent(with: event)
    }
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    func setAppearsOnAllSpaces(_ enabled: Bool) {
        guard !isDisposed else { return }
        if enabled { collectionBehavior.insert(.canJoinAllSpaces) } else { collectionBehavior.remove(.canJoinAllSpaces) }
        chrome.setAppearsOnAllSpaces(enabled); lockRecoveryPanel?.collectionBehavior = collectionBehavior
    }
    func setWindowName(_ name: String) { title = "Oriel · \(name)"; chrome.setWindowName(name) }
    func relocalize(name: String) { setWindowName(name); chrome.relocalize(); refreshTabs() }
    func cancelGeometryInteraction() { finishGeometryInteraction(reportFinalFrame: false, notify: false) }
    func prepareForFolding() { selected.current?.commitEditing(); makeFirstResponder(nil) }

    func apply(_ state: WindowSnapshot) {
        guard !isDisposed else { return }
        let previous = currentState
        currentState = state; presented?.windowVisibilityChanged(state.isVisible); if !state.isVisible { chrome?.dismissTooltip() }
        if state.isLocked || !state.isVisible {
            pages.library.flushPlaces(); if let sheet = attachedSheet { endSheet(sheet, returnCode: .cancel) }
            hoveredResizeHandle?.releaseCursor(); presented?.windowWillConceal(); if hasEditingFocus { makeFirstResponder(nil) }
            settingsPanel.performClose(nil); cancelGeometryInteraction()
        }
        if (state.isLocked || !state.isVisible) && isKeyWindow { resignKey() }
        ignoresMouseEvents = state.isLocked || !state.isVisible; alphaValue = state.opacity * (emphasis == .dimmed ? 0.22 : 1)
        applyPresentationFrame(state); updateToolbar()
        updateVisibility(state, from: previous)
        synchronizeLockRecovery()
    }

    // Slide inside the panel's bounds. Moving the NSWindow offscreen would spill onto
    // an adjacent display and feed intermediate frames back into the drag controller.
    private func updateVisibility(_ state: WindowSnapshot, from previous: WindowSnapshot?) {
        let layer = contentView?.layer
        let sliding = layer?.animation(forKey: Self.slideKey) != nil
        guard sliding || previous?.isVisible != state.isVisible || isVisible != state.isVisible else { return }
        let interrupted = sliding ? layer?.presentation()?.transform : nil
        slideGeneration += 1
        layer?.removeAnimation(forKey: Self.slideKey)
        if let layer, let previous, let edge = state.dockedEdge, previous.isVisible != state.isVisible,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let offset: CGPoint = switch edge {
            case .left: CGPoint(x: -frame.width, y: 0)
            case .right: CGPoint(x: frame.width, y: 0)
            case .top: CGPoint(x: 0, y: frame.height)
            case .bottom: CGPoint(x: 0, y: -frame.height)
            }
            let concealed = CATransform3DMakeTranslation(offset.x, offset.y, 0)
            let start = CATransform3DMakeTranslation(previous.frame.minX - state.frame.minX, previous.frame.minY - state.frame.minY, 0)
            let slide = CABasicAnimation(keyPath: "transform")
            slide.fromValue = interrupted ?? (state.isVisible ? concealed : start)
            slide.toValue = state.isVisible ? CATransform3DIdentity : concealed
            slide.duration = 0.18; slide.timingFunction = CAMediaTimingFunction(name: state.isVisible ? .easeOut : .easeIn)
            slide.fillMode = .forwards; slide.isRemovedOnCompletion = false
            let generation = slideGeneration
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isDisposed, self.slideGeneration == generation else { return }
                    if !state.isVisible { self.orderOut(nil) }
                    self.contentView?.layer?.removeAnimation(forKey: Self.slideKey)
                    self.synchronizeLockRecovery()
                }
            }
            layer.add(slide, forKey: Self.slideKey)
            CATransaction.commit()
        } else if !state.isVisible && isVisible {
            orderOut(nil)
        }
        if state.isVisible && !isVisible { orderFrontRegardless() }
    }

    private func applyPresentationFrame(_ state: WindowSnapshot) {
        applyingPresentationFrame = true; defer { applyingPresentationFrame = false }
        if state.isFolded { chrome.setFolded(true) }
        contentMinSize.height = state.isFolded ? min(expandedMinimumHeight, 36) : expandedMinimumHeight
        let target = state.presentationFrame.insetBy(dx: -4, dy: -4); if frame != target { setFrame(target, display: state.isVisible) }
        if !state.isFolded { chrome.setFolded(false) }
    }

    // Only the constrained position from the controller should reach AppKit during
    // title drags and docking. Reject external moves as well as resize requests.
    private var protectsFrameFromTiling: Bool { geometryInteraction == .dragging || currentState?.dockedEdge != nil }

    private func acceptsFrame(_ proposed: NSRect) -> Bool {
        guard !applyingPresentationFrame, geometryInteraction != .resizing, protectsFrameFromTiling, let state = currentState else { return true }
        return proposed == state.presentationFrame.insetBy(dx: -4, dy: -4)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        guard acceptsFrame(frameRect) else { return }
        super.setFrame(frameRect, display: flag)
    }

    // NSWindow still checks these two AX attributes separately, before setAccessibilityFrame.
    // Otherwise the position half of a tile can move the drag to a different screen edge.
    @available(macOS, deprecated: 10.10)
    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        if (attribute == .position || attribute == .size), Thread.isMainThread,
           MainActor.assumeIsolated({ protectsFrameFromTiling }) { return false }
        return super.accessibilityIsAttributeSettable(attribute)
    }

    func dispose() {
        guard !isDisposed else { return }; isDisposed = true; cancelSettingsClose(); noteChanges = nil
        contentView?.layer?.removeAnimation(forKey: Self.slideKey)
        if let sheet = attachedSheet { endSheet(sheet, returnCode: .cancel) }
        NotificationCenter.default.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        trackingMenus.removeAll(); hoveredResizeHandle?.releaseCursor(); presented = nil
        settingsPanel.performClose(nil); settingsPanel.contentViewController = nil; delegate = nil
        cancelGeometryInteraction(); hideLockRecovery(); lockRecoveryPanel?.close(); lockRecoveryPanel = nil
        windowTabs.dispose(); contentView = nil; chrome = nil; orderOut(nil); close()
    }

    private func handleTitleDrag(_ event: NSEvent) {
        guard !isDisposed, !ignoresMouseEvents, isVisible else { return }
        let pointer = convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .leftMouseDown:
            guard geometryInteraction == nil else { return }
            beginGeometryInteraction(.dragging)
            guard !isDisposed, geometryInteraction == .dragging else { return }
            titleDrag = (bodyFrame, pointer, pointer)
            // Fall back to button state if a system interaction consumes mouseUp.
            guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
            dragCompletionTimer = Timer.common(interval: 0.1, repeats: true) { [weak self] in
                guard let self, geometryInteraction == .dragging else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 || ignoresMouseEvents || !isVisible { finishGeometryInteraction() }
            }
        case .leftMouseDragged, .leftMouseUp:
            guard let drag = titleDrag else { return }
            titleDrag?.pointer = pointer
            if event.type == .leftMouseDragged || drag.pointer != drag.anchor {
                // Let the controller constrain the proposed frame before AppKit draws it.
                actions.frameChanged(drag.frame.offsetBy(dx: pointer.x - drag.anchor.x, dy: pointer.y - drag.anchor.y))
            }
            if event.type == .leftMouseUp { finishGeometryInteraction() }
        default: break
        }
    }

    func startEdgeResize(_ event: NSEvent) {
        guard !isDisposed, isVisible, !ignoresMouseEvents, geometryInteraction == nil, currentState?.isFolded != true else { return }
        resizeStart = (frame, convertPoint(toScreen: event.locationInWindow)); beginGeometryInteraction(.resizing)
    }

    func dragEdge(_ edge: PanelResizeEdge, event: NSEvent) {
        guard let start = resizeStart else { return }
        let p = convertPoint(toScreen: event.locationInWindow), dx = p.x - start.pointer.x, dy = p.y - start.pointer.y; var r = start.frame
        if edge.contains(.left) { r.size.width = max(contentMinSize.width, start.frame.width - dx); r.origin.x = start.frame.maxX - r.width }
        else if edge.contains(.right) { r.size.width = max(contentMinSize.width, start.frame.width + dx) }
        if edge.contains(.bottom) { r.size.height = max(contentMinSize.height, start.frame.height - dy); r.origin.y = start.frame.maxY - r.height }
        else if edge.contains(.top) { r.size.height = max(contentMinSize.height, start.frame.height + dy) }
        if r != frame { setFrame(r, display: true) }
    }

    func endEdgeResize() { if resizeStart != nil { finishGeometryInteraction() } }
    private func geometryDidChange() {
        guard !isDisposed else { return }
        // Native move/resize notifications can also arrive without calling setFrame(_:display:).
        if !acceptsFrame(frame), let state = currentState { applyPresentationFrame(state); return }
        positionLockRecovery()
        if !applyingPresentationFrame { actions.frameChanged(bodyFrame) }
    }
    func windowDidMove(_ notification: Notification) { geometryDidChange() }
    func windowDidResize(_ notification: Notification) { geometryDidChange() }
    func windowWillStartLiveResize(_ notification: Notification) { if !isDisposed, !ignoresMouseEvents, isVisible { beginGeometryInteraction(.resizing) } }
    func windowDidEndLiveResize(_ notification: Notification) { if !isDisposed, geometryInteraction == .resizing { finishGeometryInteraction() } }

    private func beginGeometryInteraction(_ interaction: GeometryInteraction) {
        guard geometryInteraction == nil else { return }; presented?.dismissPopovers(); geometryInteraction = interaction; actions.geometryInteractionChanged(interaction)
    }
    private func finishGeometryInteraction(reportFinalFrame: Bool = true, notify: Bool = true) {
        resizeStart = nil; dragCompletionTimer?.invalidate(); dragCompletionTimer = nil; guard geometryInteraction != nil else { return }
        defer { titleDrag = nil }
        if reportFinalFrame { geometryDidChange() }
        geometryInteraction = nil; if notify { actions.geometryInteractionChanged(nil) }
    }
    func updateToolbar() { chrome?.update(isLocked: currentState?.isLocked ?? false, automaticHiding: currentState?.automaticHiding ?? false, automaticFolding: currentState?.automaticFolding ?? false) }

    private func synchronizeLockRecovery() {
        guard currentState?.isLocked == true, currentState?.isVisible == true, isVisible,
              contentView?.layer?.animation(forKey: Self.slideKey) == nil else { hideLockRecovery(); return }
        if lockRecoveryPanel == nil { lockRecoveryPanel = LockRecoveryPanel { [weak self] in guard let self, !isDisposed, currentState?.isLocked == true, currentState?.isVisible == true else { return }; actions.unlock() } }
        guard let recovery = lockRecoveryPanel else { return }
        recovery.collectionBehavior = collectionBehavior; positionLockRecovery(); recovery.alphaValue = alphaValue; recovery.button.restingOpacity = chrome.lockControlOpacity
        if recovery.parent == nil { addChildWindow(recovery, ordered: .above) }; if !recovery.isVisible { recovery.orderFrontRegardless() }
    }
    private func positionLockRecovery() { lockRecoveryPanel?.setFrame(convertToScreen(chrome.convert(MiniWindowChromeView.lockControlFrame(for: chrome.bounds.width), to: nil)), display: true) }
    private func hideLockRecovery() { guard let recovery = lockRecoveryPanel else { return }; recovery.orderOut(nil); if recovery.parent != nil { removeChildWindow(recovery) } }

    func applyDefaults(_ preferences: AppPreferences) {
        guard !isDisposed else { return }
        cancelGeometryInteraction(); settingsPanel.performClose(nil); revealingToolbar = false
        backgroundOpacity = preferences.backgroundOpacity; contentOpacity = preferences.contentOpacity; applyTransparency()
        actions.transparencyRecoveryChanged(max(backgroundOpacity, contentOpacity) <= 0.05)
        if let vis = (screen ?? NSScreen.main)?.visibleFrame {
            let w = min(preferences.width, vis.width), h = min(preferences.height, vis.height), exp = currentState?.frame.insetBy(dx: -4, dy: -4) ?? frame
            actions.frameChanged(NSRect(x: min(max(exp.minX, vis.minX), vis.maxX - w), y: min(max(exp.maxY - h, vis.minY), vis.maxY - h), width: w, height: h).insetBy(dx: 4, dy: 4))
        }
    }

    func setEmphasis(_ emphasis: WindowGroupController.Emphasis) {
        guard !isDisposed, self.emphasis != emphasis else { return }; self.emphasis = emphasis
        alphaValue = (currentState?.opacity ?? 1) * (emphasis == .dimmed ? 0.22 : 1)
        (contentView as? PanelShadowView)?.highlighted = emphasis == .highlighted; applyTransparency()
        if emphasis == .highlighted && isVisible { orderFrontRegardless() }; synchronizeLockRecovery()
    }
    private func applyTransparency() {
        let hi = emphasis == .highlighted, background = OrielPalette.effectiveOpacity(backgroundOpacity), content = OrielPalette.effectiveOpacity(contentOpacity)
        (contentView as? PanelShadowView)?.shadowStrength = background
        chrome.setContentOpacity(background: hi ? max(0.9, background) : background, content: hi ? max(0.9, content) : content, revealToolbar: revealingToolbar)
        lockRecoveryPanel?.button.restingOpacity = chrome.lockControlOpacity
    }

    func revealTransparencySettings() { revealingToolbar = true; applyTransparency(); if !settingsPanel.isVisible { showSettings(from: chrome.windowButton) } }
    private func settingsHoverChanged(_ entered: Bool) { if entered { cancelSettingsClose(); showSettings(from: chrome.windowButton) } else { scheduleSettingsClose() } }
    private func cancelSettingsClose() { settingsCloseTimer?.invalidate(); settingsCloseTimer = nil }
    private func scheduleSettingsClose() {
        guard settingsPanel.isVisible else { return }; cancelSettingsClose()
        settingsCloseTimer = Timer.common(interval: 0.18) { [weak self] in
            guard let self, settingsPanel.isVisible else { return }; settingsCloseTimer = nil
            if NSEvent.pressedMouseButtons != 0 { scheduleSettingsClose(); return }
            let ptr = NSEvent.mouseLocation, btn = chrome.windowButton, btnRect = convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -4, dy: -6)
            if !btnRect.contains(ptr) && !settingsPanel.frame.insetBy(dx: -4, dy: -6).contains(ptr) { settingsPanel.performClose(nil) }
        }
    }

    private func showSettings(from sender: NSView) {
        guard !isDisposed, currentState?.isLocked != true else { return }; cancelSettingsClose(); guard !settingsPanel.isVisible else { return }
        chrome.dismissTooltip()
        settingsPanel.onPointerEntered = { [weak self] in self?.cancelSettingsClose() }; settingsPanel.onPointerExited = { [weak self] in self?.scheduleSettingsClose() }
        settingsPanel.onDismiss = { [weak self] in
            guard let self else { return }; cancelSettingsClose(); chrome.setSettingsPanelOpen(false); guard !isDisposed else { return }; revealingToolbar = false; applyTransparency()
        }
        settingsPanel.contentViewController = WindowSettingsController(background: backgroundOpacity, content: contentOpacity) { [weak self] bg, fg in
            guard let self, !isDisposed else { return }; backgroundOpacity = bg; contentOpacity = fg; applyTransparency(); actions.transparencyRecoveryChanged(max(bg, fg) <= 0.05)
        }
        chrome.setSettingsPanelOpen(true); chrome.layoutSubtreeIfNeeded(); settingsPanel.show(below: sender)
        if !settingsPanel.isVisible { chrome.setSettingsPanelOpen(false) }
    }

    private var tabs: [WindowTab] { windowTabs.tabs }
    func showHome() { chrome.showHome() }
    func addTab() { if canManageTabs { activate(windowTabs.add()) } }
    func selectTab(number: Int) { if canManageTabs, let t = windowTabs.tab(number: number) { activate(t) } }
    func moveTab(number: Int, to index: Int) { if canManageTabs, windowTabs.move(number: number, to: index) { refreshTabs() } }
    func containsNote(_ id: UUID) -> Bool { tabs.contains { $0.notes?.noteID == id } }
    func revealNote(_ id: UUID) { if canManageTabs, let tab = tabs.first(where: { $0.notes?.noteID == id }) { showNotes(in: tab) } }
    func isPresenting(_ page: TabPage) -> Bool { !isDisposed && presented === page }
    func pageTitleChanged(_ page: TabPage) { if !isDisposed { refreshTabs() } }
    func noteIsOpenElsewhere(_ id: UUID) -> Bool { tabs.contains { $0.notes?.noteID == id } || actions.noteIsOpenElsewhere(id) }
    func refreshTabs() {
        guard !isDisposed else { return }; if !tabs.contains(where: { $0.notes != nil }) { noteChanges = nil }
        chrome.setTabs(tabs.map { ChromeTab(number: $0.number, title: $0.title, kind: $0.page) }, selected: selected.number)
        let title = selected.title
        if title != lastSelectedTitle {
            let initial = lastSelectedTitle == nil
            lastSelectedTitle = title
            if !initial { actions.selectedTitleChanged() }
        }
    }

    private func observeNoteTitles() {
        guard noteChanges == nil else { return }
        noteChanges = pages.notes.objectWillChange.sink { [weak self] in
            guard let self, !isDisposed, !noteRefreshPending else { return }; noteRefreshPending = true
            DispatchQueue.main.async { [weak self] in self?.noteRefreshPending = false; self?.refreshTabs() }
        }
    }

    var resourceSources: WindowResourceSources {
        var sources = WindowResourceSources(), books = Set<String>()
        for tab in tabs {
            for page in tab.pages.values {
                if let t = page as? TerminalPage, t.shellPID > 0 { sources.terminalPIDs.append(t.shellPID) }
                else if let b = page as? BrowserPage, let pid = b.webProcessID { sources.webPIDs.append(pid) }
                else if let n = page as? NovelPage, let id = n.bookID, books.insert(id).inserted { sources.textBytes += n.retainedTextBytes }
            }
        }
        return sources
    }
    var pendingActivities: [CloseGuard.Activity] { tabs.flatMap(\.pendingActivities) }

    func requestClose(tab: WindowTab? = nil, approved: Set<CloseGuard.Activity.ID> = [], proceed: @escaping () -> Void) {
        guard !isDisposed else { return }
        if let tab { guard canManageTabs, windowTabs.tab(number: tab.number) === tab else { return } }
        let decision = CloseGuard.decision(approved: approved, pending: {
            tab?.pendingActivities ?? pendingActivities
        }, saveNotes: {
            let targets = tab.map { [$0] } ?? tabs
            return pages.notes.confirmCanClose(documentIDs: Set(targets.compactMap { $0.notes?.noteID }))
        })
        switch decision {
        case .cancel: return
        case .allow: proceed()
        case .confirm(let message, let ids):
            guard attachedSheet == nil else { return }
            if currentState?.isVisible != true || currentState?.isLocked == true { actions.recover() }
            makeKeyAndOrderFront(nil)
            let alert = NSAlert.make(message.title, message.message, buttons: [message.button, L("取消")], destructive: true)
            alert.beginSheetModal(for: self) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                // AppKit still has the old sheet attached during this callback.
                DispatchQueue.main.async { [weak self] in self?.requestClose(tab: tab, approved: ids, proceed: proceed) }
            }
        }
    }

    func closeTab(number: Int) {
        guard let tab = windowTabs.tab(number: number) else { return }
        requestClose(tab: tab) { [weak self] in self?.performCloseTab(number: number) }
    }

    private func performCloseTab(number: Int) {
        guard canManageTabs, let removal = windowTabs.remove(number: number) else { return }
        switch removal.next {
        case .background: removal.removed.dispose(); refreshTabs()
        case .selectNext(let next), .replacedWithHome(let next): makeFirstResponder(nil); presented = nil; removal.removed.dispose(); activate(next)
        }
    }

    private func activate(_ tab: WindowTab) {
        let page = tab.current; if presented === page { presented?.commitEditing() } else { presented?.willDeactivate() }
        makeFirstResponder(nil); windowTabs.select(tab); presented = page
        if let page {
            switch page.surface { case .terminal: chrome.showTerminal(page.view); case .reading: chrome.showReadingSurface(page.view) }
            makeKeyAndOrderFront(nil); page.didActivate(); page.windowVisibilityChanged(currentState?.isVisible == true)
        } else { showHome() }
        if tab.notes != nil { observeNoteTitles() }; refreshTabs(); updateToolbar()
    }

    func handleTabKeyEquivalent(_ event: NSEvent) -> Bool {
        guard canManageTabs, isKeyWindow, attachedSheet == nil else { return false }
        let mod = event.modifierFlags.intersection([.command, .option, .control, .shift]), key = event.charactersIgnoringModifiers?.lowercased()
        if tabs.count > 1 {
            if mod == .command, let key, let d = Int(key), let t = windowTabs.tab(forShortcutDigit: d) { activate(t); return true }
            let step: Int = switch (mod, key) {
            case (.control, _) where event.keyCode == 48: 1
            case ([.control, .shift], _) where event.keyCode == 48: -1
            case ([.command, .shift], "]"), ([.command, .shift], "}"): 1
            case ([.command, .shift], "["), ([.command, .shift], "{"): -1
            default: 0
            }
            if step != 0, let t = windowTabs.neighbor(step: step) { activate(t); return true }
        }
        if let page = selected.current, page.handleKeyEquivalent(key, modifiers: mod, event: event) { return true }
        guard mod == .command else { return false }
        switch key {
        case "t": addTab(); return true
        case "w": closeTab(number: selected.number); return true
        case "[" where selected.page != nil: goBack(); return true
        case "]" where selected.forwardPage != nil || selected.current?.handlesForward == true: goForward(); return true
        default: return false
        }
    }

    private func goBack() {
        if let page = selected.current, page.canGoBackWithin { page.goBackWithin(); return }
        selected.forwardPage = selected.page
        if let page = selected.current, page.isFinished { selected.pages[page.kind] = nil; if presented === page { presented = nil }; page.dispose(); selected.forwardPage = nil }
        selected.page = nil; activate(selected)
    }
    private func goForward() {
        if let page = selected.current, page.handlesForward { page.goForwardWithin(); return }
        if selected.page == nil, let target = selected.forwardPage { openPage(target) }
    }
    func revealUnsavedNote() {
        guard canManageTabs, let doc = pages.notes.list().first(where: { $0.isDirty && $0.errorMessage != nil }) else { return }
        if let existing = tabs.first(where: { $0.notes?.noteID == doc.id }) { showNotes(in: existing) }
        else { addTab(); openPage(.notes); if let page = selected.notes { openNote(doc, from: page) } }
    }
    func showNotes(in tab: WindowTab) { tab.notes?.session.showingList = false; tab.page = .notes; activate(tab); tab.notes?.reveal() }
    func openPage(_ kind: PageKind) {
        guard canManageTabs else { return }
        let tab = selected, existing = tab.pages[kind], page = existing ?? pages.make(kind, host: self, frame: chrome.bounds)
        tab.pages[kind] = page; tab.page = kind; activate(tab); if existing == nil { page.didOpen() }
    }
    func pageFinished(_ page: TabPage) {
        guard !isDisposed, let tab = tabs.first(where: { $0.pages[page.kind] === page }) else { return }
        tab.pages[page.kind] = nil; if tab.forwardPage == page.kind { tab.forwardPage = nil }
        if tab.page == page.kind { tab.page = nil; if selected === tab { presented = nil; makeFirstResponder(nil); showHome() } }
        if selected === tab { updateToolbar() }; refreshTabs()
    }
    func openNote(_ document: NoteDocument, from page: NotesPage) {
        if actions.focusNoteElsewhere(document.id) { return }
        if let existing = tabs.first(where: { $0.notes !== page && $0.notes?.noteID == document.id }) { showNotes(in: existing) } else { page.show(document); refreshTabs() }
    }
}

private extension WindowTab {
    var notes: NotesPage? { pages[.notes] as? NotesPage }; var terminal: TerminalPage? { pages[.terminal] as? TerminalPage }
    var pendingActivities: [CloseGuard.Activity] {
        var items = (pages[.browser] as? BrowserPage)?.browser.activeDownloads ?? []
        if let terminal, let group = terminal.foregroundJobGroup {
            items.append(.init(id: .terminal(group), title: terminal.title))
        }
        return items
    }
}

@MainActor
private final class LockRecoveryPanel: NSPanel {
    let button: ChromeButton
    init(unlock: @escaping () -> Void) {
        button = MiniWindowChromeView.makeLockRecoveryControl(unlock: unlock)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 28, height: 28), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = L("取消穿透"); configureFloating(); isMovable = false; ignoresMouseEvents = false; contentView = button
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
