import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Carte en temps réel : les véhicules d'une zone, tels que les place le serveur (positions estimées d'après les
// heures de passage, pas le GPS des véhicules), avec une trajectoire pour les minutes à venir que l'app suit
// en douceur entre deux réponses.

public struct LiveLine: Codable, Hashable, Sendable {
    public var code: String
    public var mode: String
    public var color: String
    public var text: String

    public init(code: String, mode: String, color: String, text: String) {
        self.code = code
        self.mode = mode
        self.color = color
        self.text = text
    }

    /// Une ligne sans couleur (rare dans les données ouvertes) reste lisible : gris et blanc.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? container.decode(String.self, forKey: .code)) ?? ""
        mode = (try? container.decode(String.self, forKey: .mode)) ?? ""
        let color = (try? container.decode(String.self, forKey: .color)) ?? ""
        let text = (try? container.decode(String.self, forKey: .text)) ?? ""
        self.color = color.isEmpty ? "8A93A3" : color
        self.text = text.isEmpty ? "FFFFFF" : text
    }

    public var transitMode: TransitMode {
        switch mode {
        case "metro": return .metro
        case "rer": return .rer
        case "train": return .train
        case "tram": return .tram
        case "bus": return .bus
        case "cable": return .cable
        default: return .other
        }
    }

    /// Pour les pastilles de l'app (« Métro 1 », « RER A », « Train H », « Bus 38 »).
    public var info: LineInfo {
        let modeName: String
        switch transitMode {
        case .metro: modeName = tr("Métro")
        case .rer: modeName = "RER"
        case .train: modeName = "Train"
        case .tram: modeName = "Tram"
        case .bus: modeName = "Bus"
        case .cable: modeName = tr("Câble")
        case .other: modeName = ""
        }
        return LineInfo(id: nil, code: code, mode: transitMode, modeName: modeName, colorHex: color, textColorHex: text, direction: "")
    }
}

/// Un véhicule recalé sur le GPS d'un voyageur à bord : l'heure de sa position (s) et l'écart avec les horaires (s,
/// positif en retard).
public struct LiveObservation: Codable, Hashable, Sendable {
    public var at: Int
    public var shift: Int

    public init(at: Int, shift: Int) {
        self.at = at
        self.shift = shift
    }
}

public struct LiveVehicle: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var line: String
    public var dest: String
    public var next: String
    public var nextAt: Int
    public var delay: Int?
    public var t0: Int
    public var p: [Int]
    /// Position réelle (GPS d'un voyageur à bord), sinon nil : position estimée d'après les horaires.
    public var observed: LiveObservation?
    /// Affluence signalée à bord, sinon nil.
    public var crowd: ObservedVehicle.Crowd?
    /// Le cap de la voie là où il est (degrés, 0 = nord), dans le sens de sa course : un véhicule qui ne bouge pas
    /// (à quai, au terminus) est orienté ainsi. Nil d'un serveur plus ancien.
    public var heading: Double?
    /// Le tracé exact devant lui (route ou voie), comme `p` ; nil d'un serveur plus ancien.
    public var g: [Int]?
    /// Son avancement le long de `g` : paires [secondes depuis `kt`, fraction du tracé parcourue].
    public var k: [Double]?
    /// L'heure de départ des instants de `k` (secondes depuis 1970).
    public var kt: Int?

    public init(id: String, line: String, dest: String, next: String, nextAt: Int, delay: Int?, t0: Int, p: [Int], heading: Double? = nil) {
        self.id = id
        self.line = line
        self.dest = dest
        self.next = next
        self.nextAt = nextAt
        self.delay = delay
        self.t0 = t0
        self.p = p
        self.heading = heading
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        line = try container.decode(String.self, forKey: .line)
        dest = (try? container.decode(String.self, forKey: .dest)) ?? ""
        next = (try? container.decode(String.self, forKey: .next)) ?? ""
        nextAt = (try? container.decode(Int.self, forKey: .nextAt)) ?? 0
        delay = try? container.decode(Int.self, forKey: .delay)
        t0 = try container.decode(Int.self, forKey: .t0)
        p = try container.decode([Int].self, forKey: .p)
        observed = try? container.decode(LiveObservation.self, forKey: .observed)
        crowd = try? container.decode(ObservedVehicle.Crowd.self, forKey: .crowd)
        heading = (try? container.decode(Double.self, forKey: .heading)).flatMap { $0.isFinite ? $0 : nil }
        g = try? container.decode([Int].self, forKey: .g)
        k = try? container.decode([Double].self, forKey: .k)
        kt = try? container.decode(Int.self, forKey: .kt)
    }

    /// Les points de la trajectoire (un toutes les `step` secondes à partir de `t0`).
    public func track() -> [Coordinate] {
        var points: [Coordinate] = []
        points.reserveCapacity(p.count / 2)
        var lon = 0
        var lat = 0
        var index = 0
        while index + 1 < p.count {
            lon += p[index]
            lat += p[index + 1]
            points.append(Coordinate(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5))
            index += 2
        }
        return points
    }
}

