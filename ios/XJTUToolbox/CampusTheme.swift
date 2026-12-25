import SwiftUI
import UIKit

// MARK: - Time-of-Day Emotional Phases

/// Six campus day phases (Asia/Shanghai). Each phase carries its own emotional palette:
/// dawn & morning feel uplifting and energetic, noon bright and open, afternoon calm and focused,
/// dusk warm and gentle, night deep, warm and restful (with automatic dark mode).
enum DayPhase: String, CaseIterable, Identifiable {
    case dawn
    case morning
    case noon
    case afternoon
    case dusk
    case night

    var id: String { rawValue }

    static func current(at date: Date = Date()) -> DayPhase {
        let cal = ExamCountdown.campusCalendar
        let minute = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        switch minute {
        case 300..<480: return .dawn        // 05:00–08:00
        case 480..<660: return .morning     // 08:00–11:00
        case 660..<840: return .noon        // 11:00–14:00
        case 840..<1020: return .afternoon  // 14:00–17:00
        case 1020..<1170: return .dusk      // 17:00–19:30
        default: return .night              // 19:30–05:00
        }
    }

    var title: String {
        switch self {
        case .dawn: "晨曦"
        case .morning: "朝气"
        case .noon: "明朗"
        case .afternoon: "静谧"
        case .dusk: "暮色"
        case .night: "夜色"
        }
    }

    var moodLine: String {
        switch self {
        case .dawn: "迎着第一缕光，元气满满地出发"
        case .morning: "朝气正好，向着目标昂扬前行"
        case .noon: "阳光明朗，记得好好吃饭、舒展一下"
        case .afternoon: "午后静谧，稳稳专注于眼前的事"
        case .dusk: "暮色温柔，把一天的紧绷慢慢放下"
        case .night: "夜色安宁，愿你被温柔地接住"
        }
    }

    var timeRangeText: String {
        switch self {
        case .dawn: "05:00–08:00"
        case .morning: "08:00–11:00"
        case .noon: "11:00–14:00"
        case .afternoon: "14:00–17:00"
        case .dusk: "17:00–19:30"
        case .night: "19:30–05:00"
        }
    }

    var symbol: String {
        switch self {
        case .dawn: "sunrise.fill"
        case .morning: "sun.max.fill"
        case .noon: "sun.haze.fill"
        case .afternoon: "cloud.sun.fill"
        case .dusk: "sunset.fill"
        case .night: "moon.stars.fill"
        }
    }

    var isNight: Bool { self == .night }
}

struct PhasePalette {
    /// Hero gradient stops (white text sits on top).
    let hero: [UIColor]
    /// Primary interactive accent in light mode (buttons, links, selected states).
    let accent: UIColor
    /// Luminous accent for dark-mode surfaces (`#201E2A`).
    let accentDark: UIColor
    /// Soft companion hue used for gentle highlights (care card, chips).
    let glow: UIColor
    /// Light-mode page background, subtly tinted toward the phase hue.
    let canvasLight: UIColor
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

enum CampusTheme {
    static func palette(for phase: DayPhase) -> PhasePalette {
        switch phase {
        case .dawn:
            // Sunrise coral -> apricot gold: hopeful, uplifting
            return PhasePalette(
                hero: [UIColor(hex: 0xEC6F45), UIColor(hex: 0xF0A045)],
                accent: UIColor(hex: 0xE8693A),
                accentDark: UIColor(hex: 0xF58A5E),
                glow: UIColor(hex: 0xF5B26B),
                canvasLight: UIColor(hex: 0xFFF7F1)
            )
        case .morning:
            // Bright azure -> fresh cyan: energetic, upward momentum
            return PhasePalette(
                hero: [UIColor(hex: 0x2D6BF0), UIColor(hex: 0x1FB3C8)],
                accent: UIColor(hex: 0x2D6BF0),
                accentDark: UIColor(hex: 0x5B92FF),
                glow: UIColor(hex: 0x5EC4E8),
                canvasLight: UIColor(hex: 0xF3F7FF)
            )
        case .noon:
            // Clear sky -> mint: open, airy, refreshed
            return PhasePalette(
                hero: [UIColor(hex: 0x1A97D3), UIColor(hex: 0x2FBE9C)],
                accent: UIColor(hex: 0x1789C4),
                accentDark: UIColor(hex: 0x3CB4E5),
                glow: UIColor(hex: 0x6FD3B5),
                canvasLight: UIColor(hex: 0xF1F9F7)
            )
        case .afternoon:
            // Calm blue -> soft periwinkle: steady, focused
            return PhasePalette(
                hero: [UIColor(hex: 0x3E78D4), UIColor(hex: 0x6E6CD2)],
                accent: UIColor(hex: 0x4A6FD0),
                accentDark: UIColor(hex: 0x7A96F5),
                glow: UIColor(hex: 0x9C9AE8),
                canvasLight: UIColor(hex: 0xF4F5FC)
            )
        case .dusk:
            // Amber -> dusty rose: warm, gentle, unwinding
            return PhasePalette(
                hero: [UIColor(hex: 0xDC7A52), UIColor(hex: 0xC55E7C)],
                accent: UIColor(hex: 0xD9704E),
                accentDark: UIColor(hex: 0xED8B6A),
                glow: UIColor(hex: 0xF0A07E),
                canvasLight: UIColor(hex: 0xFCF4F0)
            )
        case .night:
            // Deep indigo -> plum -> muted mauve with candlelight accent: warm, quiet, restful
            return PhasePalette(
                hero: [UIColor(hex: 0x272B57), UIColor(hex: 0x4B3A6C), UIColor(hex: 0x7A4F6B)],
                accent: UIColor(hex: 0xC77A55),
                accentDark: UIColor(hex: 0xDF986E),
                glow: UIColor(hex: 0xE6B07A),
                canvasLight: UIColor(hex: 0xF5F3F9)
            )
        }
    }

