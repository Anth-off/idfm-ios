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
        case .tram: return String(localized: "Tram")
        case .bus: return String(localized: "Bus")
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

/// La zone de la carte à l'écran, pour le serveur : son centre et la taille de la zone à demander (degrés), et
/// l'échelle de la carte (sa largeur vue d'aplomb, en degrés de longitude), qui décide des bus. Sur une carte
/// inclinée, la zone visible va jusqu'à l'horizon : on n'en demande que les abords.
struct LiveMapRegion: Equatable {
    var center: Coordinate
    var latitudeSpan: Double
    var longitudeSpan: Double
    var scaleSpan: Double

    init(center: Coordinate, latitudeSpan: Double, longitudeSpan: Double, scaleSpan: Double) {
        self.center = center
        self.latitudeSpan = latitudeSpan
        self.longitudeSpan = longitudeSpan
        self.scaleSpan = scaleSpan
    }

    init(_ region: MKCoordinateRegion) {
        self.init(center: Coordinate(latitude: region.center.latitude, longitude: region.center.longitude),
                  latitudeSpan: region.span.latitudeDelta, longitudeSpan: region.span.longitudeDelta,
                  scaleSpan: region.span.longitudeDelta)
    }
}

/// La carte à l'écran (en relief avec Mapbox, ou Apple Plans), pilotée par le magasin.
@MainActor
protocol LiveMapControlling: AnyObject {
    func setActive(_ active: Bool)
    func setShowsUser(_ shows: Bool)
    func center(on id: String)
    func centerOnUser()
    /// Le véhicule d'une Live Activity touchée : la carte va là où il est et ouvre sa fiche dès qu'il apparaît.
    func focus(on id: String, near position: Coordinate?)
}

