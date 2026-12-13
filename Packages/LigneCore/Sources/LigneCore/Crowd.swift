import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Les voyageurs à bord rendent la carte et les horaires exacts pour tous : pendant un trajet guidé, s'ils l'ont
// accepté, l'app envoie la position GPS de leur rame (sans compte ni identifiant de l'appareil : un identifiant tiré
// au hasard pour chaque section). Le serveur recale ce véhicule et décale ses heures de passage suivantes ; l'app
// corrige alors les prochains passages et les itinéraires de ceux qui attendent ce véhicule.

/// La position de la rame, envoyée pendant un trajet guidé.
public struct CrowdProbe: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        /// Secondes depuis 1970.
        public var t: Double
        public var lat: Double
        public var lon: Double
        /// Précision (m).
        public var acc: Double

        public init(t: Double, lat: Double, lon: Double, acc: Double) {
            self.t = t
            self.lat = lat
            self.lon = lon
            self.acc = acc
        }
    }

    /// Identifiant tiré au hasard pour cette section du trajet.
    public var ride: String
    /// Ligne (« C01742 »).
    public var line: String
    /// Numéro du train (RER, Transilien), quand il est connu.
    public var trip: String?
    /// Destination de la course.
    public var dest: String?
    public var points: [Point]

    public init(ride: String, line: String, trip: String?, dest: String?, points: [Point]) {
        self.ride = ride
        self.line = line
        self.trip = trip
        self.dest = dest
        self.points = points
    }
}

/// L'affluence à bord, d'après un voyageur (PRIM ne la donne pas).
public enum CrowdLevel: Int, Codable, Sendable, CaseIterable, Identifiable {
    case seats = 1, standing = 2, full = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .seats: return tr("Places assises")
        case .standing: return tr("Debout")
        case .full: return tr("Bondé")
        }
    }

    public var symbol: String {
        switch self {
        case .seats: return "person"
        case .standing: return "person.2"
        case .full: return "person.3"
        }
    }
}

/// L'affluence signalée d'un toucher, à bord : la ligne, l'arrêt de descente et l'heure d'arrivée qui y est prévue
/// (le serveur en déduit le véhicule), sans position ; avec l'identifiant du trajet si sa position est partagée.
public struct CrowdingReport: Codable, Sendable, Equatable {
    public var ride: String?
    public var line: String
    public var stop: String
    public var at: Int
    public var level: Int
    public var trip: String?

    public init(ride: String?, line: String, stop: String, at: Int, level: CrowdLevel, trip: String?) {
        self.ride = ride
        self.line = line
        self.stop = stop
        self.at = at
        self.level = level.rawValue
        self.trip = trip
    }

    /// Le signalement pour la section où l'on est à bord, ou nil (ligne ou arrêt inconnus).
    public static func make(leg: Leg, level: CrowdLevel, ride: String?) -> CrowdingReport? {
        guard leg.kind == .transit, let line = CrowdCorrection.lineCode(leg.line?.id), let alighting = leg.stops.last,
              let stop = CrowdCorrection.stopKey(alighting.id) else { return nil }
        return CrowdingReport(ride: ride, line: line, stop: stop, at: Int(alighting.arrival.timeIntervalSince1970), level: level, trip: leg.tripName)
    }
}

/// Un véhicule dont des voyageurs à bord ont donné des nouvelles : recalé sur un GPS (heures corrigées aux prochains
/// arrêts) et/ou avec l'affluence signalée.
public struct ObservedVehicle: Codable, Sendable, Equatable {
    public struct Call: Codable, Sendable, Equatable {
        /// Arrêt : « Q:22084 » (quai) ou « SP:45739 » (gare).
        public var key: String
        public var name: String
        /// Heure corrigée (s).
        public var at: Int
        /// Heure annoncée par les horaires en temps réel (s), pour retrouver ce passage.
        public var was: Int

        public init(key: String, name: String, at: Int, was: Int) {
            self.key = key
            self.name = name
            self.at = at
            self.was = was
        }
    }

    public struct Observation: Codable, Sendable, Equatable {
        /// Heure de la position GPS (s).
        public var at: Int
        /// Écart avec les horaires (s) : positif en retard.
        public var shift: Int

        public init(at: Int, shift: Int) {
            self.at = at
            self.shift = shift
        }
    }

    public struct Crowd: Codable, Sendable, Hashable {
        public var level: Int
        /// Heure du signalement (s).
        public var at: Int

