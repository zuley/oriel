import AppKit
import SwiftUI

extension Notification.Name { static let orielAppearanceDidChange = Notification.Name("orielAppearanceDidChange") }

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var displayName: String { switch self { case .system: L10n.tr("跟随系统"); case .light: L10n.tr("浅色"); case .dark: L10n.tr("深色") } }
    var nsAppearance: NSAppearance? { switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) } }
}

@MainActor
enum OrielPalette {
    nonisolated static let appearanceKey = "app.appearance"
    nonisolated static var storedAppearance: AppAppearance { AppAppearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system }
    static func applyAppearance(_ choice: AppAppearance = storedAppearance) { NSApp?.appearance = choice.nsAppearance }
    static var isDark: Bool { (NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    static let background = dynamic(0xFEFEFE, 0x1E1E1E), sidebar = dynamic(0xF5F5F5, 0x252525)
    static let surface = dynamic(0xFFFFFF, 0x2A2A2A), field = dynamic(0xF1F1F1, 0x323232)
    static let ink = dynamic(0x363636, 0xE6E6E6), secondary = dynamic(0x666666, 0xA3A3A3)
    static let disabled = dynamic(0xB9B9B9, 0x5A5A5A), accent = dynamic(0xB43D2B, 0xD05340)
    /// Filled accent surfaces carrying `onAccent` text (selected tabs, badges). Darker than `accent` in dark mode so white text keeps ≥ 4.5:1.
    static let accentFill = dynamic(0xB43D2B, 0xB8442F), onAccent = color(0xFFFFFF)
    static let selection = dynamic(0xEFEFEF, 0x383838), textSelection = dynamic(0xE4E4E4, 0x454545)
    static let amber = dynamic(0x956014, 0xE09B3D), divider = dynamic(0xE9E9E9, 0x333333)
    static let border = dynamic(0x949494, 0x6E6E6E), hover = dynamic(0xEFEFEF, 0x353535)
    static let pressed = dynamic(0xE2E2E2, 0x404040), terminal = color(0x000000), terminalInk = color(0xE6E6E6)
    static var tint: Color { Color(nsColor: accent) }
    static var text: Color { Color(nsColor: ink) }
    static var mutedText: Color { Color(nsColor: secondary) }
    static var warning: Color { Color(nsColor: amber) }

    /// True when the user asked macOS for less transparency or more contrast; mini windows then render near-opaque.
    static var prefersOpaque: Bool {
        let ws = NSWorkspace.shared
        return ws.accessibilityDisplayShouldReduceTransparency || ws.accessibilityDisplayShouldIncreaseContrast
    }
    /// Minimum opacity applied to user transparency while `prefersOpaque` is on.
    static func effectiveOpacity(_ value: CGFloat) -> CGFloat { prefersOpaque ? max(value, 0.96) : value }

    nonisolated static let browserCSS = ":root{color-scheme:light dark;--oriel-canvas:#FEFEFE;--oriel-field:#F1F1F1;--oriel-ink:#363636;--oriel-muted:#6F6F6F;--oriel-accent:#B43D2B;--oriel-selection:#EFEFEF;--oriel-highlight:#E4E4E4;}@media(prefers-color-scheme:dark){:root{--oriel-canvas:#1E1E1E;--oriel-field:#323232;--oriel-ink:#E6E6E6;--oriel-muted:#9E9E9E;--oriel-accent:#D05340;--oriel-selection:#383838;--oriel-highlight:#454545;}}"

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor { NSColor(name: nil) { color($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) } }
    private nonisolated static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

struct RowHighlight: ViewModifier {
    @State private var hovered = false
    func body(content: Content) -> some View {
        content.background(hovered ? Color(nsColor: OrielPalette.hover).opacity(0.65) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle()).onHover { hovered = $0 }.animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Shared icon-button look for SwiftUI pages: neutral hover / pressed fill, 6 pt radius, dimmed when disabled.
struct OrielIconButtonStyle: ButtonStyle {
    var size: CGFloat = 22
    func makeBody(configuration: Configuration) -> some View { IconBody(configuration: configuration, size: size) }
    private struct IconBody: View {
        let configuration: Configuration, size: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            configuration.label
                .frame(minWidth: size, minHeight: size).contentShape(Rectangle())
                .background(fill, in: RoundedRectangle(cornerRadius: 6))
                .opacity(enabled ? 1 : 0.35)
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
        private var fill: Color {
            guard enabled else { return .clear }
            if configuration.isPressed { return Color(nsColor: OrielPalette.pressed) }
            return hovered ? Color(nsColor: OrielPalette.hover) : .clear
        }
    }
}

@MainActor func orielIconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22) }
        .buttonStyle(OrielIconButtonStyle()).accessibilityLabel(label).help(label)
}

/// The 23 pt field-colour search capsule shared by notes, books and stocks.
struct OrielSearchBar<Trailing: View>: View {
    @ObservedObject private var l10n = Localization.shared
    let placeholder: String, autofocus: Bool, showsClear: Bool, label: String?
    @Binding var text: String
    /// Bump to move keyboard focus into the field (e.g. on ⌘F).
    var focusRequest: Int
    var onSubmit: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @FocusState private var focused: Bool
    init(placeholder: String, text: Binding<String>, label: String? = nil, autofocus: Bool = false, showsClear: Bool = true, focusRequest: Int = 0,
         onSubmit: @escaping () -> Void = {}, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.placeholder = placeholder; _text = text; self.label = label; self.autofocus = autofocus; self.showsClear = showsClear
        self.focusRequest = focusRequest; self.onSubmit = onSubmit; self.trailing = trailing
    }
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .medium)).foregroundStyle(OrielPalette.mutedText).accessibilityHidden(true)
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 11)).focused($focused)
                .onSubmit(onSubmit).accessibilityLabel(label ?? placeholder)
            trailing()
            if !text.isEmpty && showsClear {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(L("清除搜索"))
            }
        }.padding(.horizontal, 7).frame(height: 23).background(Color(nsColor: OrielPalette.field), in: RoundedRectangle(cornerRadius: 7))
            .onAppear { if autofocus { focused = true } }
            .onChange(of: focusRequest) { focused = true }
    }
}

