import AppKit
import Combine
import OrielCore
import OrielTerminal

@MainActor
final class AppModel: NSObject, ObservableObject {
    static let shared = AppModel()
    let preferences = AppPreferences.shared
    private let library = NovelLibrary(), watchlist = StockWatchlist(), group = WindowGroupController()
    @Published private(set) var windows: [MiniWindowSession] = []
    private var nextWindowNumber = 1, settingsWindow: AppSettingsWindow?
    private var terminationObserver: NSObjectProtocol?, editingMonitor: Any?
    private var trackingMenus: [NSMenu] = [], menuHoverTimer: Timer?, lastMenuHoveredWindow: UUID?

    override init() {
        super.init()
        editingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { guard let action = EditingShortcuts.action(for: event, responder: event.window?.firstResponder) else { return false }; return NSApp.sendAction(action, to: nil, from: nil) } ? nil : event
        }
        NotesWorkspace.shared.onSaveBlocked = { [weak self] ids in
            guard let self else { return }
            if let note = NotesWorkspace.shared.list().first(where: { (ids?.contains($0.id) ?? true) && $0.isDirty && $0.errorMessage != nil }),
               let w = windows.first(where: { $0.containsNote(note.id) }) { w.revealNote(note.id) }
            else { if windows.isEmpty { create() }; windows.last?.revealUnsavedNote() }
        }
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.forEach { $0.dispose() }; ShellTerminalView.finishPendingShutdowns() }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(menuBegan(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        nc.addObserver(self, selector: #selector(menuEnded(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
    }
    func openMiniWindow() {
        if let window = windows.last(where: { $0.isVisibleOnActiveSpace }) ?? windows.last {
            window.show()
        } else {
            create()
        }
    }

    func showSettings() {
        if settingsWindow == nil { settingsWindow = AppSettingsWindow(model: self) }
        settingsWindow?.present()
    }

    func create() {
        let ptr = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(ptr, $0.frame, false) }) ?? NSScreen.main else { return }
        let vis = screen.visibleFrame, sz = CGSize(width: min(preferences.width, vis.width), height: min(preferences.height, vis.height)), off = CGFloat((nextWindowNumber - 1) % 10) * 28 + 24
        let frame = CGRect(x: max(vis.minX, vis.maxX - sz.width - off), y: max(vis.minY, vis.maxY - sz.height - off), width: sz.width, height: sz.height)
        let w = MiniWindowSession(
            number: nextWindowNumber, frame: frame, group: group, library: library, watchlist: watchlist, preferences: preferences,
            noteIsOpenElsewhere: { [weak self] n, ex in self?.windows.contains { $0.id != ex && $0.containsNote(n) } ?? false },
            focusNoteElsewhere: { [weak self] n, ex in guard let target = self?.windows.first(where: { $0.id != ex && $0.containsNote(n) }) else { return false }; target.revealNote(n); return true },
            onStateChange: { [weak self] in self?.refreshWindowEmphasis() }, onNameChange: { [weak self] in self?.objectWillChange.send() },
            onClose: { [weak self] id in self?.windows.removeAll { $0.id == id }; self?.refreshWindowEmphasis() })
        nextWindowNumber += 1; windows.append(w); refreshWindowEmphasis()
        if w.needsTransparencyRecovery { w.findWindow() }
    }
    private func refreshWindowEmphasis() { windows.forEach { $0.setEmphasis(group.emphasis(for: $0.id)) } }

    @objc private func menuBegan(_ n: Notification) {
        guard !windows.isEmpty, let menu = n.object as? NSMenu,
              !trackingMenus.contains(where: { $0 === menu }) else { return }
        trackingMenus.append(menu)
        if menuHoverTimer == nil {
            menuHoverTimer = Timer.common(interval: 0.03, repeats: true) { [weak self] in self?.updateMenuHover() }
        }
        updateMenuHover()
    }
    @objc private func menuEnded(_ n: Notification) {
        guard let menu = n.object as? NSMenu, let index = trackingMenus.firstIndex(where: { $0 === menu }) else { return }
        trackingMenus.remove(at: index)
        if trackingMenus.isEmpty {
            menuHoverTimer?.invalidate(); menuHoverTimer = nil
        }
        updateMenuHover()
    }
    private func updateMenuHover() {
        // SwiftUI can populate the menu after AppKit has begun tracking it.
        let list = trackingMenus.lazy.compactMap(windowListMenu(in:)).first
        let sampler = ResourceSampler.shared
        if list != nil && !sampler.isRunning {
            sampler.start { [weak self] in (self?.windows ?? []).map { ($0.id, $0.resourceSources) } }
        } else if list == nil && sampler.isRunning {
            sampler.stop()
        }
        let id = list.flatMap(hoveredWindowID(in:))
        guard id != lastMenuHoveredWindow else { return }
        lastMenuHoveredWindow = id; group.hover(id); refreshWindowEmphasis()
    }
    private func windowListMenu(in root: NSMenu) -> NSMenu? {
        var current: NSMenu? = root
        while let menu = current {
            if menu.indexOfItem(withTitle: L("新建小窗")) >= 0 { return menu }
            current = menu.highlightedItem?.submenu
        }
        return nil
    }
    private func hoveredWindowID(in menu: NSMenu) -> UUID? {
        guard let item = menu.highlightedItem else { return nil }
        let items = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
        guard let start = items.firstIndex(where: { $0.title == L("新建小窗") }),
              let selected = items.firstIndex(where: { $0 === item }) else { return nil }
        let index = selected - start - 1
        guard windows.indices.contains(index), windows[index].menuTitle == item.title else { return nil }
        return windows[index].id
    }
    func applyDefaults(to id: UUID) { windows.first { $0.id == id }?.applyDefaults(preferences) }
    func quit() { NSApplication.shared.terminate(nil) }
    var dataDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: Bundle.main.bundleIdentifier ?? "app.oriel.mac") }
    func exportData(to dst: URL) async throws -> URL { try await DataExport(source: dataDirectory).export(to: dst, notes: .shared, library: library, defaults: .standard) }
}