        public init(level: Int, at: Int) {
            self.level = level
            self.at = at
        }
    }

    public var id: String
    public var line: String
    public var dest: String
    public var trip: String?
    /// Recalé sur le GPS d'un voyageur (heures corrigées), sinon nil.
    public var observed: Observation?
    /// Affluence signalée à bord, sinon nil.
    public var crowd: Crowd?
    public var calls: [Call]

    public init(id: String, line: String, dest: String, trip: String?, observed: Observation?, crowd: Crowd? = nil, calls: [Call]) {
        self.id = id
        self.line = line
        self.dest = dest
        self.trip = trip
        self.observed = observed
        self.crowd = crowd
        self.calls = calls
    }

    public var crowdLevel: CrowdLevel? { crowd.flatMap { CrowdLevel(rawValue: $0.level) } }
}

public struct ObservedVehicles: Codable, Sendable {
    public var at: Int
    public var vehicles: [ObservedVehicle]

    public init(at: Int, vehicles: [ObservedVehicle]) {
        self.at = at
        self.vehicles = vehicles
    }

    /// Une liste illisible ne fait pas échouer la correction : les véhicules lisibles servent.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = (try? container.decode(Int.self, forKey: .at)) ?? 0
        vehicles = ((try? container.decode([Lossy<ObservedVehicle>].self, forKey: .vehicles)) ?? []).compactMap(\.value)
    }
}

public enum CrowdCorrection {
    /// Écart toléré entre l'heure d'un passage dans l'app et l'heure annoncée que le serveur a corrigée.
    public static let departureTolerance: TimeInterval = 90
    /// Les itinéraires (Navitia) arrondissent et lissent un peu plus.
    public static let journeyTolerance: TimeInterval = 120

