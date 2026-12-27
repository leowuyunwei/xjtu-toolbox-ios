import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

final class CampusNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CampusNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

enum CampusBackgroundKeepAlive {
    static let taskIdentifier = "cn.xjtu.toolbox.ios.keepalive"
    private static var registered = false
    @MainActor private static weak var sharedAPI: CampusAPI?
    @MainActor private static weak var sharedStore: CampusStore?

    @MainActor
    static func attach(api: CampusAPI) {
        sharedAPI = api
    }

    @MainActor
    static func attach(store: CampusStore) {
        sharedStore = store
    }

    static func registerHandler() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handleAppRefresh(task: refreshTask)
        }
    }

    static func scheduleNext() {
        let hasSession = !SessionCookieVault.load().isEmpty || CampusCredentialVault.load() != nil
        guard hasSession else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handleAppRefresh(task: BGAppRefreshTask) {
        scheduleNext()
        let lock = NSLock()
        var completed = false
        let finishOnce: (Bool) -> Void = { success in
            lock.lock()
            let shouldComplete = !completed
            completed = true
            lock.unlock()
            if shouldComplete {
                task.setTaskCompleted(success: success)
            }
        }
        let work = Task { @MainActor in
            await CampusLiveActivityStore.pruneExpiredActivitiesGlobal()
            sharedStore?.syncAgendaLiveActivityIfEnabled()
            let api = sharedAPI ?? CampusAPI()
            let ok = await api.backgroundKeepAlive()
            finishOnce(ok)
        }
        task.expirationHandler = {
            work.cancel()
            finishOnce(false)
        }
    }
}

@main
struct XJTUToolboxApp: App {
    @StateObject private var store = CampusStore()
    @StateObject private var theme = ThemeStore()

    init() {
        UNUserNotificationCenter.current().delegate = CampusNotificationDelegate.shared
        CampusBackgroundKeepAlive.registerHandler()
        Self.configureFixedTabBarAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .environmentObject(theme)
                .onAppear {
                    CampusBackgroundKeepAlive.attach(api: store.api)
                    CampusBackgroundKeepAlive.attach(store: store)
                }
        }
    }

    /// Opaque tab bar whose colors adapt to light / dark mode and the time-of-day accent, without
    /// `isTranslucent = false` (which exposed a black gap) and without a shadow divider line.
    private static func configureFixedTabBarAppearance() {
        let barStyle = CampusTheme.makeTabBarAppearance(for: DayPhase.current())
        let tabBar = UITabBar.appearance()
        tabBar.standardAppearance = barStyle.appearance
        tabBar.scrollEdgeAppearance = barStyle.appearance
        tabBar.shadowImage = UIImage()
        tabBar.unselectedItemTintColor = barStyle.normalColor
        tabBar.tintColor = barStyle.selectedColor
    }
}
