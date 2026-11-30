import Foundation
import LigneCore
import MapKit
import Observation

/// Les modes que l'on peut afficher sur la carte en temps réel.
enum LiveMapFilter: String, CaseIterable, Identifiable {
    case metro, rer, tram, bus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .metro: return String(localized: "Métro")
        case .rer: return String(localized: "RER · Train")
        case .tram: return "Tram"
        case .bus: return "Bus"
        }
    }

    var symbol: String {
        switch self {
        case .metro: return TransitMode.metro.symbolName
        case .rer: return TransitMode.rer.symbolName
        case .tram: return TransitMode.tram.symbolName
        case .bus: return TransitMode.bus.symbolName
        }
    }
}

/// Ce que la carte suit : votre position, ou le véhicule dont la fiche est ouverte.
enum LiveMapFollow: Equatable {
    case user
    case vehicle(String)
}

/// Le véhicule touché sur la carte, pour sa fiche.
struct LiveMapSelection: Identifiable, Equatable {
    let vehicle: LiveVehicle
    let line: LiveLine

    var id: String { vehicle.id }
}

/// L'état de la carte en temps réel : la zone affichée, les modes choisis et la dernière réponse du serveur.
/// Le serveur n'est interrogé que pendant que la carte est à l'écran (toutes les 30 s, et quand la zone change).
@MainActor
@Observable
final class LiveMapStore {
    enum Status: Equatable {
        case idle
        case loading
        case live(count: Int, truncated: Bool)
        case failed(String)
        case unavailable
    }

    private(set) var client: VehicleClient?
    /// La dernière réponse ; `generation` change à chaque nouvelle réponse, et la carte l'applique alors.
    private(set) var response = LiveVehicles.empty
    private(set) var generation = 0
    private(set) var status: Status = .idle
    /// Bus choisis, mais carte trop large pour les montrer (des milliers de véhicules).
    private(set) var busesNeedZoom = false
    /// Ce que la carte suit (pour l'état des boutons).
    private(set) var follow: LiveMapFollow?

    var selected: Set<String> {
        didSet {
            UserDefaults.standard.set(selected.sorted().joined(separator: ","), forKey: Self.modesKey)
            scheduleRefresh(force: true, delay: 0)
        }
    }

    /// La carte à l'écran et l'app au premier plan.
    @ObservationIgnored private(set) var isActive = false
    @ObservationIgnored weak var map: LiveMapCoordinator?
    @ObservationIgnored private var region: MKCoordinateRegion?
    @ObservationIgnored private var lastQuery: (box: LiveBox, modes: Set<String>, date: Date, truncated: Bool)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var sequence = 0

    private static let modesKey = "liveMap.modes"

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.modesKey) {
            selected = Set(saved.split(separator: ",").map(String.init))
        } else {
            selected = Set(LiveMapFilter.allCases.map(\.rawValue))
        }
    }

    func configure(client: VehicleClient?) {
        guard self.client == nil else { return }
        self.client = client
        if client == nil { status = .unavailable }
    }

    /// Carte à l'écran (et app au premier plan) ou non : hors de l'écran, ni requêtes, ni animation, ni localisation.
    func setActive(_ active: Bool, showsUser: Bool) {
        isActive = active
        map?.setActive(active)
        map?.setShowsUser(active && showsUser)
        if !active { pending?.cancel() }
    }

    func toggle(_ filter: LiveMapFilter) {
        if selected.contains(filter.rawValue) {
            selected.remove(filter.rawValue)
        } else {
            selected.insert(filter.rawValue)
        }
    }

    /// Appelé par la carte à la fin de chaque déplacement.
    func regionChanged(_ region: MKCoordinateRegion) {
        self.region = region
        scheduleRefresh(force: false, delay: 0.35)
    }

    /// Tant que la carte est à l'écran : une réponse fraîche toutes les 30 s.
    func run() async {
        while !Task.isCancelled {
            await refresh(force: true)
            try? await Task.sleep(nanoseconds: UInt64(LiveMapPolicy.refreshInterval * 1_000_000_000))
        }
    }

    func retry() {
        scheduleRefresh(force: true, delay: 0)
    }

    func center(on id: String) {
        map?.center(on: id)
    }

    func followChanged(_ follow: LiveMapFollow?) {
        if self.follow != follow { self.follow = follow }
    }

    func centerOnUser() {
        map?.centerOnUser()
    }

    private func scheduleRefresh(force: Bool, delay: TimeInterval) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.refresh(force: force)
        }
    }

    private func refresh(force: Bool) async {
        guard isActive, let client, let region else { return }
        let lonSpan = region.span.longitudeDelta
        let modes = LiveMapPolicy.modes(selected: selected, longitudeSpan: lonSpan)
        busesNeedZoom = selected.contains("bus") && !modes.contains("bus")
        guard !modes.isEmpty else {
            sequence += 1
            lastQuery = nil
            publish(.empty)
            status = .idle
            return
        }
        let visible = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                        latitudeSpan: region.span.latitudeDelta, longitudeSpan: lonSpan, margin: 0)
        // La zone visible est déjà couverte par une réponse récente et complète : rien à demander.
        if !force, let last = lastQuery, last.modes == modes, !last.truncated, last.box.contains(visible),
           Date().timeIntervalSince(last.date) < LiveMapPolicy.refreshInterval {
            return
        }
        let box = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                    latitudeSpan: region.span.latitudeDelta, longitudeSpan: lonSpan)
        sequence += 1
        let request = sequence
        if case .live = status {} else { status = .loading }
        do {
            let response = try await client.vehicles(in: box, modes: modes, limit: LiveMapPolicy.limit(for: modes))
            guard request == sequence, !Task.isCancelled else { return }
            lastQuery = (box, modes, Date(), response.truncated)
            publish(response)
            status = .live(count: response.vehicles.count, truncated: response.truncated)
        } catch {
            // Une demande remplacée par une plus récente n'est pas une panne.
            guard request == sequence, !Task.isCancelled else { return }
            status = .failed((error as? LocalizedError)?.errorDescription ?? "La carte en temps réel est indisponible pour le moment.")
        }
    }

    private func publish(_ response: LiveVehicles) {
        self.response = response
        generation &+= 1
    }
}
