import Foundation

/// Lecture des réponses du serveur des comptes (dates ISO 8601, à la milliseconde ou non).
public enum ServerCoding {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = precise.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: tr("Date illisible : %@", text))
        }
        return decoder
    }
}

/// Un signalement des voyageurs : un retard, un train supprimé ou un trafic interrompu sur une ligne,
/// avant l'annonce officielle. Regroupe tous les voyageurs qui ont signalé ou confirmé la même chose.
public struct CommunityReport: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case delay, cancelled, interrupted

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .delay: return "Retard"
            case .cancelled: return tr("Supprimé")
            case .interrupted: return "Interrompu"
            }
        }

        public var symbol: String {
            switch self {
            case .delay: return "clock.badge.exclamationmark"
            case .cancelled: return "xmark.circle"
            case .interrupted: return "exclamationmark.octagon"
            }
        }

        /// « un retard », « un train supprimé »…
        public func phrase(for mode: TransitMode?, minutes: Int? = nil) -> String {
            switch self {
            case .delay: return minutes.map { tr("un retard (~%@ min)", $0) } ?? tr("un retard")
            case .cancelled: return mode == .bus ? tr("un bus supprimé") : (mode == .tram ? tr("un tram supprimé") : tr("un train supprimé"))
            case .interrupted: return tr("un trafic interrompu")
            }
        }
    }

    public var key: String
    public var line: LineInfo?
    public var direction: String?
    public var kind: Kind
    public var minutes: Int?
    public var stops: [String]
    /// Voyageurs qui l'ont signalé ou confirmé.
    public var count: Int
    public var confirmed: Bool
    public var firstAt: Date
    public var lastAt: Date
    /// Signalé par moi.
    public var mine: Bool
    /// « confirm » ou « deny » si j'ai donné mon avis.
    public var myVote: String?

    public var id: String { key }

    public init(key: String, line: LineInfo?, direction: String?, kind: Kind, minutes: Int?, stops: [String], count: Int,
                confirmed: Bool, firstAt: Date, lastAt: Date, mine: Bool = false, myVote: String? = nil) {
        self.key = key
        self.line = line
        self.direction = direction
        self.kind = kind
        self.minutes = minutes
        self.stops = stops
        self.count = count
        self.confirmed = confirmed
        self.firstAt = firstAt
        self.lastAt = lastAt
        self.mine = mine
        self.myVote = myVote
    }

    enum CodingKeys: String, CodingKey {
        case key, line, direction, kind, minutes, stops, count, confirmed, firstAt, lastAt, mine, myVote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        // Une ligne mal formée n'empêche pas d'afficher le signalement.
        line = try? c.decode(LineInfo.self, forKey: .line)
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        kind = try c.decode(Kind.self, forKey: .kind)
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes)
        stops = try c.decodeIfPresent([String].self, forKey: .stops) ?? []
        count = try c.decode(Int.self, forKey: .count)
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? (count >= 2)
        firstAt = try c.decode(Date.self, forKey: .firstAt)
        lastAt = try c.decode(Date.self, forKey: .lastAt)
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
        myVote = try c.decodeIfPresent(String.self, forKey: .myVote)
    }

    /// « 3 voyageurs signalent un retard (~10 min) »
    public var summary: String {
        let who = count >= 2 ? tr("%@ voyageurs signalent", count) : tr("Un voyageur signale")
        return "\(who) \(kind.phrase(for: line?.mode, minutes: minutes))"
    }

    /// Concerne-t-il cette ligne (et ce sens, s'il est connu des deux côtés) ?
    public func concerns(_ other: LineInfo, direction otherDirection: String? = nil) -> Bool {
        guard let line else { return false }
        let sameLine: Bool
        if let a = line.id, let b = other.id {
            sameLine = a == b
        } else {
            sameLine = line.mode == other.mode && line.code.caseInsensitiveCompare(other.code) == .orderedSame
        }
        guard sameLine else { return false }
        guard let direction, !direction.isEmpty, let otherDirection, !otherDirection.isEmpty else { return true }
        return Self.simplified(direction) == Self.simplified(otherDirection)
            || Self.simplified(otherDirection).contains(Self.simplified(direction))
            || Self.simplified(direction).contains(Self.simplified(otherDirection))
    }

    static func simplified(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Clé d'une ligne pour le serveur (identifiant IDFM, sinon mode et code).
    public static func lineKey(_ line: LineInfo) -> String {
        if let id = line.id, id.hasPrefix("line:") { return id }
        return "\(line.mode.rawValue):\(simplified(line.code))"
    }
}

/// Une alerte calculée par le serveur (perturbation, signalement, travaux, grève, rappel de départ).
public struct ServerAlert: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var title: String
    public var body: String
    public var createdAt: Date
    public var delivered: Bool

    public init(id: String, kind: String, title: String, body: String, createdAt: Date, delivered: Bool) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.delivered = delivered
    }

    public var symbol: String {
        switch kind {
        case "report": return "person.3.fill"
        case "works": return "hammer.fill"
        case "strike": return "exclamationmark.bubble.fill"
        case "departure": return "figure.walk.departure"
        default: return "exclamationmark.triangle.fill"
        }
    }
}