/// Les réglages de la carte en relief (menu de l'onglet Carte), gardés d'une ouverture à l'autre.
struct LiveMapOptions: Equatable {
    enum Light: String, CaseIterable, Identifiable {
        case automatic, day, night

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic: return String(localized: "Selon l'heure")
            case .day: return String(localized: "Jour")
            case .night: return String(localized: "Nuit")
            }
        }

        var symbol: String {
            switch self {
            case .automatic: return "clock"
            case .day: return "sun.max"
            case .night: return "moon.stars"
            }
        }
    }

    /// Bâtiments, arbres et véhicules en 3D, carte inclinée ; sinon à plat, avec les pastilles.
    var relief: Bool
    var light: Light
    /// Pluie, neige ou brume sur la carte, d'après le temps qu'il fait à Paris.
    var weather: Bool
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
    @ObservationIgnored weak var map: LiveMapControlling? {
        didSet {
            // Un véhicule demandé avant que la carte soit prête (app ouverte depuis la Live Activity).
            guard map != nil, let pending = pendingFocus else { return }
            pendingFocus = nil
            Task { @MainActor [weak self] in self?.map?.focus(on: pending.id, near: pending.position) }
        }
    }
    @ObservationIgnored private var pendingFocus: (id: String, position: Coordinate?)?
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    /// Le véhicule dont la fiche est ouverte : chaque réponse du serveur le contient, même hors de la zone. Sinon, une
    /// prévision qui le déplaçait hors de la petite zone suivie le laissait figé à l'écran sur son ancienne trajectoire,
    /// loin de ce que dit sa fiche, et la carte qui le suivait restait sur place (« Aucun véhicule… » affiché).
    @ObservationIgnored private var opened: String?
    @ObservationIgnored private var region: LiveMapRegion?
    @ObservationIgnored private var lastQuery: (box: LiveBox, modes: Set<String>, date: Date, truncated: Bool)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var sequence = 0
    /// La demande en cours au serveur : la zone qu'elle couvre, ses modes, son numéro.
    @ObservationIgnored private var inFlight: (box: LiveBox, modes: Set<String>, sequence: Int)?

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
        if !active {
            pending?.cancel()
            focusTask?.cancel()
            pendingFocus = nil
        }
    }

    func toggle(_ filter: LiveMapFilter) {
        if selected.contains(filter.rawValue) {
            selected.remove(filter.rawValue)
        } else {
            selected.insert(filter.rawValue)
        }
    }

    /// Appelé par la carte à la fin de chaque déplacement.
    func regionChanged(_ region: LiveMapRegion) {
        self.region = region
        // Le nombre affiché suit la carte tout de suite (après un zoom, la réponse couvre encore l'ancienne zone).
        if case .live(let shown, let truncated) = status {
            let count = Self.visibleCount(response, in: region)
            if count != shown { status = .live(count: count, truncated: truncated) }
        }
        // Une demande en cours couvre déjà cette zone : la laisser aboutir. La relancer à chaque redite de la carte
        // (au repos, fin d'un geste) pouvait l'annuler sans fin : « Chargement des véhicules… » restait affiché.
        if let flight = inFlight, flight.sequence == sequence {
            let query = query(for: region)
            if flight.modes == query.modes, flight.box.contains(query.visible) { return }
        }
        scheduleRefresh(force: false, delay: 0.35)
    }

    /// Les modes à demander pour cette zone (les bus seulement de près) et ce qu'on en voit.
    private func query(for region: LiveMapRegion) -> (modes: Set<String>, visible: LiveBox) {
        let modes = LiveMapPolicy.modes(selected: selected, longitudeSpan: region.scaleSpan)
        let visible = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                        latitudeSpan: region.latitudeSpan, longitudeSpan: region.longitudeSpan, margin: 0)
        return (modes, visible)
    }

    /// Tant que la carte est à l'écran : une réponse fraîche toutes les 30 s ; toutes les 15 s, fiche d'un véhicule
    /// ouverte.
    func run() async {
        while !Task.isCancelled {
            await refresh(force: true)
            let interval = opened == nil ? LiveMapPolicy.refreshInterval : LiveMapPolicy.openedRefreshInterval
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    func retry() {
        scheduleRefresh(force: true, delay: 0)
    }

    func center(on id: String) {
        map?.center(on: id)
    }

    /// Fiche ouverte (ou fermée) : sa position fraîche tout de suite, de la même réponse du serveur que sa fiche.
    func vehicleOpened(_ id: String?) {
        guard opened != id else { return }
        opened = id
        if id != nil { scheduleRefresh(force: true, delay: 0) }
    }

    func followChanged(_ follow: LiveMapFollow?) {
        if self.follow != follow { self.follow = follow }
    }

    func centerOnUser() {
        map?.centerOnUser()
    }

    /// Toucher la Live Activity d'un véhicule suivi : la carte le retrouve (où il est maintenant, d'après le serveur)
    /// et ouvre sa fiche.
    func focus(on id: String) {
        guard let client else { return }
        focusTask?.cancel()
        pendingFocus = nil
        focusTask = Task { [weak self] in
            let detail = try? await client.detail(id: id)
            guard let self, self.isActive, !Task.isCancelled else { return }
            if let map = self.map {
                map.focus(on: id, near: detail?.pos)
            } else {
                self.pendingFocus = (id, detail?.pos)
            }
        }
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
        let lonSpan = region.longitudeSpan
        let latSpan = region.latitudeSpan
        let modes = LiveMapPolicy.modes(selected: selected, longitudeSpan: region.scaleSpan)
        busesNeedZoom = selected.contains("bus") && !modes.contains("bus")
        guard !modes.isEmpty else {
            sequence += 1
            lastQuery = nil
            publish(.empty)
            status = .idle
            return
        }
        let visible = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                        latitudeSpan: latSpan, longitudeSpan: lonSpan, margin: 0)
        // La zone visible est déjà couverte par une réponse récente et complète : rien à demander.
        if !force, let last = lastQuery, last.modes == modes, !last.truncated, last.box.contains(visible),
           Date().timeIntervalSince(last.date) < LiveMapPolicy.refreshInterval {
            return
        }
        let box = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                    latitudeSpan: latSpan, longitudeSpan: lonSpan)
        sequence += 1
        let request = sequence
        inFlight = (box, modes, request)
        defer { if inFlight?.sequence == request { inFlight = nil } }
        if case .live = status {} else { status = .loading }
        do {
            let response = try await client.vehicles(in: box, modes: modes, limit: LiveMapPolicy.limit(for: modes), including: opened)
            guard request == sequence, !Task.isCancelled else { return }
            lastQuery = (box, modes, Date(), response.truncated)
            publish(response)
            // La zone a pu bouger pendant la demande : compter dans celle affichée maintenant.
            status = .live(count: Self.visibleCount(response, in: self.region ?? region), truncated: response.truncated)
        } catch {
            // Une demande remplacée par une plus récente n'est pas une panne.
            guard request == sequence, !Task.isCancelled else { return }
            status = .failed((error as? LocalizedError)?.errorDescription ?? String(localized: "La carte en temps réel est indisponible pour le moment."))
        }
    }

    /// Les véhicules de la réponse qui sont maintenant dans la partie visible de la carte : la réponse couvre une zone
    /// un peu plus grande (et, juste après un zoom, toute l'ancienne).
    static func visibleCount(_ response: LiveVehicles, in region: LiveMapRegion, now: Date = Date()) -> Int {
        let visible = LiveMapPolicy.box(latitude: region.center.latitude, longitude: region.center.longitude,
                                        latitudeSpan: region.latitudeSpan, longitudeSpan: region.longitudeSpan, margin: 0)
        var count = 0
        for vehicle in response.vehicles {
            guard let position = LiveTrack(vehicle: vehicle, step: response.step).position(at: now) else { continue }
            if position.longitude >= visible.west, position.longitude <= visible.east,
               position.latitude >= visible.south, position.latitude <= visible.north {
                count += 1
            }
        }
        return count
    }

    private func publish(_ response: LiveVehicles) {
        self.response = response
        generation &+= 1
    }
}