/// Inline status strip for recoverable problems: amber icon and text, optional action. One look for every page.
@MainActor @ViewBuilder func orielNotice(_ message: String, icon: String = "exclamationmark.circle.fill", actionTitle: String? = nil, action: @escaping () -> Void = {}) -> some View {
    HStack(spacing: 5) {
        Image(systemName: icon).font(.system(size: 10)).accessibilityHidden(true)
        Text(message).font(.system(size: 10.5)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        if let actionTitle { Button(actionTitle, action: action).buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(OrielPalette.tint) }
    }.foregroundStyle(OrielPalette.warning).padding(.horizontal, 8).padding(.vertical, 5)
        .background(OrielPalette.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
}

@MainActor @ViewBuilder func orielEmptyBox(_ icon: String, _ title: String, detail: String? = nil, actionTitle: String? = nil, action: @escaping () -> Void = {}) -> some View {
    VStack(spacing: 6) {
        Image(systemName: icon).font(.system(size: 26, weight: .light)).foregroundStyle(OrielPalette.mutedText).padding(.bottom, 2)
        Text(title).font(.system(size: 12, weight: .medium))
        if let detail { Text(detail).font(.system(size: 10)).foregroundStyle(OrielPalette.mutedText).multilineTextAlignment(.center) }
        if let actionTitle { Button(actionTitle, action: action).foregroundStyle(OrielPalette.tint).padding(.top, 3) }
    }.frame(maxWidth: .infinity).padding(.vertical, 16)
}

@MainActor final class ValidatedField: NSTextField, NSTextFieldDelegate {
    weak var saveButton: NSButton?
    var validate: (String) -> Bool = { _ in true }
    func controlTextDidChange(_ n: Notification) { saveButton?.isEnabled = validate(stringValue) }
}

extension NSImage {
    static func orielSymbol(_ name: String, _ label: String? = nil, size: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }
}

extension Timer {
    @MainActor @discardableResult
    static func common(interval: TimeInterval, repeats: Bool = false, action: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in MainActor.assumeIsolated(action) }
        RunLoop.main.add(timer, forMode: .common); return timer
    }
}

extension NSView {
    @MainActor func installTracking(_ storage: inout NSTrackingArea?, options: NSTrackingArea.Options) {
        if let storage { removeTrackingArea(storage) }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area); storage = area
    }
}

extension NSPanel {
    @MainActor func configureFloating(shadow: Bool = false) {
        isReleasedWhenClosed = false; isFloatingPanel = true; becomesKeyOnlyIfNeeded = true; hidesOnDeactivate = false
        isOpaque = false; backgroundColor = .clear; hasShadow = shadow; level = .statusBar
        if !shadow { animationBehavior = .none; collectionBehavior = [.stationary, .fullScreenAuxiliary] }
    }
}

extension NSAlert {
    /// `destructive`: the first button ends work (terminal jobs, downloads). It is marked destructive and loses the Return key,
    /// so pressing Return never ends a task by accident; Esc still cancels.
    @MainActor static func make(_ title: String, _ message: String = "", buttons: [String] = [], level: NSWindow.Level? = nil, accessory: NSView? = nil, destructive: Bool = false) -> NSAlert {
        let alert = NSAlert(); if let level { alert.window.level = level }
        alert.messageText = title; alert.informativeText = message
        for (i, b) in buttons.enumerated() {
            let item = alert.addButton(withTitle: b)
            if i > 0 && b == L("取消") { item.keyEquivalent = "\u{1b}" }
            if i == 0 && destructive { item.hasDestructiveAction = true; item.keyEquivalent = "" }
        }
        alert.accessoryView = accessory; return alert
    }
}

extension NSMenu {
    @discardableResult @MainActor
    func add(_ title: String, target: AnyObject? = nil, action: Selector? = nil, key: String = "", tag: Int = 0,
             object: Any? = nil, state: NSControl.StateValue = .off, enabled: Bool = true, submenu: NSMenu? = nil, toolTip: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target; item.tag = tag; item.representedObject = object; item.state = state
        item.isEnabled = enabled; item.submenu = submenu; item.toolTip = toolTip; addItem(item); return item
    }
}
