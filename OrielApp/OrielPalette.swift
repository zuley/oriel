import AppKit
import SwiftUI

extension Notification.Name {
    /// Posted when the user changes the appearance preference so views that
    /// snapshot appearance-derived colors can refresh immediately.
    static let orielAppearanceDidChange = Notification.Name("orielAppearanceDidChange")
}

/// Appearance choices for Oriel windows. `system` follows macOS Light/Dark mode.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: L10n.tr("跟随系统")
        case .light: L10n.tr("浅色")
        case .dark: L10n.tr("深色")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Neutral surfaces and text; 05A coral is reserved for small action/state accents.
/// Brand colors are separate from stock-market and destructive-action semantics.
@MainActor
enum OrielPalette {
    nonisolated static let appearanceKey = "app.appearance"

    nonisolated static var storedAppearance: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system
    }

    static func applyAppearance(_ choice: AppAppearance = storedAppearance) {
        NSApp?.appearance = choice.nsAppearance
    }

    static var isDark: Bool {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static let background = dynamic(light: 0xFEFEFE, dark: 0x1E1E1E)
    static let sidebar = dynamic(light: 0xF5F5F5, dark: 0x252525)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x2A2A2A)
    static let field = dynamic(light: 0xF1F1F1, dark: 0x323232)
    static let ink = dynamic(light: 0x363636, dark: 0xE6E6E6)
    static let secondary = dynamic(light: 0x6F6F6F, dark: 0x9E9E9E)
    static let disabled = dynamic(light: 0xB9B9B9, dark: 0x5A5A5A)
    static let accent = dynamic(light: 0xB43D2B, dark: 0xD05340)
    static let selection = dynamic(light: 0xEFEFEF, dark: 0x383838)
    static let textSelection = dynamic(light: 0xE4E4E4, dark: 0x454545)
    static let amber = dynamic(light: 0x956014, dark: 0xE09B3D)
    static let divider = dynamic(light: 0xE9E9E9, dark: 0x333333)
    static let border = dynamic(light: 0x949494, dark: 0x6E6E6E)
    static let hover = dynamic(light: 0xEFEFEF, dark: 0x353535)
    static let pressed = dynamic(light: 0xE2E2E2, dark: 0x404040)
    static let terminal = color(0x000000)
    static let terminalInk = color(0xE6E6E6)

    static var tint: Color { Color(nsColor: accent) }
    static var text: Color { Color(nsColor: ink) }
    static var mutedText: Color { Color(nsColor: secondary) }

    // The browser's own start/error pages share these roles; external sites keep
    // their own design. Immutable CSS is also usable by the non-UI page builder.
    nonisolated static let browserCSS = """
    :root { color-scheme: light dark; --oriel-canvas: #FEFEFE; --oriel-field: #F1F1F1;
        --oriel-ink: #363636; --oriel-muted: #6F6F6F; --oriel-accent: #B43D2B;
        --oriel-selection: #EFEFEF; --oriel-highlight: #E4E4E4; }
    @media (prefers-color-scheme: dark) {
        :root { --oriel-canvas: #1E1E1E; --oriel-field: #323232;
            --oriel-ink: #E6E6E6; --oriel-muted: #9E9E9E; --oriel-accent: #D05340;
            --oriel-selection: #383838; --oriel-highlight: #454545; }
    }
    """

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return color(isDark ? dark : light)
        }
    }

    private nonisolated static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}
