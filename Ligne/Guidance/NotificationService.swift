import Foundation
import LigneCore
import UserNotifications

/// Notifications locales : « Prochain arrêt », « Pars maintenant », nouvel itinéraire.
/// Elles sont programmées à l'avance, donc elles arrivent même si l'app est suspendue.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    func configure() {
        center.delegate = self
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }

    /// Remplace toutes les alertes dont l'identifiant commence par `prefix`.
    func schedule(_ alerts: [PlannedAlert], prefix: String, realDate: (Date) -> Date = { $0 }) async {
        await cancel(prefix: prefix)
        for alert in alerts {
            let interval = realDate(alert.date).timeIntervalSinceNow
            guard interval > 2 else { continue }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.threadIdentifier = "trajet"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: trigger))
        }
    }

    func cancel(prefix: String) async {
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Notification immédiate (ex. nouvel itinéraire proposé alors que l'écran est verrouillé).
    func notifyNow(id: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "trajet"
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // Afficher aussi les alertes quand l'app est ouverte.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