public struct LiveVehicles: Codable, Sendable {
    public var at: Int
    /// L'heure des données (la dernière réponse de PRIM au serveur) ; nil avec un serveur plus ancien.
    public var updated: Int?
    public var step: Int
    public var truncated: Bool
    public var lines: [String: LiveLine]
    public var vehicles: [LiveVehicle]
    /// Le serveur peut suivre un véhicule sur l'écran verrouillé (il a la clé des notifications Apple) ; nil d'un
    /// serveur plus ancien.
    public var follow: Bool?

    public init(at: Int, updated: Int? = nil, step: Int, truncated: Bool, lines: [String: LiveLine], vehicles: [LiveVehicle],
                follow: Bool? = nil) {
        self.at = at
        self.updated = updated
        self.step = step
        self.truncated = truncated
        self.lines = lines
        self.vehicles = vehicles
        self.follow = follow
    }

    /// Un véhicule illisible est ignoré, pas toute la carte.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = try container.decode(Int.self, forKey: .at)
        updated = try? container.decode(Int.self, forKey: .updated)
        step = (try? container.decode(Int.self, forKey: .step)) ?? 10
        truncated = (try? container.decode(Bool.self, forKey: .truncated)) ?? false
        lines = (try? container.decode([String: LiveLine].self, forKey: .lines)) ?? [:]
        vehicles = try container.decode([Lossy<LiveVehicle>].self, forKey: .vehicles).compactMap(\.value)
        follow = try? container.decode(Bool.self, forKey: .follow)
    }

    /// Le serveur reçoit les données de PRIM chaque minute le jour, toutes les 2 min 30 le soir et la nuit : au-delà de
    /// 4 minutes sans nouvelles, PRIM ne répond plus et les positions vieillissent. L'âge des données en minutes, nil quand elles sont fraîches.
    public var lateMinutes: Int? {
        guard let updated, at - updated >= LiveMapPolicy.lateAfter else { return nil }
        return (at - updated) / 60
    }

    public static let empty = LiveVehicles(at: 0, step: 10, truncated: false, lines: [:], vehicles: [])
}

/// Un élément de liste qui ne se décode pas devient nil au lieu de faire échouer toute la liste.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

public struct LiveVehicleDetail: Codable, Sendable {
    public struct Call: Codable, Hashable, Sendable {
        public var name: String
        /// Le passage (le départ, l'heure des horaires).
        public var at: Int
        /// L'arrivée à quai, quand le véhicule y reste avant de repartir à `at` (RER, trains) ; nil sinon.
        public var arr: Int?
        public var delay: Int?

        public init(name: String, at: Int, arr: Int? = nil, delay: Int?) {
            self.name = name
            self.at = at
            self.arr = arr
            self.delay = delay
        }
    }

    public struct Line: Codable, Hashable, Sendable {
        public var id: String
        public var code: String?
        public var mode: String?
        public var color: String?
        public var text: String?
    }

    /// L'arrêt d'où vient le véhicule (le dernier passé).
    public struct Stop: Codable, Hashable, Sendable {
        public var name: String
        public var at: Int

        public init(name: String, at: Int) {
            self.name = name
            self.at = at
        }
    }

