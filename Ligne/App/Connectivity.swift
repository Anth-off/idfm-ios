import Foundation
import Network
import Observation

/// Le réseau de l'iPhone : en ligne ou non, et depuis quand. Sert à dire « Pas de réseau » tout de suite, plutôt
/// qu'une erreur obscure, et à relancer tout seul ce qui a échoué dès que le réseau revient.
@Observable
@MainActor
final class Connectivity {
    static let shared = Connectivity()

    private(set) var isOnline = true
    /// Hors ligne depuis plus de 3 secondes : le bandeau « Pas de réseau » (pas pour un simple passage du Wi-Fi au
    /// réseau mobile).
    private(set) var showsOffline = false
    /// Le moment où le réseau a été perdu (nil en ligne) : les infos affichées datent de là.
    private(set) var offlineSince: Date?
    /// Augmente à chaque retour du réseau, pour relancer les chargements qui avaient échoué.
    private(set) var reconnections = 0

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var pending: Task<Void, Never>?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.update(online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "connectivite", qos: .utility))
    }

    private func update(online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        pending?.cancel()
        if online {
            let wasShown = showsOffline
            offlineSince = nil
            showsOffline = false
            reconnections += 1
            if wasShown {
                Toasts.shared.show(String(localized: "Réseau retrouvé : tout se met à jour"), systemImage: "wifi")
            }
        } else {
            offlineSince = Date()
            pending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, !self.isOnline else { return }
                self.showsOffline = true
            }
        }
    }
}
