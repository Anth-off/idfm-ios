import ActivityKit
import Foundation
import LigneCore
import Observation

/// Un véhicule suivi sur l'écran verrouillé et dans la Dynamic Island, depuis sa fiche sur la carte. La Live Activity
/// démarre avec ce qu'affiche la fiche ; le serveur de l'app la met ensuite à jour par notifications, même l'app
/// fermée, jusqu'au terminus. Un seul véhicule suivi à la fois.
@MainActor
@Observable
final class VehicleFollow {
    static let shared = VehicleFollow()

    /// Le véhicule suivi (nil : aucun).
    private(set) var vehicleID: String?
    /// Pourquoi le suivi demandé n'a pas pu démarrer, pour la fiche (quelques secondes) ; nil : rien à dire.
    private(set) var notice: String?

    /// Le serveur de l'app (nil en démonstration ou sans serveur : rien ne mettrait la Live Activity à jour).
    @ObservationIgnored var client: VehicleClient?
    @ObservationIgnored private var activity: Activity<VehicleActivityAttributes>?
    /// Le jeton de notification de la Live Activity, tel que le serveur le connaît.
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var registeredAt: Date?
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []

    private init() {}

    /// Les notifications de la version de développement passent par le bac à sable d'Apple.
    static var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// Les Live Activities sont permises (Réglages d'iOS) et le serveur peut les mettre à jour.
    var canFollow: Bool { client != nil && ActivityAuthorizationInfo().areActivitiesEnabled }

    func isFollowing(_ id: String) -> Bool { vehicleID == id }

    /// Le bouton de la fiche : suivre ce véhicule, ou arrêter.
    func toggle(_ selection: LiveMapSelection, detail: LiveVehicleDetail?) {
        if vehicleID == selection.id {
            stop()
        } else {
            start(selection, detail: detail)
        }
    }

    private func start(_ selection: LiveMapSelection, detail: LiveVehicleDetail?) {
        guard canFollow else { return }
        stop()
        notice = nil
        let line = selection.line.info
        let destination = detail.map(\.dest).flatMap { $0.isEmpty ? nil : $0 } ?? selection.vehicle.dest
        let attributes = VehicleActivityAttributes(
            vehicleID: selection.id,
            lineCode: line.code,
            lineColorHex: line.colorHex,
            lineTextColorHex: line.textColorHex,
            lineIsRound: line.mode == .metro && line.code.count <= 2,
            modeSymbol: line.mode.symbolName,
            destination: destination
        )
        let now = Date()
        let progress = LiveVehicleProgress(vehicle: selection.vehicle, detail: detail, now: now)
        let state = VehicleActivityAttributes.ContentState(progress: progress, delay: detail?.delay ?? selection.vehicle.delay)
        do {
            let activity = try Activity<VehicleActivityAttributes>.request(
                attributes: attributes,
                // Sans nouvelles du serveur pendant 10 minutes, elle se dit « pas à jour ».
                content: ActivityContent(state: state, staleDate: now.addingTimeInterval(600)),
                pushType: .token
            )
            adopt(activity)
            Statistiques.action("suivi-vehicule")
        } catch {
            // Refusée par iOS (trop de Live Activities en cours, ou désactivées) : rien n'est suivi.
            tell(String(localized: "iOS n'a pas accepté le suivi sur l'écran verrouillé. Vérifiez que les Activités en direct sont autorisées pour Mon Réseau IDF dans Réglages."))
        }
    }