    public var id: String
    public var line: Line
    public var dest: String
    public var delay: Int?
    public var prev: Stop?
    public var calls: [Call]
    public var observed: LiveObservation?
    public var crowd: ObservedVehicle.Crowd?
    /// Où il est maintenant (pour y emmener la carte depuis la Live Activity).
    public var pos: Coordinate?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        line = try container.decode(Line.self, forKey: .line)
        dest = (try? container.decode(String.self, forKey: .dest)) ?? ""
        delay = try? container.decode(Int.self, forKey: .delay)
        prev = (try? container.decode(Stop.self, forKey: .prev)).flatMap { $0.name.isEmpty ? nil : $0 }
        calls = ((try? container.decode([Lossy<Call>].self, forKey: .calls)) ?? []).compactMap(\.value).filter { !$0.name.isEmpty }
        observed = try? container.decode(LiveObservation.self, forKey: .observed)
        crowd = try? container.decode(ObservedVehicle.Crowd.self, forKey: .crowd)
        // [longitude, latitude], comme les trajectoires.
        if let values = try? container.decode([Double].self, forKey: .pos), values.count == 2,
           abs(values[1]) <= 90, abs(values[0]) <= 180 {
            pos = Coordinate(latitude: values[1], longitude: values[0])
        } else {
            pos = nil
        }
    }
}

/// La position d'un véhicule à un instant, d'après sa trajectoire déjà décodée : le long de son tracé exact quand le
/// serveur le donne (route, voie), sinon entre ses points pris toutes les 10 secondes.
public struct LiveTrack: Sendable {
    public let points: [Coordinate]
    public let t0: TimeInterval
    public let step: TimeInterval
    /// Le tracé exact et l'avancement le long de lui ; nil d'un serveur plus ancien.
    public let path: LivePath?

    public init(vehicle: LiveVehicle, step: Int) {
        points = vehicle.track()
        t0 = TimeInterval(vehicle.t0)
        self.step = TimeInterval(max(1, step))
        path = LivePath(vehicle: vehicle)
    }

    private init(points: [Coordinate], t0: TimeInterval, step: TimeInterval, path: LivePath?) {
        self.points = points
        self.t0 = t0
        self.step = step
        self.path = path
    }

    /// Cette trajectoire, sans retour en arrière depuis `shown` (là où la précédente montrait le véhicule à `date`) :
    /// voir `LivePath.holding`. Inchangée sans tracé exact, ou quand le véhicule n'est pas derrière.
    public func holding(_ shown: Coordinate?, at date: Date) -> LiveTrack {
        guard let shown, let held = path?.holding(shown, at: date.timeIntervalSince1970) else { return self }
        return LiveTrack(points: points, t0: t0, step: step, path: held)
    }

    /// Position à `date` ; la trajectoire tient au plus 2 minutes après son dernier point, ensuite nil.
    public func position(at date: Date) -> Coordinate? {
        if let path { return path.position(at: date.timeIntervalSince1970) }
        guard let first = points.first else { return nil }
        let index = (date.timeIntervalSince1970 - t0) / step
        let lastIndex = Double(points.count - 1)
        if index > lastIndex + 120 / step { return nil }
        guard index > 0 else { return first }
        guard index < lastIndex else { return points[points.count - 1] }
        let low = Int(index)
        let fraction = index - Double(low)
        let a = points[low]
        let b = points[low + 1]
        return Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                          longitude: a.longitude + (b.longitude - a.longitude) * fraction)
    }

    /// Cap (degrés, 0 = nord) du déplacement à `date`, nil quand le véhicule ne bougera plus d'ici la fin de sa
    /// trajectoire (au terminus).
    public func heading(at date: Date) -> Double? {
        if let path {
            let time = date.timeIntervalSince1970
            return path.moves(after: time) ? path.heading(at: time) : nil
        }
        guard points.count >= 2 else { return nil }
        let index = max(0, min(Double(points.count - 2), (date.timeIntervalSince1970 - t0) / step))
        let low = Int(index)
        // Le premier segment qui bouge à partir de maintenant (un véhicule à quai garde son cap).
        for i in low..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let dx = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180)
            let dy = b.latitude - a.latitude
            if abs(dx) + abs(dy) > 2e-5 { return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
        }
        return nil
    }
}

