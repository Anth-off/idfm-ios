import BackgroundTasks
import UIKit

/// Notifications (jeton de l'iPhone donné au serveur) et relève des alertes en arrière-plan, quand le serveur
/// ne peut pas les envoyer lui-même.
final class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var onDeviceToken: ((Data) -> Void)?
    @MainActor static var onBackgroundRefresh: (() async -> Void)?

    nonisolated static var refreshIdentifier: String { (Bundle.main.bundleIdentifier ?? "app") + ".alertes" }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshIdentifier, using: nil) { task in
            Self.handle(task)
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.onDeviceToken?(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Sans notifications Apple, l'app relève ses alertes elle-même (à l'ouverture et en arrière-plan).
    }

    /// Prochaine relève des alertes (iOS choisit le moment, au plus tôt dans 30 minutes).
    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    nonisolated private static func handle(_ task: BGTask) {
        scheduleRefresh()
        let work = Task { @MainActor in
            await onBackgroundRefresh?()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