    // MARK: Neutral surfaces (light / dark)

    static let lightInk = UIColor(hex: 0x1A2640)
    static let darkInk = UIColor(hex: 0xECE9F3)
    static let lightMuted = UIColor(hex: 0x75829C)
    static let darkMuted = UIColor(hex: 0xA09DB3)
    static let darkCanvas = UIColor(hex: 0x14131B)
    static let lightSurface = UIColor.white
    static let darkSurface = UIColor(hex: 0x201E2A)
    static let lightTabBar = UIColor(hex: 0xE6EBF5)
    static let darkTabBar = UIColor(hex: 0x1C1A25)
    static let lightTabItem = UIColor(hex: 0x47566F)
    static let darkTabItem = UIColor(hex: 0x9C99B0)

    private static func dynamic(light: @escaping () -> UIColor, dark: @escaping () -> UIColor) -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark() : light()
        }
    }

    static var dynamicAccent: UIColor {
        dynamic(
            light: { palette(for: DayPhase.current()).accent },
            dark: { palette(for: DayPhase.current()).accentDark }
        )
    }

    static var dynamicInk: UIColor { dynamic(light: { lightInk }, dark: { darkInk }) }
    static var dynamicMuted: UIColor { dynamic(light: { lightMuted }, dark: { darkMuted }) }
    static var dynamicSurface: UIColor { dynamic(light: { lightSurface }, dark: { darkSurface }) }
    static var dynamicTabBar: UIColor { dynamic(light: { lightTabBar }, dark: { darkTabBar }) }
    static var dynamicTabItem: UIColor { dynamic(light: { lightTabItem }, dark: { darkTabItem }) }
    static var dynamicHairline: UIColor {
        dynamic(light: { UIColor.black.withAlphaComponent(0.03) }, dark: { UIColor.white.withAlphaComponent(0.07) })
    }
    static var dynamicCanvas: UIColor {
        dynamic(light: { palette(for: DayPhase.current()).canvasLight }, dark: { darkCanvas })
    }

    static func heroColors(for phase: DayPhase = DayPhase.current()) -> [Color] {
        palette(for: phase).hero.map { Color(uiColor: $0) }
    }

    static func accentColor(for phase: DayPhase = DayPhase.current()) -> Color {
        Color(uiColor: dynamic(
            light: { palette(for: phase).accent },
            dark: { palette(for: phase).accentDark }
        ))
    }

    static func glowColor(for phase: DayPhase = DayPhase.current()) -> Color {
        Color(uiColor: palette(for: phase).glow)
    }

    static func makeTabBarAppearance(for phase: DayPhase) -> (appearance: UITabBarAppearance, selectedColor: UIColor, normalColor: UIColor) {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()

        let barBackground = dynamicTabBar
        let normalColor = dynamicTabItem
        let selectedColor = dynamic(
            light: { palette(for: phase).accent },
            dark: { palette(for: phase).accentDark }
        )

        appearance.backgroundColor = barBackground
        appearance.shadowColor = .clear
        appearance.shadowImage = UIImage()

        for itemAppearance in [
            appearance.stackedLayoutAppearance,
            appearance.inlineLayoutAppearance,
            appearance.compactInlineLayoutAppearance
        ] {
            itemAppearance.normal.iconColor = normalColor
            itemAppearance.normal.titleTextAttributes = [.foregroundColor: normalColor]
            itemAppearance.selected.iconColor = selectedColor
            itemAppearance.selected.titleTextAttributes = [.foregroundColor: selectedColor]
        }

        return (appearance, selectedColor, normalColor)
    }
}