    /// « line:IDFM:C01742 » → « C01742 ».
    public static func lineCode(_ id: String?) -> String? {
        guard let id, let range = id.range(of: #"C\d{5}"#, options: .regularExpression) else { return nil }
        return String(id[range])
    }

    /// L'arrêt au format du serveur : « stop_point:IDFM:22084 » ou « STIF:StopPoint:Q:22084: » → « Q:22084 » ;
    /// « stop_point:IDFM:monomodalStopPlace:45739 » ou « STIF:StopArea:SP:45739: » → « SP:45739 ».
    public static func stopKey(_ id: String?) -> String? {
        guard let id else { return nil }
        if let range = id.range(of: #"monomodalStopPlace:\d+"#, options: .regularExpression) {
            return "SP:" + id[range].split(separator: ":").last!
        }
        if let range = id.range(of: #"(StopArea:SP|SP):\d+"#, options: .regularExpression) {
            return "SP:" + id[range].split(separator: ":").last!
        }
        if let range = id.range(of: #"(StopPoint:Q|Q):\d+"#, options: .regularExpression) {
            return "Q:" + id[range].split(separator: ":").last!
        }
        if let range = id.range(of: #"IDFM:\d+$"#, options: .regularExpression) {
            return "Q:" + id[range].split(separator: ":").last!
        }
        return nil
    }

    /// Le passage de ce véhicule à cet arrêt qui correspond à un horaire de l'app : même numéro de train s'ils sont
    /// connus des deux côtés, sinon l'heure annoncée la plus proche (à `tolerance` près).
    static func call(in vehicle: ObservedVehicle, stop key: String, time: Date, trip: String?, tolerance: TimeInterval) -> ObservedVehicle.Call? {
        let candidates = vehicle.calls.filter { $0.key == key }
        if let trip, let vehicleTrip = vehicle.trip {
            guard trip.caseInsensitiveCompare(vehicleTrip) == .orderedSame else { return nil }
            return candidates.min { abs(Double($0.was) - time.timeIntervalSince1970) < abs(Double($1.was) - time.timeIntervalSince1970) }
        }
        return candidates
            .filter { abs(Double($0.was) - time.timeIntervalSince1970) <= tolerance }
            .min { abs(Double($0.was) - time.timeIntervalSince1970) < abs(Double($1.was) - time.timeIntervalSince1970) }
    }

    /// Prochains passages corrigés par les véhicules recalés : l'heure corrigée, marquée « position réelle ».
    /// Chaque véhicule ne corrige qu'un passage par arrêt.
    public static func apply(_ observed: [ObservedVehicle], to departures: [Departure]) -> [Departure] {
        guard !observed.isEmpty else { return departures }
        var used = Set<String>()
        var result = departures
        for index in result.indices {
            let departure = result[index]
            guard let code = lineCode(departure.line.id), let key = stopKey(departure.stopPointID) else { continue }
            var best: (vehicle: ObservedVehicle, call: ObservedVehicle.Call)?
            for vehicle in observed where vehicle.line == code && !used.contains("\(vehicle.id)|\(key)") {
                guard let call = call(in: vehicle, stop: key, time: departure.time, trip: departure.tripName, tolerance: departureTolerance) else { continue }
                if best == nil || abs(Double(call.was) - departure.time.timeIntervalSince1970) < abs(Double(best!.call.was) - departure.time.timeIntervalSince1970) {
                    best = (vehicle, call)
                }
            }
            guard let best else { continue }
            used.insert("\(best.vehicle.id)|\(key)")
            if let observed = best.vehicle.observed {
                result[index].time = Date(timeIntervalSince1970: TimeInterval(best.call.at))
                result[index].isRealtime = true
                result[index].observedAt = Date(timeIntervalSince1970: TimeInterval(observed.at))
            }
            if let level = best.vehicle.crowdLevel { result[index].crowding = level }
        }
        return result.sorted { $0.time < $1.time }
    }

    /// Itinéraires corrigés : chaque ligne à prendre dont le véhicule est recalé part (et arrive) à l'heure corrigée ;
    /// la marche qui suit est décalée, pas la ligne suivante (`Journey.delayed`).
    public static func apply(_ observed: [ObservedVehicle], to journeys: [Journey]) -> [Journey] {
        guard !observed.isEmpty else { return journeys }
        return journeys.map { apply(observed, to: $0) }
    }

    public static func apply(_ observed: [ObservedVehicle], to journey: Journey) -> Journey {
        var copy = journey
        for index in journey.legs.indices where journey.legs[index].kind == .transit {
            let leg = copy.legs[index]
            guard let code = lineCode(leg.line?.id), let boarding = leg.stops.first, let key = stopKey(boarding.id) else { continue }
            var match: (vehicle: ObservedVehicle, call: ObservedVehicle.Call)?
            for vehicle in observed where vehicle.line == code {
                if let call = call(in: vehicle, stop: key, time: leg.departure, trip: leg.tripName, tolerance: journeyTolerance) {
                    match = (vehicle, call)
                    break
                }
            }
            guard let match else { continue }
            if let level = match.vehicle.crowdLevel { copy.legs[index].crowding = level }
            guard let observed = match.vehicle.observed else { continue }
            let delta = TimeInterval(match.call.at) - leg.departure.timeIntervalSince1970
            if abs(delta) >= 1 { copy = copy.delayed(by: delta, fromLeg: index) }
            copy.legs[index].isRealtime = true
            copy.legs[index].observedAt = Date(timeIntervalSince1970: TimeInterval(observed.at))
            // L'arrivée, si le véhicule la connaît, à son heure corrigée à elle.
            if let alighting = leg.stops.last, let arrivalKey = stopKey(alighting.id),
               let arrival = match.vehicle.calls.first(where: { $0.key == arrivalKey && $0.at >= match.call.at }) {
                let arrivalDelta = TimeInterval(arrival.at) - copy.legs[index].arrival.timeIntervalSince1970
                if abs(arrivalDelta) >= 1 {
                    copy = copy.delayed(by: arrivalDelta, fromLeg: index, stop: max(0, leg.stops.count - 1))
                }
            }
        }
        return copy
    }

    /// Les lignes (« C01742 ») de ces horaires et itinéraires, pour ne demander que les véhicules utiles.
    public static func lines(of departures: [Departure]) -> Set<String> {
        Set(departures.compactMap { lineCode($0.line.id) })
    }

    public static func lines(of journeys: [Journey]) -> Set<String> {
        Set(journeys.flatMap(\.transitLegs).compactMap { lineCode($0.line?.id) })
    }
}

/// Les positions de la rame à envoyer pendant une section du trajet : un vrai GPS seulement (pas le Wi-Fi d'une
/// gare souterraine), une position toutes les 5 s au plus, envoyées par lots toutes les 20 s. Un nouvel identifiant
/// tiré au hasard à chaque section : rien ne relie deux sections, ni deux trajets, ni l'appareil.
public struct CrowdRecorder: Sendable {
    public static let pointSpacing: TimeInterval = 5
    public static let sendEvery: TimeInterval = 20
    public static let maxAccuracy: Double = 50

