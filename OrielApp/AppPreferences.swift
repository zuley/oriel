import Combine
import Foundation

struct WindowPreset: Identifiable, Hashable {
    let id: String, title: String, summary: String, width: Double, height: Double, backgroundOpacity: Double, contentOpacity: Double
    static let all: [WindowPreset] = [
        .init(id: "portrait", title: "竖版", summary: "280 × 360 · 窄长", width: 280, height: 360, backgroundOpacity: 0.75, contentOpacity: 0.75),
        .init(id: "landscape", title: "横版", summary: "480 × 300 · 宽扁", width: 480, height: 300, backgroundOpacity: 0.75, contentOpacity: 0.75),
        .init(id: "square", title: "正方形", summary: "360 × 360 · 方正", width: 360, height: 360, backgroundOpacity: 0.75, contentOpacity: 0.75)
    ]
    func matches(width: Double, height: Double, background: Double, content: Double) -> Bool {
        width == self.width && height == self.height && abs(background - backgroundOpacity) < 0.001 && abs(content - contentOpacity) < 0.001
    }
}

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()
    nonisolated static let stockColorSchemeKey = "stocks.colorScheme"
    /// New windows never start fully invisible; 10 % keeps them findable.
    nonisolated static let opacityRange: ClosedRange<Double> = 0.1...1
    private let defaults: UserDefaults
    @Published var width: Double { didSet { let v = Self.bounded(width, 120...900, fallback: 280); if width != v { width = v } else { defaults.set(v, forKey: "window.defaults.width") } } }
    @Published var height: Double { didSet { let v = Self.bounded(height, 90...1200, fallback: 360); if height != v { height = v } else { defaults.set(v, forKey: "window.defaults.height") } } }
    @Published var backgroundOpacity: Double { didSet { let v = Self.bounded(backgroundOpacity, Self.opacityRange, fallback: 0.75); if backgroundOpacity != v { backgroundOpacity = v } else { defaults.set(v, forKey: "window.defaults.background") } } }
    @Published var contentOpacity: Double { didSet { let v = Self.bounded(contentOpacity, Self.opacityRange, fallback: 0.75); if contentOpacity != v { contentOpacity = v } else { defaults.set(v, forKey: "window.defaults.content") } } }
    @Published var appearance: AppAppearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: OrielPalette.appearanceKey)
            if defaults === UserDefaults.standard { OrielPalette.applyAppearance(appearance); NotificationCenter.default.post(name: .orielAppearanceDidChange, object: nil) }
        }
    }
    @Published var stockColorScheme: StockColorScheme { didSet { defaults.set(stockColorScheme.rawValue, forKey: Self.stockColorSchemeKey) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        width = Self.bounded(defaults.object(forKey: "window.defaults.width") as? Double ?? 280, 120...900, fallback: 280)
        height = Self.bounded(defaults.object(forKey: "window.defaults.height") as? Double ?? 360, 90...1200, fallback: 360)
        backgroundOpacity = Self.bounded(defaults.object(forKey: "window.defaults.background") as? Double ?? 0.75, Self.opacityRange, fallback: 0.75)
        contentOpacity = Self.bounded(defaults.object(forKey: "window.defaults.content") as? Double ?? 0.75, Self.opacityRange, fallback: 0.75)
        let stored = AppAppearance(rawValue: defaults.string(forKey: OrielPalette.appearanceKey) ?? "") ?? .system
        appearance = stored; stockColorScheme = StockColorScheme(rawValue: defaults.string(forKey: Self.stockColorSchemeKey) ?? "") ?? .redUp
        if defaults === UserDefaults.standard { OrielPalette.applyAppearance(stored) }
    }
    var currentPreset: WindowPreset? { WindowPreset.all.first { $0.matches(width: width, height: height, background: backgroundOpacity, content: contentOpacity) } }
    func apply(_ preset: WindowPreset) { width = preset.width; height = preset.height; backgroundOpacity = preset.backgroundOpacity; contentOpacity = preset.contentOpacity }
    /// Restores only the new-window defaults (size and opacity); appearance and quote colours are left alone.
    func reset() { width = 280; height = 360; backgroundOpacity = 0.75; contentOpacity = 0.75 }
    private static func bounded(_ v: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double { v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : fallback }
}
