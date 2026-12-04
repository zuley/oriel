import AppKit
import Combine
import OrielCore
import OrielTerminal

@MainActor
final class AppModel: NSObject, ObservableObject {
    static let shared = AppModel()
    let preferences = AppPreferences.shared
    private let library = NovelLibrary()
    private let watchlist = StockWatchlist()
    private let group = WindowGroupController()
    @Published private(set) var windows: [MiniWindowSession] = []
    private var nextWindowNumber = 1
    private var management: ManagementWindow?
    private var terminationObserver: NSObjectProtocol?
    private var editingMonitor: Any?
    private var trackingMenus: [NSMenu] = []
    private var menuHoverTimer: Timer?
    private var lastMenuHoveredWindow: UUID?

    override init() {
        super.init()
        // Text fields in mini windows and their sheets get ⌘A/C/X/V/Z even while another
        // app is active, when the Edit menu does not see them (see EditingShortcuts).
        editingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard let action = EditingShortcuts.action(for: event, responder: event.window?.firstResponder) else { return false }
                return NSApp.sendAction(action, to: nil, from: nil)
            }
            return handled ? nil : event
        }
        NotesWorkspace.shared.onSaveBlocked = { [weak self] documentIDs in
            guard let self else { return }
            if let note = NotesWorkspace.shared.list().first(where: {
                (documentIDs?.contains($0.id) ?? true) && $0.isDirty && $0.errorMessage != nil
            }),
               let window = self.windows.first(where: { $0.containsNote(note.id) }) {
                window.revealNote(note.id)
            } else {
                if self.windows.isEmpty { self.create() }
                self.windows.last?.revealUnsavedNote()
            }
        }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                for window in self?.windows ?? [] { window.dispose() }
                ShellTerminalView.finishPendingShutdowns()
            }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuBegan(_:)),
                           name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuEnded(_:)),
                           name: NSMenu.didEndTrackingNotification, object: nil)
    }

    @objc private func menuBegan(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        menuDidBeginTracking(menu)
    }

    @objc private func menuEnded(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        menuDidEndTracking(menu)
    }

    func showManagement(section: ManagementState.Section? = nil) {
        if management == nil { management = ManagementWindow(model: self) }
        management?.present(section: section)
    }

    func create() {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = CGSize(width: min(preferences.width, visible.width), height: min(preferences.height, visible.height))
        let offset = CGFloat((nextWindowNumber - 1) % 10) * 28 + 24
        let frame = CGRect(x: max(visible.minX, visible.maxX - size.width - offset),
                           y: max(visible.minY, visible.maxY - size.height - offset),
                           width: size.width, height: size.height)
        let window = MiniWindowSession(number: nextWindowNumber, frame: frame, group: group,
            library: library, watchlist: watchlist, preferences: preferences,
            noteIsOpenElsewhere: { [weak self] note, except in
                self?.windows.contains { $0.id != except && $0.containsNote(note) } ?? false
            },
            focusNoteElsewhere: { [weak self] note, except in
                guard let window = self?.windows.first(where: { $0.id != except && $0.containsNote(note) }) else { return false }
                window.revealNote(note)
                return true
            },
            onStateChange: { [weak self] in self?.refreshWindowEmphasis() },
            onNameChange: { [weak self] in self?.objectWillChange.send() },
            onClose: { [weak self] id in
                self?.windows.removeAll { $0.id == id }
                self?.refreshWindowEmphasis()
            })
        nextWindowNumber += 1
        windows.append(window)
        refreshWindowEmphasis()
    }

    func hoverWindow(_ id: UUID, inside: Bool) {
        if inside { group.hover(id) } else { group.endHover(id) }
        refreshWindowEmphasis()
    }

    func clearWindowHover() { group.hover(nil); refreshWindowEmphasis() }

    private func refreshWindowEmphasis() {
        for window in windows { window.setEmphasis(group.emphasis(for: window.id)) }
    }

    private func menuDidBeginTracking(_ menu: NSMenu) {
        if !trackingMenus.contains(where: { $0 === menu }) {
            trackingMenus.append(menu)
        }
        if menuHoverTimer == nil {
            let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateMenuHover() }
            }
            menuHoverTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        updateMenuHover()
    }

    private func menuDidEndTracking(_ menu: NSMenu) {
        trackingMenus.removeAll { $0 === menu }
        guard trackingMenus.isEmpty else {
            updateMenuHover()
            return
        }
        menuHoverTimer?.invalidate()
        menuHoverTimer = nil
        if lastMenuHoveredWindow != nil {
            lastMenuHoveredWindow = nil
            clearWindowHover()
        }
    }

    private func updateMenuHover() {
        let hoveredID = trackingMenus.lazy.compactMap(hoveredWindowID(in:)).first
        guard hoveredID != lastMenuHoveredWindow else { return }
        lastMenuHoveredWindow = hoveredID
        if let hoveredID {
            hoverWindow(hoveredID, inside: true)
        } else {
            clearWindowHover()
        }
    }

    private func hoveredWindowID(in root: NSMenu) -> UUID? {
        var visited = Set<ObjectIdentifier>()
        var current: NSMenu? = root
        while let menu = current, visited.insert(ObjectIdentifier(menu)).inserted {
            if let highlighted = menu.highlightedItem {
                let ownerTitle = menu.title.isEmpty
                    ? menu.supermenu?.items.first(where: { $0.submenu === menu })?.title
                    : menu.title
                if ownerTitle == L("重置小窗"),
                   let id = windowID(forItem: highlighted, in: menu, leadingActionCount: 0) {
                    return id
                }
                if ownerTitle == L("小窗"),
                   let id = windowID(forItem: highlighted, in: menu, leadingActionCount: 1) {
                    return id
                }
                current = highlighted.submenu
            } else {
                break
            }
        }
        return nil
    }

    private func windowID(forItem item: NSMenuItem, in menu: NSMenu, leadingActionCount: Int) -> UUID? {
        let candidates = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
        guard let itemIndex = candidates.firstIndex(where: { $0 === item }) else { return nil }
        let windowIndex = itemIndex - leadingActionCount
        guard windows.indices.contains(windowIndex), windows[windowIndex].name == item.title else { return nil }
        return windows[windowIndex].id
    }

    func applyDefaults(to id: UUID) { windows.first { $0.id == id }?.applyDefaults(preferences) }
    func quit() { NSApplication.shared.terminate(nil) }

    var dataDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: Bundle.main.bundleIdentifier ?? "app.oriel.mac")
    }

    func exportData(to destination: URL) async throws -> URL {
        try await DataExport(source: dataDirectory).export(to: destination, notes: .shared, library: library, defaults: .standard)
    }
}
