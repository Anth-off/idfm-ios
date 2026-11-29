import Foundation

/// Ce que l'app synchronise avec le serveur des comptes.
public enum SyncKind: String, Codable, Sendable, CaseIterable {
    /// Maison (`home`) et travail (`work`).
    case place
    case favorite
    case trip
    case validation
    case setting
}

/// Un élément échangé avec le serveur. Pour chaque élément, la modification la plus récente gagne ;
/// une suppression est un élément `deleted` sans contenu.
public struct SyncItem: Codable, Equatable, Sendable {
    public var kind: SyncKind
    public var id: String
    /// Dernière modification, en millisecondes depuis 1970 (horloge de l'appareil qui l'a faite).
    public var updatedAt: Int64
    public var deleted: Bool
    /// Le contenu, en JSON (texte).
    public var data: String?

    public init(kind: SyncKind, id: String, updatedAt: Int64, deleted: Bool = false, data: String? = nil) {
        self.kind = kind
        self.id = id
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.data = deleted ? nil : data
    }

    public var key: String { SyncLedger.key(kind, id) }
}

/// Le registre de synchronisation de l'appareil : la version de chaque élément connu, ceux modifiés ici
/// et pas encore envoyés, et la position dans l'historique du serveur.
public struct SyncLedger: Codable, Equatable, Sendable {
    public var versions: [String: Int64] = [:]
    public var pending: Set<String> = []
    /// Dernier numéro de version reçu du serveur.
    public var cursor: Int = 0
    /// Dernier contenu connu des éléments sans notification de changement (réglages).
    public var snapshots: [String: String] = [:]

    public init() {}

    public static func key(_ kind: SyncKind, _ id: String) -> String { "\(kind.rawValue)/\(id)" }

    public static func split(_ key: String) -> (kind: SyncKind, id: String)? {
        guard let slash = key.firstIndex(of: "/"), let kind = SyncKind(rawValue: String(key[..<slash])) else { return nil }
        return (kind, String(key[key.index(after: slash)...]))
    }

    /// Une modification faite sur l'appareil (toujours plus récente que la version connue).
    public mutating func touch(_ kind: SyncKind, _ id: String, at time: Int64) {
        let key = Self.key(kind, id)
        versions[key] = max(time, (versions[key] ?? 0) + 1)
        pending.insert(key)
    }

    /// Un réglage lu sur l'appareil : s'il a changé depuis la dernière fois, c'est une modification.
    public mutating func observe(_ kind: SyncKind, _ id: String, json: String?, at time: Int64) {
        let key = Self.key(kind, id)
        guard snapshots[key] != json else { return }
        if let json { snapshots[key] = json } else { snapshots[key] = nil }
        touch(kind, id, at: time)
    }

    /// Faut-il appliquer cet élément venu du serveur ? Oui s'il est plus récent que ce que l'appareil connaît.
    public func accepts(_ item: SyncItem) -> Bool {
        item.updatedAt > (versions[item.key] ?? Int64.min)
    }

    /// L'élément du serveur est appliqué sur l'appareil : sa version devient la nôtre.
    public mutating func applied(_ item: SyncItem) {
        versions[item.key] = item.updatedAt
        pending.remove(item.key)
        if item.kind == .setting { snapshots[item.key] = item.deleted ? nil : item.data }
    }

    /// Envoyés au serveur : plus en attente, sauf ceux modifiés à nouveau entre-temps.
    public mutating func sent(_ items: [SyncItem]) {
        for item in items where versions[item.key] == item.updatedAt {
            pending.remove(item.key)
        }
    }

    /// L'élément à envoyer pour une clé en attente, d'après son contenu actuel (nil : supprimé).
    public func outgoing(_ key: String, data: String?, now: Int64) -> SyncItem? {
        guard let (kind, id) = Self.split(key) else { return nil }
        return SyncItem(kind: kind, id: id, updatedAt: versions[key] ?? now, deleted: data == nil, data: data)
    }
}

/// Encodage des contenus synchronisés : dates ISO 8601 à la milliseconde (lisibles par le serveur).
public enum SyncCoding {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func json<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self),
               let date = formatter.date(from: text) ?? plain.date(from: text) {
                return date
            }
            // Ancien format (secondes depuis 2001), au cas où.
            return Date(timeIntervalSinceReferenceDate: try container.decode(Double.self))
        }
        return try? decoder.decode(type, from: data)
    }

    /// Identifiant d'une validation Navigo : sa date, à la milliseconde.
    public static func validationID(_ validation: NavigoValidation) -> String {
        String(Int64((validation.date.timeIntervalSince1970 * 1000).rounded()))
    }

    /// Maintenant, en millisecondes depuis 1970.
    public static func milliseconds(_ date: Date = Date()) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// Un lieu favori : un nom choisi (« Salle de sport », « Chez Maman ») et le lieu.
public struct FavoritePlace: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var place: Place

    public init(id: String = UUID().uuidString, name: String, place: Place) {
        self.id = id
        self.name = name
        self.place = place
    }
}

/// Les habitudes calculées par le serveur à partir des trajets.
public struct Habits: Codable, Equatable, Sendable {
    public struct Route: Codable, Equatable, Sendable, Identifiable {
        public var origin: String
        public var destination: String
        public var count: Int
        public var lastAt: String?
        /// « 08:10 » : l'heure habituelle de départ.
        public var usualDeparture: String?
        public var onWeekdays: Bool
        public var averageMinutes: Int?
        public var id: String { "\(origin)→\(destination)" }
    }

    public struct LineCount: Codable, Equatable, Sendable {
        public var line: LineInfo?
        public var count: Int

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Une ligne mal formée n'empêche pas de lire le reste.
            line = try? container.decode(LineInfo.self, forKey: .line)
            count = try container.decode(Int.self, forKey: .count)
        }

        public init(line: LineInfo?, count: Int) {
            self.line = line
            self.count = count
        }
    }

    public struct Station: Codable, Equatable, Sendable {
        public var name: String
        public var count: Int
    }

    public struct Month: Codable, Equatable, Sendable, Identifiable {
        /// « 2026-11 »
        public var month: String
        public var trips: Int
        public var minutes: Int
        public var id: String { month }
    }

    public var tripCount: Int
    public var validationCount: Int
    public var routes: [Route]
    public var lines: [LineCount]
    public var stations: [Station]
    public var months: [Month]
}