/// À bord d'un trajet guidé, avec un vrai GPS : la ligne où l'on est (« C01742 »), la position de l'iPhone et le sens
/// où il avance. Dans l'onglet Carte, le véhicule où l'on est suit alors l'iPhone au lieu de son estimation : le serveur
/// ne le recale qu'à la réponse suivante (le 7 décembre, le bus 4451 était dessiné 100 m devant le voyageur assis dedans).
public struct LiveOnBoard: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let line: String
        public let position: Coordinate
        /// Son sens de marche (degrés), s'il est connu.
        public let heading: Double?

        public init(id: String, line: String, position: Coordinate, heading: Double?) {
            self.id = id
            self.line = line
            self.position = position
            self.heading = heading
        }
    }

    public let line: String
    public let position: Coordinate
    /// Le sens où l'iPhone avance (degrés), nil à l'arrêt.
    public let heading: Double?

    public init(line: String, position: Coordinate, heading: Double? = nil) {
        self.line = line
        self.position = position
        self.heading = heading
    }

    /// Le véhicule où l'on est parmi ceux de la carte : celui d'avant tant qu'il reste de la ligne, à moins de 400 m ;
    /// sinon le plus proche de la ligne à moins de 200 m qui va dans le même sens (à 75° près, quand les deux sens sont
    /// connus : pas celui d'en face qui croise le nôtre) ; nil sinon.
    public func vehicle(among candidates: [Candidate], previous: String?) -> String? {
        let ours = candidates.filter { $0.line == line }
        if let previous, let kept = ours.first(where: { $0.id == previous }), kept.position.distance(to: position) <= 400 {
            return previous
        }
        var best: (id: String, distance: Double)?
        for candidate in ours {
            let distance = candidate.position.distance(to: position)
            guard distance <= 200 else { continue }
            if let heading, let other = candidate.heading,
               abs(RideMapPolicy.shortestTurn(from: heading, to: other)) > 75 { continue }
            if best == nil || distance < best!.distance { best = (candidate.id, distance) }
        }
        return best?.id
    }
}

/// Une zone de la carte, en degrés.
public struct LiveBox: Equatable, Sendable {
    public var west: Double
    public var south: Double
    public var east: Double
    public var north: Double

    public init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west
        self.south = south
        self.east = east
        self.north = north
    }

    public func contains(_ other: LiveBox) -> Bool {
        other.west >= west && other.east <= east && other.south >= south && other.north <= north
    }
}

public enum LiveMapPolicy {
    /// Les bus seulement de près (plus de 5 000 véhicules sinon) : zone de moins de ~6 km de large.
    public static let busMaxSpan = 0.08
    /// En deçà, chaque véhicule porte le numéro de sa ligne et une flèche ; au-delà, un simple point coloré.
    public static let badgeMaxSpan = 0.045
    /// Rafraîchissement pendant que la carte est à l'écran (le serveur relit le temps réel toutes les minutes).
    public static let refreshInterval: TimeInterval = 30
    /// Fiche d'un véhicule ouverte : deux fois plus souvent. Un voyageur à bord le recale à tout moment sur le serveur
    /// (sa position GPS), et c'est celui-là qu'on regarde.
    public static let openedRefreshInterval: TimeInterval = 15

    public static func modes(selected: Set<String>, longitudeSpan: Double) -> Set<String> {
        var modes = selected
        if longitudeSpan > busMaxSpan { modes.remove("bus") }
        if modes.contains("rer") { modes.insert("train") }
        if modes.contains("tram") { modes.insert("cable") }
        return modes
    }

    /// Paris entier compte 600 à 800 métros, RER, trains et trams en journée ; de près, les bus s'y ajoutent.
    public static func limit(for modes: Set<String>) -> Int {
        modes.contains("bus") ? 1200 : 1000
    }

    /// Trajectoire demandée : 2 minutes suffisent à une app qui redemande toutes les 30 s (réponses plus légères).
    public static let horizon = 120