    public private(set) var ride = CrowdRecorder.newRide()
    private var legID: String?
    private var points: [CrowdProbe.Point] = []
    private var lastSent: Date?

    public init() {}

    private static func newRide() -> String { UUID().uuidString.lowercased() }

    /// À chaque mise à jour du guidage : `leg` est la section où l'on est à bord (nil sinon). Retourne un lot à
    /// envoyer, ou nil.
    public mutating func record(leg: Leg?, fix: (coordinate: Coordinate, accuracy: Double, at: Date)?, hasGPS: Bool, now: Date) -> CrowdProbe? {
        guard let leg, leg.kind == .transit, let line = CrowdCorrection.lineCode(leg.line?.id) else {
            legID = nil
            points = []
            lastSent = nil
            return nil
        }
        if leg.id != legID {
            legID = leg.id
            ride = Self.newRide()
            points = []
            lastSent = nil
        }
        if let fix, hasGPS, fix.accuracy <= Self.maxAccuracy, now.timeIntervalSince(fix.at) < 15,
           points.last.map({ fix.at.timeIntervalSince1970 - $0.t >= Self.pointSpacing }) ?? true {
            points.append(.init(t: fix.at.timeIntervalSince1970, lat: fix.coordinate.latitude, lon: fix.coordinate.longitude, acc: fix.accuracy))
        }
        guard let first = points.first, let last = points.last,
              now.timeIntervalSince(lastSent ?? .distantPast) >= Self.sendEvery else { return nil }
        // Le premier lot montre au moins 10 s de route (le serveur en déduit le sens de marche).
        if lastSent == nil, last.t - first.t < 10 { return nil }
        // Rien de nouveau depuis le dernier lot (sous terre) : on attend.
        if lastSent != nil, points.count < 2 { return nil }
        let probe = CrowdProbe(ride: ride, line: line, trip: leg.tripName, dest: leg.line?.shortDirection, points: points)
        // La dernière position reste : le lot suivant part d'elle (sens de marche d'un lot à l'autre).
        points = [last]
        lastSent = now
        return probe
    }
}

/// La ponctualité habituelle d'une ligne à un arrêt, pour ce créneau d'une heure (jour de semaine, samedi ou
/// dimanche), mesurée par le serveur sur les dernières semaines : retard moyen et part des passages en retard de
/// 5 min ou plus. Seulement les lignes dont l'heure prévue est publiée (RER C, D, E, Transilien, une partie des bus).
public struct Reliability: Codable, Hashable, Sendable {
    /// Passages mesurés (pondérés : les plus récents comptent plus).
    public var n: Int
    /// Retard moyen (s).
    public var delay: Int
    /// Part des passages en retard de 5 min ou plus (0 à 1).
    public var late: Double

    public init(n: Int, delay: Int, late: Double) {
        self.n = n
        self.delay = delay
        self.late = late
    }

    public var isOftenLate: Bool { delay >= 180 || late >= 0.25 }
    public var isDependable: Bool { delay < 60 && late <= 0.05 }

    /// « D'habitude 4 min de retard à cette heure (23 % de retards de 5 min ou plus) ».
    public var label: String {
        let minutes = Int((Double(delay) / 60).rounded())
        let share = Int((late * 100).rounded())
        if minutes == 0 { return share >= 5 ? tr("D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus)", share) : tr("D'habitude à l'heure à cette heure-ci") }
        return tr("D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus)", minutes, share)
    }

    /// La clé d'une section : sa ligne, son arrêt de montée et l'heure de départ (« C01742|SP:45739@1796112000 »).
    public static func key(for leg: Leg) -> String? {
        guard leg.kind == .transit, let line = CrowdCorrection.lineCode(leg.line?.id), let boarding = leg.boardingStop,
              let stop = CrowdCorrection.stopKey(boarding.id) else { return nil }
        let time = boarding.baseDeparture ?? boarding.departure
        return "\(line)|\(stop)@\(Int(time.timeIntervalSince1970))"
    }
}

/// Client du partage à bord (serveur de l'app, jeton de l'app comme pour la carte).
public final class CrowdClient: @unchecked Sendable {
    public let baseURL: URL
    private let token: String?
    private let session: URLSession

