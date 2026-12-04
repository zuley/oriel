import CoreGraphics

struct ChromeLayout: Equatable {
    enum TabMode: Equatable { case none, strip, switcher }
    static let toolbarHeight: CGFloat = 28, stripHeight: CGFloat = 22, stripGap: CGFloat = 4, narrowWidth: CGFloat = 168, stripMinimumHeight: CGFloat = 200, minimumSwitcherWidth: CGFloat = 40, minimumTitleWidth: CGFloat = 24
    var narrow: Bool, close: CGRect, hide: CGRect, addTab: CGRect, fold: CGRect, edgeReveal: CGRect
    var spaces: CGRect, window: CGRect, lock: CGRect, overflow: CGRect, title: CGRect?, tabMode: TabMode, tabStrip: CGRect, contentTop: CGFloat
    static func lockFrame(forWidth width: CGFloat) -> CGRect { CGRect(x: width - 32, y: 0, width: 28, height: toolbarHeight) }

    static func make(width: CGFloat, height: CGFloat, tabCount: Int, showsSingleTab: Bool = false, controlsExpanded: Bool = false,
                     automaticFolding: Bool = false, automaticHiding: Bool = false, allSpaces: Bool = false, locked: Bool = false) -> ChromeLayout {
        let narrow = width < narrowWidth, tw: CGFloat = narrow ? 16 : 18, sw: CGFloat = narrow ? 16 : 22, gap: CGFloat = narrow ? 2 : 0
        let close = CGRect(x: (narrow ? 8 : 16) - tw / 2, y: 0, width: tw, height: toolbarHeight), hide = CGRect(x: (narrow ? 24 : 34) - tw / 2, y: 0, width: tw, height: toolbarHeight)
        func right(_ expanded: Bool) -> (fold: CGRect, edge: CGRect, spaces: CGRect, window: CGRect, lock: CGRect, overflow: CGRect, left: CGFloat) {
            var r = width - 4
            func put(_ w: CGFloat) -> CGRect { let f = CGRect(x: r - w, y: 0, width: w, height: toolbarHeight); r = f.minX - gap; return f }
            let overflow = locked || expanded ? .zero : put(28), lock = locked || expanded ? put(28) : .zero, window = !locked && expanded ? put(sw) : .zero
            let spaces = allSpaces || !locked && expanded && width >= 260 ? put(sw) : .zero, edge = automaticHiding || !locked && expanded && width >= 180 ? put(sw) : .zero
            return (automaticFolding || !locked && expanded ? put(sw) : .zero, edge, spaces, window, lock, overflow, r + gap)
        }
        let resting = right(false), ctrl = right(controlsExpanded), hidesLeft = controlsExpanded && !locked && ctrl.left < hide.maxX + 4
        let titleX = hide.maxX + 4, restingTitleW = max(0, resting.left - 4 - titleX), titleW = max(0, ctrl.left - 4 - titleX)
        let mode: TabMode = (tabCount == 0 || tabCount == 1 && !showsSingleTab) ? .none : ((height >= stripMinimumHeight || restingTitleW < minimumSwitcherWidth + 24) ? .strip : .switcher)
        let addW: CGFloat = mode == .switcher && !locked ? 22 : 0, availW = titleW - (addW > 0 ? addW + 2 : 0)
        let title = !hidesLeft && availW >= minimumTitleWidth ? CGRect(x: titleX, y: 6, width: availW, height: 16) : nil
        let addTab: CGRect = (mode == .switcher && !locked && title != nil) ? CGRect(x: title!.maxX + 2, y: 0, width: addW, height: toolbarHeight) : .zero
        let strip = CGRect(x: 6, y: toolbarHeight, width: max(0, width - 12), height: mode == .strip ? stripHeight : 0)
        return ChromeLayout(narrow: narrow, close: hidesLeft ? .zero : close, hide: hidesLeft ? .zero : hide, addTab: hidesLeft ? .zero : addTab,
                            fold: ctrl.fold, edgeReveal: ctrl.edge, spaces: ctrl.spaces, window: ctrl.window, lock: ctrl.lock, overflow: ctrl.overflow,
                            title: title, tabMode: mode, tabStrip: strip, contentTop: strip.maxY + stripGap)
    }
}
