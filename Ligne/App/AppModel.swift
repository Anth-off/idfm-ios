import Foundation
import LigneCore
import Observation

enum LoadState: Equatable {
    case idle, loading, loaded, failed(String)

    var isLoading: Bool { self == .loading }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

enum JourneySort: String, CaseIterable, Identifiable {
    case fastest = "Plus rapide"
    case lessWalking = "Moins de marche"
    case fewerTransfers = "Moins de changements"

    var id: String { rawValue }
}

/// État partagé de l'app : recherche, résultats, favoris, trafic et guidage en cours.
@Observable
@MainActor
final class AppModel {
    let config: AppConfig
    let location = LocationService()

    private(set) var service: TransitService

    var forceDemo: Bool {
        didSet {
            UserDefaults.standard.set(forceDemo, forKey: Keys.forceDemo)
            service = Self.makeService(config: config, forceDemo: forceDemo)
            journeys = []
            journeyLoad = .idle
            Task { await refreshTraffic() }
        }
    }

    // Recherche
    var origin: Place?          // nil : position actuelle
    var destination: Place?
    var date: Date?             // nil : maintenant
    var timeMode: JourneyRequest.TimeMode = .departure
    var wheelchair = false

    // Résultats
    private(set) var journeys: [Journey] = []
    private(set) var journeyLoad: LoadState = .idle
    var sort: JourneySort = .fastest
    var selectedJourneyID: Journey.ID?

    // Trafic
    private(set) var statuses: [LineStatus] = []
    private(set) var trafficLoad: LoadState = .idle
    private(set) var trafficUpdated: Date?

    // Favoris et lieux récents
    var home: Place? { didSet { Self.save(home, key: Keys.home) } }
    var work: Place? { didSet { Self.save(work, key: Keys.work) } }
    private(set) var recents: [Place] = []

    // Guidage
    var guidance: GuidanceSession?

    init(config: AppConfig = .load()) {
        self.config = config
        let forceDemo = UserDefaults.standard.bool(forKey: Keys.forceDemo)
        self.forceDemo = forceDemo
        self.service = Self.makeService(config: config, forceDemo: forceDemo)
        self.home = Self.load(Place.self, key: Keys.home)
        self.work = Self.load(Place.self, key: Keys.work)
        self.recents = Self.load([Place].self, key: Keys.recents) ?? []
        resumeActiveTrip()
    }

    /// Reprend le guidage interrompu (mise à jour de l'app, redémarrage).
    private func resumeActiveTrip() {
        guard let trip = ActiveTripStore.load(), !service.isDemo else { return }
        let session = GuidanceSession(
            journey: trip.journey,
            service: service,
            location: location,
            shareClient: shareClient,
            plannedArrival: trip.plannedArrival,
            share: shareClient == nil ? nil : trip.share,
            followers: trip.followers ?? [],
            lastSentArrival: trip.lastSentArrival
        )
        guidance = session
        session.start()
    }

    var isDemo: Bool { service.isDemo }

    /// Partage en direct : seulement avec le relais, qui héberge la page web.
    var shareClient: TripShareClient? {
        guard case .proxy(let url, let token) = config.source else { return nil }
        return TripShareClient(baseURL: url, token: token)
    }

    /// « Pars maintenant » : rappel 2 minutes avant l'heure de départ du trajet.
    func scheduleLeaveReminder(for journey: Journey) async -> String {
        guard let alert = TripAlerts.leaveNow(for: journey), alert.date.timeIntervalSinceNow > 30 else {
            return "Départ trop proche pour un rappel."
        }
        guard await NotificationService.shared.requestAuthorization() else {
            return "Autorisez les notifications de Ligne dans Réglages iOS."
        }
        await NotificationService.shared.schedule([alert], prefix: TripAlerts.leavePrefix)
        return "Rappel à \(LigneFormat.time(alert.date))"
    }

    /// Le départ réel : le lieu choisi, sinon la position GPS (ou Oberkampf en démo).
    var resolvedOrigin: Place? {
        if let origin { return origin }
        if let here = location.coordinate { return .currentLocation(here) }
        return isDemo ? DemoService.oberkampf : nil
    }

    var originLabel: String {
        if let origin { return origin.label }
        if isDemo && location.coordinate == nil { return "Ma position · Oberkampf (démo)" }
        return location.isDenied ? "Choisir un point de départ" : "Ma position"
    }

    var sortedJourneys: [Journey] {
        switch sort {
        case .fastest:
            return journeys.sorted { $0.arrival < $1.arrival }
        case .lessWalking:
            return journeys.sorted { ($0.walkingDuration, $0.arrival) < ($1.walkingDuration, $1.arrival) }
        case .fewerTransfers:
            return journeys.sorted { ($0.transfers, $0.arrival) < ($1.transfers, $1.arrival) }
        }
    }

    var selectedJourney: Journey? {
        sortedJourneys.first { $0.id == selectedJourneyID } ?? sortedJourneys.first
    }

    var worstStatuses: [LineStatus] {
        statuses.filter { $0.level != .normal }.sorted { $0.level > $1.level }
    }

    // MARK: Actions

    func swapPlaces() {
        let currentOrigin = origin ?? location.coordinate.map(Place.currentLocation)
        origin = destination
        destination = currentOrigin
    }

    func searchJourneys() async {
        guard let destination else {
            journeyLoad = .failed("Choisissez une destination.")
            return
        }
        guard let from = resolvedOrigin else {
            journeyLoad = .failed("Activez la localisation ou choisissez un point de départ.")
            return
        }
        journeyLoad = .loading
        do {
            let request = JourneyRequest(from: from, to: destination, date: date, timeMode: timeMode, wheelchair: wheelchair)
            let found = try await service.journeys(request)
            journeys = found
            selectedJourneyID = sortedJourneys.first?.id
            journeyLoad = .loaded
            remember(destination)
        } catch {
            journeys = []
            journeyLoad = .failed(error.localizedDescription)
        }
    }

    func refreshTraffic() async {
        if trafficLoad.isLoading { return }
        trafficLoad = .loading
        do {
            statuses = try await service.lineStatuses()
            trafficUpdated = Date()
            trafficLoad = .loaded
        } catch {
            trafficLoad = .failed(error.localizedDescription)
        }
    }

    func startGuidance(_ journey: Journey) {
        guidance?.stop()
        let session = GuidanceSession(journey: journey, service: service, location: location, shareClient: shareClient)
        guidance = session
        session.start()
    }

    func stopGuidance() {
        guidance?.stop()
        guidance = nil
    }

    func remember(_ place: Place) {
        guard place.kind != .currentLocation else { return }
        recents.removeAll { $0.id == place.id }
        recents.insert(place, at: 0)
        recents = Array(recents.prefix(8))
        Self.save(recents, key: Keys.recents)
    }

    // MARK: Persistance

    private enum Keys {
        static let forceDemo = "forceDemo"
        static let home = "favorite.home"
        static let work = "favorite.work"
        static let recents = "recents"
    }

    private static func makeService(config: AppConfig, forceDemo: Bool) -> TransitService {
        if forceDemo { return DemoService() }
        switch config.source {
        case .proxy(let url, let token):
            return PrimClient(baseURL: url, token: token)
        case .direct(let key):
            return PrimClient(baseURL: PrimClient.directBaseURL, token: key, authHeader: "apikey")
        case .demo:
            return DemoService()
        }
    }

    private static func save<T: Encodable>(_ value: T?, key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