/// Où monter dans la rame, d'après les voyageurs.
public enum BoardingPosition: String, Codable, Sendable, CaseIterable, Identifiable {
    case tete, milieu, queue, partout

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tete: return tr("En tête")
        case .milieu: return tr("Au milieu")
        case .queue: return tr("En queue")
        case .partout: return tr("Peu importe")
        }
    }

    public var advice: String {
        switch self {
        case .tete: return tr("Montez plutôt en tête de rame")
        case .milieu: return tr("Montez plutôt au milieu de la rame")
        case .queue: return tr("Montez plutôt en queue de rame")
        case .partout: return tr("N'importe quelle voiture convient")
        }
    }

    public var symbol: String {
        switch self {
        case .tete: return "arrow.right.to.line"
        case .milieu: return "arrow.left.and.right"
        case .queue: return "arrow.left.to.line"
        case .partout: return "checkmark"
        }
    }
}

public struct BoardingTip: Codable, Equatable, Sendable {
    /// « sortie » ou « correspondance <ligne> ».
    public var purpose: String
    public var position: BoardingPosition
    public var count: Int
    public var total: Int

    public init(purpose: String, position: BoardingPosition, count: Int, total: Int) {
        self.purpose = purpose
        self.position = position
        self.count = count
        self.total = total
    }

    /// Le but d'un conseil : la sortie à l'arrivée, ou la correspondance avec la ligne suivante.
    public static func purpose(next line: LineInfo?) -> String {
        guard let line else { return "sortie" }
        return tr("correspondance %@", CommunityReport.simplified(line.code))
    }
}

// MARK: Vélib'

/// Les stations Vélib' Métropole (données ouvertes GBFS) : vélos et places libres près d'un lieu.
public enum Velib {
    public struct Station: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var coordinate: Coordinate
        public var bikes: Int
        public var ebikes: Int
        public var docks: Int
        public var isRenting: Bool
    }

    struct InformationFeed: Decodable {
        struct Data: Decodable { let stations: [Info] }
        struct Info: Decodable {
            let stationId: Int64
            let name: String
            let lat: Double
            let lon: Double
        }
        let data: Data
    }

    struct StatusFeed: Decodable {
        struct Data: Decodable { let stations: [Status] }
        struct Status: Decodable {
            let stationId: Int64
            let numBikesAvailable: Int?
            let numBikesAvailableTypes: [[String: Int]]?
            let numDocksAvailable: Int?
            let isRenting: Int?
        }
        let data: Data
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// Réunit la liste des stations et leur état en temps réel.
    public static func stations(information: Data, status: Data) throws -> [Station] {
        let info = try decoder().decode(InformationFeed.self, from: information)
        let states = try decoder().decode(StatusFeed.self, from: status)
        let byID = Dictionary(states.data.stations.map { ($0.stationId, $0) }, uniquingKeysWith: { a, _ in a })
        return info.data.stations.compactMap { station in
            guard let state = byID[station.stationId] else { return nil }
            let types = state.numBikesAvailableTypes ?? []
            let ebikes = types.compactMap { $0["ebike"] }.reduce(0, +)
            return Station(
                id: String(station.stationId), name: station.name,
                coordinate: Coordinate(latitude: station.lat, longitude: station.lon),
                bikes: state.numBikesAvailable ?? 0, ebikes: ebikes, docks: state.numDocksAvailable ?? 0,
                isRenting: (state.isRenting ?? 1) == 1
            )
        }
    }

    /// Les stations ouvertes, avec des vélos, à moins de `radius` mètres, les plus proches d'abord.
    public static func nearby(_ stations: [Station], to point: Coordinate, radius: Double = 400, limit: Int = 2) -> [(station: Station, distance: Double)] {
        stations
            .filter { $0.isRenting && $0.bikes > 0 }
            .map { ($0, $0.coordinate.distance(to: point)) }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map { (station: $0.0, distance: $0.1) }
    }
}

// MARK: Dernier train

public enum LastDeparture {
    /// Parmi des itinéraires demandés « arrivée au plus tard » tard dans la nuit, le dernier départ encore possible.
    public static func latest(_ journeys: [Journey], after now: Date) -> Journey? {
        journeys.filter { $0.departure >= now }.max { $0.departure < $1.departure }
    }

    /// La date à demander : 3 h du matin la nuit suivante (heure de Paris).
    public static func nightLimit(after now: Date, calendar: Calendar = Expenses.calendar) -> Date {
        let start = calendar.startOfDay(for: now)
        let base = calendar.component(.hour, from: now) < 3 ? start : (calendar.date(byAdding: .day, value: 1, to: start) ?? now)
        return calendar.date(byAdding: .hour, value: 3, to: base) ?? now
    }
}
