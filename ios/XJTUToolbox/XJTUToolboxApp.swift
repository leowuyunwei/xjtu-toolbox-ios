import SwiftUI
import UIKit

@main
struct XJTUToolboxApp: App {
    @StateObject private var store = CampusStore()

    init() {
        Self.configureFixedTabBarAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .tint(Color.campusBlue)
        }
    }

    /// Locks the bottom tab bar to a single opaque slate-blue-gray surface across both scrolled and scroll-edge
    /// states without forcing `isTranslucent = false` (which shrinks child safe-area frames and exposes a black gap
    /// above the tab bar) and with a transparent shadow image so no black divider bar appears.
    private static func configureFixedTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()

        let barBackground = UIColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
        let normalColor = UIColor(red: 0.28, green: 0.34, blue: 0.45, alpha: 1.0)
        let selectedColor = UIColor(red: 0.20, green: 0.36, blue: 0.91, alpha: 1.0)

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
