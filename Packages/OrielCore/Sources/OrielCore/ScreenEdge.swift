import CoreGraphics

/// AppKit screen coordinates, with the origin at the lower left.
public enum ScreenEdge: CaseIterable, Sendable {
    case left, right, top, bottom

    static let snapDistance: CGFloat = 8

    func gap(from frame: CGRect, to area: CGRect) -> CGFloat {
        switch self {
        case .left: frame.minX - area.minX
        case .right: area.maxX - frame.maxX
        case .top: area.maxY - frame.maxY
        case .bottom: frame.minY - area.minY
        }
    }

    static func nearest(to frame: CGRect, in area: CGRect) -> Self? {
        // A negative gap means the drag went past the edge. Prefer the deepest crossing at a corner.
        let edge = allCases.min { $0.gap(from: frame, to: area) < $1.gap(from: frame, to: area) }
        guard let edge, edge.gap(from: frame, to: area) <= snapDistance else { return nil }
        return edge
    }

    static func constrained(_ frame: CGRect, to area: CGRect) -> CGRect {
        // Keep the title accessible even when the panel is larger than the display.
        let x = max(area.minX, min(frame.minX, area.maxX - frame.width))
        let y = min(area.maxY - frame.height, max(frame.minY, area.minY))
        return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
    }

    func align(_ frame: CGRect, in area: CGRect) -> CGRect {
        var result = Self.constrained(frame, to: area)
        switch self {
        case .left: result.origin.x = area.minX
        case .right: result.origin.x = area.maxX - frame.width
        case .top: result.origin.y = area.maxY - frame.height
        case .bottom: result.origin.y = area.minY
        }
        return result
    }

    func wakeStrip(for frame: CGRect, on screen: CGRect) -> CGRect {
        let width: CGFloat = 2
        switch self {
        case .left, .right:
            let x = self == .left ? screen.minX : screen.maxX - width
            return CGRect(x: x, y: frame.minY, width: width, height: frame.height)
        case .top, .bottom:
            let y = self == .bottom ? screen.minY : screen.maxY - width
            return CGRect(x: frame.minX, y: y, width: frame.width, height: width)
        }
    }
}