// MARK: - Appearance Preference & Theme Store

enum AppearancePreference: String, CaseIterable, Identifiable {
    case auto
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "自动"
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

@MainActor
final class ThemeStore: ObservableObject {
    @Published private(set) var phase: DayPhase = DayPhase.current()
    @Published var preference: AppearancePreference {
        didSet {
            UserDefaults.standard.set(preference.rawValue, forKey: Self.preferenceKey)
            apply()
        }
    }
    @Published var schedulePalette: SchedulePaletteStyle {
        didSet {
            UserDefaults.standard.set(schedulePalette.rawValue, forKey: SchedulePaletteStyle.storageKey)
        }
    }

    private static let preferenceKey = "campus.appearance.v1"
    private var tickTask: Task<Void, Never>?

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.preferenceKey) ?? AppearancePreference.auto.rawValue
        preference = AppearancePreference(rawValue: raw) ?? .auto
        schedulePalette = SchedulePaletteStyle.current
        startTicking()
    }

    var appliedStyleDescription: String {
        switch preference {
        case .auto: phase.isNight ? "夜间已自动切换为深色" : "白天保持浅色，19:30 后自动进入深色"
        case .system: "跟随 iPhone 系统外观设置"
        case .light: "始终使用浅色外观"
        case .dark: "始终使用深色外观"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch preference {
        case .auto: phase.isNight ? .dark : .light
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func refresh(force: Bool = false) {
        let now = DayPhase.current()
        if now != phase {
            phase = now
            apply()
        } else if force {
            apply()
        }
    }

    func apply() {
        let style: UIUserInterfaceStyle
        switch preference {
        case .auto: style = phase.isNight ? .dark : .light
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        let barStyle = CampusTheme.makeTabBarAppearance(for: phase)
        let proxy = UITabBar.appearance()
        proxy.standardAppearance = barStyle.appearance
        proxy.scrollEdgeAppearance = barStyle.appearance
        proxy.shadowImage = UIImage()
        proxy.unselectedItemTintColor = barStyle.normalColor
        proxy.tintColor = barStyle.selectedColor

        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
                Self.updateTabBars(in: window, using: barStyle)
            }
        }
    }

    private static func updateTabBars(
        in view: UIView,
        using barStyle: (appearance: UITabBarAppearance, selectedColor: UIColor, normalColor: UIColor)
    ) {
        if let tabBar = view as? UITabBar {
            tabBar.standardAppearance = barStyle.appearance
            tabBar.scrollEdgeAppearance = barStyle.appearance
            tabBar.shadowImage = UIImage()
            tabBar.unselectedItemTintColor = barStyle.normalColor
            tabBar.tintColor = barStyle.selectedColor
        }
        for subview in view.subviews {
            updateTabBars(in: subview, using: barStyle)
        }
    }
}

extension View {
    /// Pull-to-refresh wrapper isolated from SwiftUI `.refreshable` structured cancellation
    /// so in-flight network requests finish cleanly without showing spurious "已取消" errors.
    func safeRefreshable(_ action: @escaping @MainActor () async -> Void) -> some View {
        self.refreshable {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    await action()
                    continuation.resume()
                }
            }
        }
    }
}