    public init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token?.isEmpty == true ? nil : token
        self.session = session
    }

    /// Envoie les positions de la rame ; une erreur est sans conséquence (la suivante repart 20 s plus tard).
    public func send(_ probe: CrowdProbe) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/probes"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        request.httpBody = try JSONEncoder().encode(probe)
        let (_, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TransitError.server(tr("Position non envoyée"))
        }
    }

    /// Signale l'affluence à bord (sans position).
    public func report(_ crowding: CrowdingReport) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/crowding"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        request.httpBody = try JSONEncoder().encode(crowding)
        let (_, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TransitError.server(tr("Affluence non envoyée"))
        }
    }

    /// La ponctualité habituelle de ces sections (clés de `Reliability.key`), au plus 30 ; celles qui n'ont pas assez de
    /// passages mesurés n'y sont pas.
    public func reliability(keys: Set<String>) async throws -> [String: Reliability] {
        guard !keys.isEmpty,
              var components = URLComponents(url: baseURL.appendingPathComponent("v1/reliability"), resolvingAgainstBaseURL: false) else { return [:] }
        components.queryItems = [URLQueryItem(name: "keys", value: keys.sorted().prefix(30).joined(separator: ","))]
        guard let url = components.url else { return [:] }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return [:] }
        struct Body: Decodable { let results: [String: Reliability]? }
        return (try? JSONDecoder().decode(Body.self, from: data).results) ?? [:]
    }

    /// Le tracé réel de ces sections (au plus 12), dans l'ordre : la voie de la ligne d'un arrêt à l'autre ; nil pour
    /// une section qui n'est pas sur les voies connues de sa ligne.
    public func tracks(_ sections: [RailTrack.Section]) async throws -> [[Coordinate]?] {
        guard !sections.isEmpty else { return [] }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/tracks"), timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        struct Payload: Encodable { let sections: [RailTrack.Section] }
        request.httpBody = try JSONEncoder().encode(Payload(sections: sections))
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TransitError.server(tr("Tracés indisponibles"))
        }
        struct Body: Decodable {
            struct Track: Decodable { let g: [Int] }
            let sections: [Track?]
        }
        let body = try JSONDecoder().decode(Body.self, from: data)
        guard body.sections.count == sections.count else { throw TransitError.decoding }
        return body.sections.map { $0.map { RailTrack.decode($0.g) } }
    }

    /// Les véhicules recalés de ces lignes (au plus 30).
    public func observed(lines: Set<String>) async throws -> [ObservedVehicle] {
        guard !lines.isEmpty,
              var components = URLComponents(url: baseURL.appendingPathComponent("v1/observed"), resolvingAgainstBaseURL: false) else { return [] }
        components.queryItems = [URLQueryItem(name: "lines", value: lines.sorted().prefix(30).joined(separator: ","))]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return [] }
        return try JSONDecoder().decode(ObservedVehicles.self, from: data).vehicles
    }
}

/// Les véhicules recalés déjà demandés, gardés 15 s ; après un échec, le serveur n'est plus interrogé pendant une
/// minute (les horaires s'affichent alors tels quels, sans attendre).
actor ObservedCache {
    private var entries: [String: (at: Date, vehicles: [ObservedVehicle])] = [:]
    private var pausedUntil = Date.distantPast

    func vehicles(lines: Set<String>, now: Date, fetch: @Sendable (Set<String>) async throws -> [ObservedVehicle]) async -> [ObservedVehicle] {
        guard !lines.isEmpty, now >= pausedUntil else { return [] }
        let key = lines.sorted().joined(separator: ",")
        if let entry = entries[key], now.timeIntervalSince(entry.at) < 15 { return entry.vehicles }
        do {
            let vehicles = try await fetch(lines)
            entries[key] = (now, vehicles)
            if entries.count > 50 { entries = entries.filter { now.timeIntervalSince($0.value.at) < 15 } }
            return vehicles
        } catch {
            pausedUntil = now.addingTimeInterval(60)
            return []
        }
    }
}