    /// Données de PRIM plus vieilles que ça (s) : le temps réel est en retard, la carte le dit.
    public static let lateAfter = 240

    /// Pas de l'animation : chaque seconde de près ; de loin, un véhicule avance de moins d'un point par seconde à
    /// l'écran, et des centaines de pastilles bougent : toutes les 3 s suffisent et ménagent la batterie.
    public static func tickInterval(badges: Bool, reduced: Bool) -> TimeInterval {
        (badges ? 1 : 3) * (reduced ? 2 : 1)
    }

    /// La zone demandée au serveur : la partie visible et une marge, pour que les véhicules qui y entrent en
    /// glissant la carte soient déjà là ; au plus 1,4° × 0,95° (le serveur refuse au-delà de 1,5° × 1°).
    public static func box(latitude: Double, longitude: Double, latitudeSpan: Double, longitudeSpan: Double,
                           margin: Double = 0.15) -> LiveBox {
        let lonSpan = min(1.4, max(0.002, longitudeSpan * (1 + 2 * margin)))
        let latSpan = min(0.95, max(0.002, latitudeSpan * (1 + 2 * margin)))
        return LiveBox(west: longitude - lonSpan / 2, south: latitude - latSpan / 2,
                       east: longitude + lonSpan / 2, north: latitude + latSpan / 2)
    }
}

/// Client de la carte en temps réel (serveur de l'app, jeton de l'app comme pour le relais PRIM).
public final class VehicleClient: @unchecked Sendable {
    public let baseURL: URL
    private let token: String?
    private let session: URLSession

    public init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token?.isEmpty == true ? nil : token
        self.session = session
    }

    /// Les véhicules de la zone [ouest, sud, est, nord].
    public func vehicles(west: Double, south: Double, east: Double, north: Double, modes: Set<String>, limit: Int = 1000) async throws -> LiveVehicles {
        try await vehicles(in: LiveBox(west: west, south: south, east: east, north: north), modes: modes, limit: limit)
    }

    /// `including` : le véhicule dont la fiche est ouverte, renvoyé même hors de la zone (la carte le suit à sa vraie
    /// position, celle de sa fiche).
    public func vehicles(in box: LiveBox, modes: Set<String>, limit: Int = 1000, horizon: Int = LiveMapPolicy.horizon,
                         including: String? = nil) async throws -> LiveVehicles {
        let bbox = [box.west, box.south, box.east, box.north].map { String(format: "%.4f", $0) }.joined(separator: ",")
        var items = [
            URLQueryItem(name: "bbox", value: bbox),
            URLQueryItem(name: "modes", value: modes.sorted().joined(separator: ",")),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "horizon", value: String(horizon)),
        ]
        if let including, !including.isEmpty { items.append(URLQueryItem(name: "include", value: including)) }
        return try await get("v1/vehicles", items)
    }

    public func detail(id: String) async throws -> LiveVehicleDetail {
        try await get("v1/vehicle", [URLQueryItem(name: "id", value: id)])
    }

    func fetch<T: Decodable>(_ path: String, _ items: [URLQueryItem] = []) async throws -> T {
        try await get(path, items)
    }

    /// Une demande qui envoie du JSON et n'attend que son statut (suivi sur l'écran verrouillé).
    func send(_ method: String, _ path: String, body: [String: String]) async throws -> (status: Int, data: Data) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw TransitError.network
        }
    }

    private func get<T: Decodable>(_ path: String, _ items: [URLQueryItem]) async throws -> T {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw TransitError.notConfigured
        }
        components.queryItems = items.isEmpty ? nil : items
        guard let url = components.url else { throw TransitError.notConfigured }
        // Des positions toujours fraîches : jamais une réponse gardée en cache par iOS.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TransitError.network
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: break
        case 401: throw TransitError.unauthorized
        case 503: throw TransitError.server(tr("La carte en temps réel se prépare : réessayez dans une minute."))
        default: throw TransitError.server(tr("La carte en temps réel est indisponible pour le moment."))
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TransitError.decoding
        }
    }
}
