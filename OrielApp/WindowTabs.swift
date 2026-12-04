import Foundation

@MainActor
final class WindowTab {
    let number: Int
    var page: PageKind?, forwardPage: PageKind?, pages: [PageKind: TabPage] = [:]
    init(number: Int) { self.number = number }
    var current: TabPage? { page.flatMap { pages[$0] } }
    var title: String { current?.title ?? L("首页") }
    func dispose() { pages.values.forEach { $0.dispose() }; pages.removeAll() }
}

@MainActor
final class WindowTabs {
    enum AfterRemoval { case background, selectNext(WindowTab), replacedWithHome(WindowTab) }
    private(set) var tabs: [WindowTab], selected: WindowTab
    private var nextNumber = 2
    init() { let first = WindowTab(number: 1); tabs = [first]; selected = first }
    func tab(number: Int) -> WindowTab? { tabs.first { $0.number == number } }
    func add() -> WindowTab { let t = WindowTab(number: nextNumber); nextNumber += 1; tabs.append(t); return t }
    func select(_ tab: WindowTab) { if tabs.contains(where: { $0 === tab }) { selected = tab } }
    @discardableResult func move(number: Int, to targetIndex: Int) -> Bool {
        guard tabs.count > 1, let from = tabs.firstIndex(where: { $0.number == number }) else { return false }
        let clamped = min(max(0, targetIndex), tabs.count - 1); guard from != clamped else { return false }
        tabs.insert(tabs.remove(at: from), at: clamped); return true
    }
    func remove(number: Int) -> (removed: WindowTab, next: AfterRemoval)? {
        guard let i = tabs.firstIndex(where: { $0.number == number }) else { return nil }; let removed = tabs.remove(at: i)
        guard removed === selected else { return (removed, .background) }
        if tabs.isEmpty { let home = add(); selected = home; return (removed, .replacedWithHome(home)) }
        let next = tabs[min(i, tabs.count - 1)]; selected = next; return (removed, .selectNext(next))
    }
    func tab(forShortcutDigit digit: Int) -> WindowTab? {
        guard (1...9).contains(digit) else { return nil }; let i = digit == 9 ? tabs.count - 1 : digit - 1; return tabs.indices.contains(i) ? tabs[i] : nil
    }
    func neighbor(step: Int) -> WindowTab? {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0 === selected }) else { return nil }
        return tabs[((i + step) % tabs.count + tabs.count) % tabs.count]
    }
    func dispose() { tabs.forEach { $0.dispose() }; tabs.removeAll() }
}