/// La ponctualité habituelle déjà demandée, gardée une heure (elle bouge à peine) ; après un échec, une minute de pause.
actor ReliabilityCache {
    private var entries: [String: (at: Date, value: Reliability?)] = [:]
    private var pausedUntil = Date.distantPast

    func values(keys: Set<String>, now: Date, fetch: @Sendable (Set<String>) async throws -> [String: Reliability]) async -> [String: Reliability] {
        let missing = keys.filter { key in entries[key].map { now.timeIntervalSince($0.at) >= 3600 } ?? true }
        if !missing.isEmpty, now >= pausedUntil {
            do {
                let found = try await fetch(Set(missing))
                for key in missing { entries[key] = (now, found[key]) }
                if entries.count > 2000 { entries = entries.filter { now.timeIntervalSince($0.value.at) < 3600 } }
            } catch {
                pausedUntil = now.addingTimeInterval(60)
            }
        }
        var result: [String: Reliability] = [:]
        for key in keys { if let value = entries[key]?.value { result[key] = value } }
        return result
    }
}

/// Un service de transport dont les horaires sont corrigés par les véhicules que des voyageurs à bord ont recalés :
/// prochains passages, arrivées, itinéraires (et donc le guidage). Lire ces corrections n'envoie rien de personnel :
/// seulement les lignes concernées.
public final class CrowdCorrectedService: TransitService, @unchecked Sendable {
    private let base: TransitService
    private let client: CrowdClient
    private let cache = ObservedCache()
    private let reliabilityCache = ReliabilityCache()
    private let trackCache = RailTrackCache()

    public init(base: TransitService, client: CrowdClient) {
        self.base = base
        self.client = client
    }

    public var isDemo: Bool { base.isDemo }

    public func places(matching query: String, near: Coordinate?) async throws -> [Place] {
        try await base.places(matching: query, near: near)
    }

    public func journeys(_ request: JourneyRequest) async throws -> [Journey] {
        let journeys = try await base.journeys(request)
        let corrected = CrowdCorrection.apply(await observed(CrowdCorrection.lines(of: journeys)), to: journeys)
        // La voie réelle des RER, trains, métros et trams, en même temps que la ponctualité habituelle.
        async let tracks = railTracks(for: corrected.flatMap(\.legs))
        let reliable = await withReliability(corrected)
        let found = await tracks
        return reliable.map { RailTrack.applying(found, to: $0) }
    }

    public func railTracks(for legs: [Leg]) async -> [String: [Coordinate]] {
        let sections = legs.compactMap(RailTrack.section(for:))
        guard !sections.isEmpty else { return [:] }
        let client = self.client
        return await trackCache.tracks(for: sections, now: Date()) { batch in try await client.tracks(batch) }
    }

    /// Chaque section en transport reçoit sa ponctualité habituelle (« d'habitude 4 min de retard à cette heure »).
    private func withReliability(_ journeys: [Journey]) async -> [Journey] {
        let keys = Set(journeys.flatMap(\.legs).compactMap(Reliability.key(for:)))
        guard !keys.isEmpty else { return journeys }
        let client = self.client
        let found = await reliabilityCache.values(keys: keys, now: Date()) { keys in try await client.reliability(keys: keys) }
        guard !found.isEmpty else { return journeys }
        return journeys.map { journey in
            var copy = journey
            for index in copy.legs.indices {
                if let key = Reliability.key(for: copy.legs[index]) { copy.legs[index].reliability = found[key] }
            }
            return copy
        }
    }

    public func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure] {
        let departures = try await base.departures(stopPointID: stopPointID, lineID: lineID, count: count)
        return CrowdCorrection.apply(await observed(CrowdCorrection.lines(of: departures)), to: departures)
    }

    public func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] {
        let arrivals = try await base.arrivals(stopPointID: stopPointID, lineID: lineID, count: count)
        return CrowdCorrection.apply(await observed(CrowdCorrection.lines(of: arrivals)), to: arrivals)
    }

    public func platformHints(stopPointID: String) async throws -> [Departure] {
        try await base.platformHints(stopPointID: stopPointID)
    }

    public func passages(stopPointID: String, line: LineInfo, arrivals: Bool, count: Int) async throws -> [Departure] {
        let passages = try await base.passages(stopPointID: stopPointID, line: line, arrivals: arrivals, count: count)
        return CrowdCorrection.apply(await observed(CrowdCorrection.lines(of: passages)), to: passages)
    }

    public func lineStatuses() async throws -> [LineStatus] {
        try await base.lineStatuses()
    }

    private func observed(_ lines: Set<String>) async -> [ObservedVehicle] {
        let client = self.client
        return await cache.vehicles(lines: lines, now: Date()) { lines in try await client.observed(lines: lines) }
    }
}
