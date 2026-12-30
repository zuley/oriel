import AppKit
import Combine
import OrielCore

@MainActor
final class MiniWindowSession: ObservableObject, Identifiable {
    nonisolated let id: UUID
    let number: Int
    @Published private(set) var name: String
    @Published private(set) var snapshot: WindowSnapshot?
    @Published private(set) var thumbnail: NSImage?
    @Published private(set) var needsTransparencyRecovery = false
    @Published private(set) var appearsOnAllSpaces = false
    private let group: WindowGroupController, preferences: AppPreferences
    private let onClose: (UUID) -> Void, onStateChange: () -> Void, onNameChange: () -> Void
    private var panel: MiniPanel?, sampler: Timer?, pendingMotionSample: Timer?
    private var localMotionMonitor: Any?, globalMotionMonitor: Any?, sampledWindowID: UUID?, usesDefaultName = true
    private nonisolated(unsafe) var languageObserver: NSObjectProtocol?

    init(number: Int, frame: CGRect, group: WindowGroupController, library: NovelLibrary, watchlist: StockWatchlist,
         preferences: AppPreferences, notes: NotesWorkspace = .shared,
         noteIsOpenElsewhere: @escaping (UUID, UUID) -> Bool, focusNoteElsewhere: @escaping (UUID, UUID) -> Bool,
         onStateChange: @escaping () -> Void, onNameChange: @escaping () -> Void, onClose: @escaping (UUID) -> Void) {
        self.number = number; name = L("小窗"); self.group = group; self.preferences = preferences
        self.onClose = onClose; self.onStateChange = onStateChange; self.onNameChange = onNameChange
        let id = group.create(frame: frame); self.id = id
        panel = MiniPanel(frame: frame, library: library, watchlist: watchlist, preferences: preferences, notes: notes, actions: .init(
            toggleLock: { [weak self] in guard let self else { return }; setLocked(!(snapshot?.isLocked ?? false)) },
            unlock: { [weak self] in self?.setLocked(false) },
            toggleAutomaticHiding: { [weak self] in guard let self else { return }; setAutomaticHiding(!(snapshot?.automaticHiding ?? false)) },
            toggleAllSpaces: { [weak self] in guard let self else { return }; setAppearsOnAllSpaces(!appearsOnAllSpaces) },
            recover: { [weak self] in self?.recover() }, hide: { [weak self] in self?.hide() }, close: { [weak self] in self?.close() },
            frameChanged: { [weak self] in self?.windowFrameChanged($0, for: id) },
            geometryInteractionChanged: { [weak self] in self?.geometryInteractionChanged($0, for: id) },
            toggleAutomaticFolding: { [weak self] in guard let self else { return }; setAutomaticFolding(!(snapshot?.automaticFolding ?? false)) },
            renameWindow: { [weak self] in self?.requestRename() },
            noteIsOpenElsewhere: { noteIsOpenElsewhere($0, id) }, focusNoteElsewhere: { focusNoteElsewhere($0, id) },
            transparencyRecoveryChanged: { [weak self] needed in if let self, snapshot != nil { needsTransparencyRecovery = needed } }))
        panel?.setWindowName(name); needsTransparencyRecovery = max(preferences.backgroundOpacity, preferences.contentOpacity) <= 0.05
        if let panel { group.send(.frame(panel.bodyFrame), to: id) }; synchronize()
        languageObserver = NotificationCenter.default.addObserver(forName: .orielLanguageDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; if self.usesDefaultName { self.name = L("小窗") }; self.panel?.relocalize(name: self.name) }
        }
    }

    static func validatedName(_ text: String) -> String? {
        let name = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return !name.isEmpty && name.count <= 32 ? name : nil
    }
    func rename(_ text: String) { guard panel != nil, let name = Self.validatedName(text), name != self.name else { return }; self.name = name; usesDefaultName = false; panel?.setWindowName(name); onNameChange() }

    private func requestRename() {
        guard let panel, snapshot?.isVisible == true, snapshot?.isLocked == false, panel.attachedSheet == nil else { return }
        panel.cancelGeometryInteraction(); geometryInteractionChanged(nil, for: id); group.send(.pointer(NSEvent.mouseLocation, editing: true), to: id); synchronize()
        let field = ValidatedField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = name; field.setAccessibilityLabel(L("窗口名称")); field.delegate = field; field.validate = { Self.validatedName($0) != nil }
        let alert = NSAlert.make(L("重命名小窗"), L("最多 32 个字"), buttons: [L("保存"), L("取消")], accessory: field)
        field.saveButton = alert.buttons[0]; alert.window.initialFirstResponder = field; panel.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: panel) { [weak self, field] in if $0 == .alertFirstButtonReturn { self?.rename(field.stringValue) } }
        field.selectText(nil)
    }

    func applyDefaults(_ preferences: AppPreferences) { panel?.applyDefaults(preferences); if snapshot?.isVisible == false { refreshThumbnail(includeHidden: true) } }
    func setEmphasis(_ emphasis: WindowGroupController.Emphasis) { panel?.setEmphasis(emphasis) }
    var resourceSources: WindowResourceSources { panel?.resourceSources ?? .init() }
    func containsNote(_ id: UUID) -> Bool { panel?.containsNote(id) ?? false }
    func revealNote(_ id: UUID) { if containsNote(id) { recover(); panel?.revealNote(id) } }
    func revealUnsavedNote() { recover(); panel?.revealUnsavedNote() }
    var busyTerminalTitles: [String] { panel?.busyTerminalTitles ?? [] }
    private func windowFrameChanged(_ frame: CGRect, for id: UUID) { guard panel != nil, group.snapshot(for: id) != nil else { return }; updateScreen(); group.send(.frame(frame), to: id); synchronize() }
    private func geometryInteractionChanged(_ interaction: MiniPanel.GeometryInteraction?, for id: UUID) {
        guard let panel, group.snapshot(for: id) != nil else { return }
        switch interaction {
        case .dragging: group.send(.beginDrag, to: id)
        case .resizing: group.send(.beginGeometry, to: id)
        case nil:
            // A deliberate drop can end ordinary input focus, but never interrupt IME composition.
            let composing = (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            group.send(.endGeometry(pointer: panel.dragPointer ?? NSEvent.mouseLocation, editing: composing || panel.keepsWindowVisible), to: id)
        }
        synchronize()
    }
    func setLocked(_ locked: Bool) { group.send(.setLocked(locked), to: id); synchronize() }
    func setAppearsOnAllSpaces(_ enabled: Bool) { guard let panel, appearsOnAllSpaces != enabled else { return }; panel.setAppearsOnAllSpaces(enabled); appearsOnAllSpaces = enabled }
    func setAutomaticHiding(_ enabled: Bool) { group.send(.automaticHiding(enabled, pointer: NSEvent.mouseLocation), to: id); synchronize() }
    func setAutomaticFolding(_ enabled: Bool) { if enabled { panel?.prepareForFolding() }; updateScreen(); group.send(.automaticFolding(enabled, pointer: NSEvent.mouseLocation), to: id); synchronize() }
    func recover() { panel?.cancelGeometryInteraction(); group.send(.recover, to: id); synchronize() }
    func findWindow() { recover(); panel?.revealTransparencySettings() }
    func hide() { group.send(.hide, to: id); synchronize() }
    func resetToDefaults() { recover(); setAppearsOnAllSpaces(false); applyDefaults(preferences); if needsTransparencyRecovery { panel?.revealTransparencySettings() }; panel?.orderFrontRegardless() }
    func showFromWorkspace() { if needsTransparencyRecovery && snapshot?.isVisible == false { findWindow() } else if snapshot?.isVisible == false { recover() } else { panel?.orderFrontRegardless() } }

    func refreshThumbnail(includeHidden: Bool = false) {
        guard let panel, (panel.isVisible || includeHidden), !panel.isDisposed, snapshot?.isFolded != true, let view = panel.chrome else { return }
        if includeHidden { view.layoutSubtreeIfNeeded() }
        let b = view.bounds; guard b.width > 0, b.height > 0 else { return }; let scale = min(2, 768 / b.width, 440 / b.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int((b.width * scale).rounded())), pixelsHigh: max(1, Int((b.height * scale).rounded())),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = b.size; view.cacheDisplay(in: b, to: rep); let img = NSImage(size: b.size); img.addRepresentation(rep); thumbnail = img
    }

    func close(endingJobs: Bool = false) {
        guard snapshot != nil, let panel else { return }
        if !endingJobs, let msg = CloseGuard.message(busy: panel.busyTerminalTitles) {
            if snapshot?.isVisible != true || snapshot?.isLocked == true { recover() }
            panel.confirmEndingJobs(msg, button: L("结束并关闭")) { [weak self] in self?.close(endingJobs: true) }; return
        }
        if panel.confirmCanClose() { dispose() }
    }
    deinit { if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) } }
    func dispose() {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver); self.languageObserver = nil }
        guard panel != nil else { return }; stopSampling(); group.send(.close, to: id); panel?.dispose(); panel = nil
        thumbnail = nil; needsTransparencyRecovery = false; synchronize(); onClose(id)
    }

    private func synchronize() {
        let current = group.snapshot(for: id)
        if snapshot != current {
            if let prev = snapshot, let current, (prev.isVisible && !current.isVisible || !prev.isFolded && current.isFolded) { refreshThumbnail() }
            if let current { panel?.apply(current) }; snapshot = current; onStateChange()
        }
        guard let current, current.automaticHiding || current.automaticFolding else { stopSampling(); return }
        guard sampledWindowID != current.id else { return }; stopSampling(); let id = current.id; sampledWindowID = id
        let motion: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        globalMotionMonitor = NSEvent.addGlobalMonitorForEvents(matching: motion) { [weak self] e in self?.scheduleMotionSample(for: id, event: e) }
        localMotionMonitor = NSEvent.addLocalMonitorForEvents(matching: motion) { [weak self] e in self?.scheduleMotionSample(for: id, event: e); return e }
        let interval = globalMotionMonitor != nil && localMotionMonitor != nil ? 0.25 : 0.03
        let timer = Timer.common(interval: interval, repeats: true) { [weak self] in self?.samplePointer(for: id) }
        timer.tolerance = interval * 0.1; sampler = timer; scheduleMotionSample(for: id)
    }
    private func scheduleMotionSample(for id: UUID, event: NSEvent? = nil) {
        guard sampledWindowID == id else { return }
        // A quick touch and return can fall entirely between two coalesced samples.
        if let event, snapshot?.dockedEdge != nil, snapshot?.isVisible == false {
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            group.send(.pointer(point, editing: false), to: id)
            if group.snapshot(for: id)?.isVisible == true { synchronize() }
            return
        }
        guard pendingMotionSample == nil else { return }
        pendingMotionSample = Timer.common(interval: 0.025) { [weak self] in guard let self, sampledWindowID == id else { return }; pendingMotionSample = nil; samplePointer(for: id) }
    }
    private func samplePointer(for id: UUID) {
        guard sampledWindowID == id, let panel else { return }
        updateScreen(); group.send(.pointer(NSEvent.mouseLocation, editing: panel.hasEditingFocus || panel.keepsWindowVisible), to: id); synchronize()
    }
    private func updateScreen() {
        guard let screen = panel?.presentationScreen else { return }
        group.send(.visibleFrame(screen.visibleFrame.insetBy(dx: 4, dy: 4), screenFrame: screen.frame), to: id)
    }
    private func stopSampling() {
        if let localMotionMonitor { NSEvent.removeMonitor(localMotionMonitor) }; if let globalMotionMonitor { NSEvent.removeMonitor(globalMotionMonitor) }
        localMotionMonitor = nil; globalMotionMonitor = nil; pendingMotionSample?.invalidate(); pendingMotionSample = nil; sampler?.invalidate(); sampler = nil; sampledWindowID = nil
    }
}
