import SwiftUI
import UIKit

@main
struct XJTUToolboxApp: App {
    @StateObject private var store = CampusStore()
    @StateObject private var theme = ThemeStore()

    init() {
        Self.configureFixedTabBarAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .environmentObject(theme)
        }
    }

    /// Opaque tab bar whose colors adapt to light / dark mode and the time-of-day accent, without
    /// `isTranslucent = false` (which exposed a black gap) and without a shadow divider line.
    private static func configureFixedTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()

        let barBackground = CampusTheme.dynamicTabBar
        let normalColor = CampusTheme.dynamicTabItem
        let selectedColor = CampusTheme.dynamicAccent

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

        let tabBar = UITabBar.appearance()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        tabBar.shadowImage = UIImage()
        tabBar.unselectedItemTintColor = normalColor
        tabBar.tintColor = selectedColor
    }
}