    /// Un message sur la fiche, effacé au bout de 8 secondes.
    private func tell(_ message: String) {
        notice = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if self?.notice == message { self?.notice = nil }
        }
    }

    /// Arrêter le suivi : la Live Activity disparaît tout de suite, le serveur cesse de la mettre à jour.
    func stop() {
        guard let activity else { return }
        let token = self.token
        forget()
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
        unfollow(token)
    }

    /// Au lancement et au retour dans l'app : reprendre la Live Activity encore affichée (une seule), et redonner son
    /// jeton au serveur, qui l'a peut-être oublié (redémarré entre-temps).
    func resume() {
        let alive = Activity<VehicleActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        let current = alive.first { $0.id == activity?.id } ?? alive.first
        for other in alive where other.id != current?.id {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
        guard let current else {
            if activity != nil { forget() }
            return
        }
        if current.id != activity?.id {
            adopt(current)
        } else if let hex = current.pushToken.map(Self.hex) {
            register(hex, for: current)
        }
    }

    private func adopt(_ activity: Activity<VehicleActivityAttributes>) {
        watchers.forEach { $0.cancel() }
        self.activity = activity
        vehicleID = activity.attributes.vehicleID
        token = nil
        registeredAt = nil
        if let data = activity.pushToken { register(Self.hex(data), for: activity) }
        watchers = [
            Task { [weak self] in
                for await data in activity.pushTokenUpdates {
                    guard !Task.isCancelled else { return }
                    self?.register(Self.hex(data), for: activity)
                }
            },
            Task { [weak self] in
                for await state in activity.activityStateUpdates {
                    guard !Task.isCancelled else { return }
                    // Balayée de l'écran verrouillé, ou terminée par le serveur (terminus).
                    if state == .dismissed || state == .ended {
                        self?.ended(activity)
                        return
                    }
                }
            },
        ]
    }

    /// Donne au serveur le jeton de la Live Activity (nouveau, ou après un retour dans l'app).
    private func register(_ hex: String, for activity: Activity<VehicleActivityAttributes>) {
        guard let client, self.activity?.id == activity.id else { return }
        if hex == token, let registeredAt, Date().timeIntervalSince(registeredAt) < 60 { return }
        let previous = token
        token = hex
        registeredAt = Date()
        if let previous, previous != hex { unfollow(previous) }
        let vehicle = activity.attributes.vehicleID
        Task { [weak self] in
            do {
                try await client.follow(vehicle: vehicle, token: hex, environment: Self.environment)
            } catch FollowError.vehicleGone {
                // Le serveur ne voit plus ce véhicule (arrivé, ou sorti des données) : la Live Activity se ferme.
                self?.finish(activity)
            } catch FollowError.unavailable {
                // Le serveur ne peut pas la tenir à jour : mieux vaut pas de Live Activity qu'une Live Activity figée,
                // et le dire plutôt que de la faire disparaître sans un mot.
                if self?.activity?.id == activity.id {
                    self?.stop()
                    self?.tell(String(localized: "Le suivi sur l'écran verrouillé n'est pas disponible pour le moment : le serveur ne peut pas encore le mettre à jour."))
                }
            } catch {
                // Serveur injoignable : la Live Activity garde son dernier état (« pas à jour » au bout de 10 minutes) ;
                // nouvel essai au prochain retour dans l'app.
                if self?.token == hex { self?.registeredAt = nil }
            }
        }
    }

    /// Le véhicule n'est plus suivi par le serveur : la Live Activity affiche le terminus, puis s'en va.
    private func finish(_ activity: Activity<VehicleActivityAttributes>) {
        guard self.activity?.id == activity.id else { return }
        forget()
        var state = activity.content.state
        state.done = true
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(60)))
        }
    }

    private func ended(_ activity: Activity<VehicleActivityAttributes>) {
        guard self.activity?.id == activity.id else { return }
        let token = self.token
        forget()
        unfollow(token)
    }

    private func forget() {
        watchers.forEach { $0.cancel() }
        watchers = []
        activity = nil
        token = nil
        registeredAt = nil
        vehicleID = nil
    }

    private func unfollow(_ token: String?) {
        guard let token, let client else { return }
        Task { try? await client.unfollow(token: token) }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

extension VehicleActivityAttributes.ContentState {
    /// Ce qu'affiche la fiche au moment où le suivi commence (le serveur fait ensuite le même calcul).
    init(progress: LiveVehicleProgress, delay: Int?) {
        let next = progress.upcoming.first
        self.init(
            previous: progress.previous?.name,
            previousAt: progress.previous?.at.timeIntervalSince1970,
            next: next?.name,
            // L'arrivée à quai quand le véhicule y reste (RER, trains), comme le serveur.
            nextAt: next?.arrivesAt.timeIntervalSince1970,
            // À quai (en gare, ou au terminus d'où il part) : l'heure de son départ.
            departAt: progress.docked ? next?.at.timeIntervalSince1970 : nil,
            later: progress.upcoming.dropFirst().prefix(2).map(\.name),
            delay: delay,
            // Le terminus, c'est le serveur qui le dira : sans prochain arrêt connu, on attend sa première mise à jour.
            done: false
        )
    }
}
