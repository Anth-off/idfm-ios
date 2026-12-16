import Foundation
import LigneCore
import UserNotifications

/// Notifications locales : « Prochain arrêt », « Pars maintenant », nouvel itinéraire.
/// Elles sont programmées à l'avance, donc elles arrivent même si l'app est suspendue.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }
    /// Dernière notification immédiate envoyée, par identifiant (garde-fou contre les rafales).
    private var lastImmediate: [String: Date] = [:]
    private var pendingChange: Task<Void, Never>?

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

    /// Remplace toutes les alertes dont l'identifiant commence par `prefix`, sauf celles de `keeping`
    /// (déjà programmées pour sonner d'un instant à l'autre : les reprogrammer les ferait sonner en boucle).
    func schedule(_ alerts: [PlannedAlert], prefix: String, keeping: Set<String> = [], realDate: (Date) -> Date = { $0 }) async {
        let dated = alerts.map { alert in
            var copy = alert
            copy.date = realDate(alert.date)
            return copy
        }
        await enqueue(dated, prefix: prefix, keeping: keeping).value
    }

    /// Conserver l'ordre des demandes pendant les suspensions du centre de notifications. Par exemple,
    /// l'arrêt d'un guidage doit effacer ses rappels avant la programmation du trajet de remplacement.
    private func enqueue(_ alerts: [PlannedAlert], prefix: String, keeping: Set<String> = []) -> Task<Void, Never> {
        let change = Task { [pendingChange] in
            await pendingChange?.value
            await self.replace(alerts, prefix: prefix, keeping: keeping)
        }
        pendingChange = change
        return change
    }

    private func replace(_ alerts: [PlannedAlert], prefix: String, keeping: Set<String>) async {
        let ids = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(prefix) && !keeping.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        for alert in alerts where !keeping.contains(alert.id) {
            let interval = alert.date.timeIntervalSinceNow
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
        await enqueue([], prefix: prefix).value
    }

    func enqueueCancellation(prefix: String) {
        _ = enqueue([], prefix: prefix)
    }

    /// Notification immédiate (ex. nouvel itinéraire proposé alors que l'écran est verrouillé).
    /// Jamais plus d'une toutes les 2 minutes pour un même identifiant.
    func notifyNow(id: String, title: String, body: String, minimumInterval: TimeInterval = 120) async {
        if let last = lastImmediate[id], Date().timeIntervalSince(last) < minimumInterval { return }
        lastImmediate[id] = Date()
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

    /// Plan B d'une alerte de perturbation (envoyé par le serveur) : gares du trajet habituel et lignes à éviter.
    struct PlanB: Sendable, Equatable {
        let origin: String
        let destination: String
        let avoid: [String]
    }

    /// Ouvre le plan B (posé par AppModel) ; gardé s'il arrive avant (app lancée par la notification).
    var onPlanB: ((PlanB) -> Void)? {
        didSet {
            if let onPlanB, let pendingPlanB {
                self.pendingPlanB = nil
                onPlanB(pendingPlanB)
            }
        }
    }
    private var pendingPlanB: PlanB?

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let plan = info["planB"] as? [String: Any],
              let origin = plan["origin"] as? String, let destination = plan["destination"] as? String else { return }
        let request = PlanB(origin: origin, destination: destination, avoid: plan["avoid"] as? [String] ?? [])
        await MainActor.run {
            if let onPlanB = NotificationService.shared.onPlanB {
                onPlanB(request)
            } else {
                NotificationService.shared.pendingPlanB = request
            }
        }
    }
}
