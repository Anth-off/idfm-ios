import Foundation

/// Point géographique, indépendant de CoreLocation pour rester testable partout.
public struct Coordinate: Hashable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Format attendu par Navitia : "lon;lat".
    public var navitiaValue: String {
        String(format: "%.6f;%.6f", locale: Locale(identifier: "en_US_POSIX"), longitude, latitude)
    }

    /// Cap en degrés (0 = nord, 90 = est) pour aller vers `other`.
    public func bearing(to other: Coordinate) -> Double {
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Distance en mètres (formule de haversine).
    public func distance(to other: Coordinate) -> Double {
        let r = 6_371_000.0
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

public struct Place: Hashable, Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case stopArea, stopPoint, address, poi, city, currentLocation, other
    }

    public var id: String
    public var name: String
    public var label: String
    public var kind: Kind
    public var coordinate: Coordinate?
    /// Catégorie d'un lieu d'Apple Plans (« MKPOICategoryStore »…), pour son icône.
    public var category: String?

    public init(id: String, name: String, label: String? = nil, kind: Kind, coordinate: Coordinate?, category: String? = nil) {
        self.id = id
        self.name = name
        self.label = label ?? name
        self.kind = kind
        self.coordinate = coordinate
        self.category = category
    }

    /// Préfixe des lieux trouvés dans Plans d'Apple (commerces, restaurants…), envoyés à PRIM par leurs coordonnées.
    public static let mapsPrefix = "apple:"
    public var isFromMaps: Bool { id.hasPrefix(Self.mapsPrefix) }

    /// Valeur à envoyer dans `from` / `to` d'une recherche d'itinéraire.
    public var navitiaValue: String {
        let isNavitiaID = id.hasPrefix("stop_area:") || id.hasPrefix("stop_point:") || id.hasPrefix("poi:")
        if isNavitiaID { return id }
        return coordinate?.navitiaValue ?? id
    }

    public static func currentLocation(_ coordinate: Coordinate) -> Place {
        Place(id: coordinate.navitiaValue, name: tr("Ma position"), kind: .currentLocation, coordinate: coordinate)
    }
}

public enum TransitMode: String, Codable, Sendable {
    case metro, rer, train, tram, bus, cable, other

    public init(commercialMode: String?, physicalMode: String? = nil) {
        let value = (commercialMode ?? physicalMode ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "fr_FR"))
        if value.contains("metro") { self = .metro }
        else if value.contains("rer") { self = .rer }
        else if value.contains("tram") { self = .tram }
        else if value.contains("bus") || value.contains("noctilien") || value.contains("navette") { self = .bus }
        else if value.contains("train") || value.contains("transilien") || value == "ter" { self = .train }
        else if value.contains("cable") || value.contains("funiculaire") { self = .cable }
        else { self = .other }
    }

    /// Le métro s'affiche dans un rond, le RER et le train dans un carré arrondi.
    public var isUnderground: Bool { self == .metro || self == .rer }

    /// Métro, tram, navettes (CDGVAL, Orlyval), téléphérique : une rame toutes les quelques minutes.
    /// On monte dans celle qui vient, pas forcément celle de l'itinéraire ; RER, train et bus, eux,
    /// se prennent à l'heure dite.
    public var isFrequent: Bool {
        switch self {
        case .metro, .tram, .cable, .other: return true
        case .rer, .train, .bus: return false
        }
    }

    /// Longueur typique d'un quai (en mètres) : PRIM ne donne qu'un point par quai,
    /// souvent au milieu, alors qu'un RER de 225 m s'étend bien au-delà.
    public var platformLength: Double {
        switch self {
        case .rer, .train: return 225
        case .metro: return 90
        case .tram: return 45
        case .cable: return 20
        case .bus, .other: return 12
        }
    }

    /// Distance au point du quai en deçà de laquelle on est « sur le quai » (moitié du quai + marge GPS).
    public var atStopTolerance: Double { platformLength / 2 + 25 }

    /// Bus et tram roulent dans la rue : feux, bouchons, gare routière au pas. Arrêtés ou lents près de l'arrêt,
    /// ils n'y sont pas forcément ; et PRIM place parfois l'arrêt plusieurs dizaines de mètres plus loin.
    public var sharesTheRoad: Bool { self == .bus || self == .tram }

    /// Distance à l'arrêt suivant où l'on dit « arrive à », au pas ou à l'arrêt (plus loin à grande vitesse).
    public var approachRadius: Double { sharesTheRoad ? 120 : 300 }

    /// À côté du point de la gare, le GPS ne sait pas à quel étage on est (hall, couloir, quai) :
    /// on dit « à la gare » ou « à la station », pas « sur le quai ».
    public var arrivedLabel: String {
        switch self {
        case .bus, .tram: return tr("Vous êtes à l'arrêt")
        case .rer, .train: return tr("Vous êtes à la gare")
        default: return tr("Vous êtes à la station")
        }
    }

    /// Un bus s'attend à un « arrêt », le reste sur un « quai ».
    public var stopNoun: String { self == .bus ? tr("Arrêt") : tr("Quai") }

    /// « Arrêt C4 » avec le repère de l'arrêt dans une gare routière, sinon « Arrêt » ou « Quai ».
    public func stopLabel(code: String?) -> String {
        guard let code, !code.isEmpty else { return stopNoun }
        return "\(stopNoun) \(code)"
    }

    /// « À quai », « À l'arrêt », « En station ».
    public var dockedLabel: String {
        switch self {
        case .bus: return tr("À l'arrêt")
        case .cable: return tr("En station")
        default: return tr("À quai")
        }
    }

    /// Le même en milieu de phrase (« à quai à Châtelet ») : seule l'initiale passe en minuscule, pour garder la
    /// majuscule des noms allemands (« am Bahnsteig »).
    public var dockedLabelInSentence: String {
        let label = dockedLabel
        return label.prefix(1).lowercased() + label.dropFirst()
    }

    /// Symbole SF du véhicule.
    public var symbolName: String {
        switch self {
        case .metro: return "tram"
        case .rer, .train: return "train.side.front.car"
        case .tram: return "lightrail"
        case .bus: return "bus"
        case .cable: return "cablecar"
        case .other: return "tram"
        }
    }
}

public struct LineInfo: Hashable, Codable, Sendable {
    public var id: String?
    public var code: String
    public var mode: TransitMode
    public var modeName: String
    public var colorHex: String
    public var textColorHex: String
    public var direction: String
    public var headsign: String?
    public var network: String?

    public init(id: String?, code: String, mode: TransitMode, modeName: String, colorHex: String, textColorHex: String, direction: String, headsign: String? = nil, network: String? = nil) {
        self.id = id
        self.code = code
        self.mode = mode
        self.modeName = modeName
        self.colorHex = colorHex
        self.textColorHex = textColorHex
        self.direction = direction
        self.headsign = headsign
        self.network = network
    }

    /// "Métro 9", "RER A", "Bus 20".
    public var displayName: String {
        switch mode {
        case .metro: return tr("Métro %@", code)
        case .rer: return tr("RER %@", code)
        case .tram: return code.uppercased().hasPrefix("T") ? tr("Tram %@", code) : tr("Tram T%@", code)
        case .bus:
            if modeName.localizedCaseInsensitiveContains("noctilien") { return tr("Noctilien %@", code) }
            return tr("Bus %@", code)
        default:
            // Navettes (CDGVAL, Orlyval…) : le code se suffit, le nom du mode le répète souvent.
            func words(_ text: String) -> Set<String> {
                Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
            }
            let codeWords = words(code)
            if !codeWords.isEmpty, codeWords.isSubset(of: words(modeName)) { return code }
            return "\(modeName) \(code)".trimmingCharacters(in: .whitespaces)
        }
    }

    /// Direction sans la commune entre parenthèses : "Pont de Sèvres".
    public var shortDirection: String {
        guard let range = direction.range(of: " (") else { return direction }
        return String(direction[..<range.lowerBound])
    }
}

/// Une entrée ou une sortie de gare : « Grande Arche », sortie 1, à 69 m du quai.
public struct StationAccess: Hashable, Codable, Sendable {
    public var name: String
    /// Le numéro affiché dans la gare (« 1 »), s'il existe.
    public var code: String?
    public var coordinate: Coordinate?
    /// Longueur du cheminement entre le quai et cet accès (m).
    public var length: Double?

    public init(name: String, code: String?, coordinate: Coordinate?, length: Double?) {
        self.name = name
        self.code = code
        self.coordinate = coordinate
        self.length = length
    }

    /// « sortie 1 « Grande Arche » », « sortie « Grande Arche » ».
    public func label(_ noun: String) -> String {
        let number = code.flatMap { $0.isEmpty ? nil : " \($0)" } ?? ""
        return "\(noun)\(number) « \(name) »"
    }
}

public struct StopTime: Hashable, Codable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var coordinate: Coordinate?
    public var arrival: Date
    public var departure: Date
    public var baseDeparture: Date?
    public var baseArrival: Date?

    public init(id: String, name: String, coordinate: Coordinate?, arrival: Date, departure: Date, baseDeparture: Date? = nil, baseArrival: Date? = nil) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.arrival = arrival
        self.departure = departure
        self.baseDeparture = baseDeparture
        self.baseArrival = baseArrival
    }

    /// Décale les heures prévues sans toucher aux horaires théoriques (retard en temps réel).
    public func retimed(by interval: TimeInterval) -> StopTime {
        var copy = self
        copy.arrival += interval
        copy.departure += interval
        return copy
    }

    /// Retard en secondes par rapport à l'horaire prévu.
    public var delay: TimeInterval {
        guard let baseDeparture else { return 0 }
        return departure.timeIntervalSince(baseDeparture)
    }
}

public struct Leg: Hashable, Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case walk, transit, transfer, wait
    }

    public var id: String
    public var kind: Kind
    public var departure: Date
    public var arrival: Date
    public var from: Place?
    public var to: Place?
    public var line: LineInfo?
    public var stops: [StopTime]
    public var path: [Coordinate]
    public var instructions: [String]
    public var isRealtime: Bool
    /// Identifiant Navitia de la rame (« vehicle_journey:… ») : sert à la retrouver sans erreur
    /// parmi les prochains passages, au lieu de la confondre avec la suivante ou celle d'en face.
    public var vehicleJourneyID: String?
    /// Numéro du train (RER, Transilien), quand Navitia le donne.
    public var tripName: String?
    /// Heures corrigées d'après le GPS d'un voyageur à bord de ce véhicule (heure de sa position), sinon nil.
    public var observedAt: Date?
    /// Affluence à bord signalée par un voyageur (moins d'un quart d'heure), sinon nil.
    public var crowding: CrowdLevel?
    /// Marche : l'entrée (avant une ligne) ou la sortie (après) de gare par où passe l'itinéraire.
    public var access: StationAccess?
    /// Ponctualité habituelle de cette ligne à l'arrêt de montée, à cette heure (mesurée par le serveur), sinon nil.
    public var reliability: Reliability?

    public init(id: String, kind: Kind, departure: Date, arrival: Date, from: Place?, to: Place?, line: LineInfo? = nil, stops: [StopTime] = [], path: [Coordinate] = [], instructions: [String] = [], isRealtime: Bool = false, vehicleJourneyID: String? = nil, tripName: String? = nil) {
        self.id = id
        self.kind = kind
        self.departure = departure
        self.arrival = arrival
        self.from = from
        self.to = to
        self.line = line
        self.stops = stops
        self.path = path
        self.instructions = instructions
        self.isRealtime = isRealtime
        self.vehicleJourneyID = vehicleJourneyID
        self.tripName = tripName
    }

    public var duration: TimeInterval { arrival.timeIntervalSince(departure) }

    /// Point de montée : le premier arrêt de la section en transport.
    public var boardingStop: StopTime? { stops.first }
    public var alightingStop: StopTime? { stops.last }

    public func shifted(by interval: TimeInterval) -> Leg {
        var copy = self
        copy.departure += interval
        copy.arrival += interval
        copy.stops = stops.map { stop in
            var s = stop
            s.arrival += interval
            s.departure += interval
            s.baseDeparture = stop.baseDeparture.map { $0 + interval }
            s.baseArrival = stop.baseArrival.map { $0 + interval }
            return s
        }
        return copy
    }

    /// Retard en temps réel : décale la section à partir de l'arrêt `fromStop`, horaires théoriques inchangés.
    public func retimed(by interval: TimeInterval, fromStop: Int = 0) -> Leg {
        var copy = self
        if fromStop == 0 { copy.departure += interval }
        copy.arrival += interval
        copy.stops = stops.enumerated().map { index, stop in index >= fromStop ? stop.retimed(by: interval) : stop }
        return copy
    }
}

public struct Journey: Hashable, Codable, Identifiable, Sendable {
    public var id: String
    public var departure: Date
    public var arrival: Date
    public var transfers: Int
    public var walkingDuration: TimeInterval
    public var fareCents: Int?
    public var status: String?
    public var legs: [Leg]

    public init(id: String, departure: Date, arrival: Date, transfers: Int, walkingDuration: TimeInterval, fareCents: Int?, status: String?, legs: [Leg]) {
        self.id = id
        self.departure = departure
        self.arrival = arrival
        self.transfers = transfers
        self.walkingDuration = walkingDuration
        self.fareCents = fareCents
        self.status = status
        self.legs = legs
    }

    public var duration: TimeInterval { arrival.timeIntervalSince(departure) }
    public var transitLegs: [Leg] { legs.filter { $0.kind == .transit } }
    public var lines: [LineInfo] { transitLegs.compactMap(\.line) }

    /// Sections visibles : on retire les marches de zéro seconde.
    public var meaningfulLegs: [Leg] {
        legs.filter { $0.kind == .transit || $0.duration >= 30 }
    }

    /// Un trajet entièrement à pied n'est proposé que s'il reste raisonnable (40 min max).
    public var isWorthShowing: Bool {
        if !transitLegs.isEmpty { return true }
        return duration > 0 && duration <= 40 * 60
    }

    public var origin: Place? { legs.first?.from }
    public var destination: Place? { legs.last?.to }

    /// Décale tout le trajet (utilisé par le mode démo).
    public func shifted(by interval: TimeInterval) -> Journey {
        var copy = self
        copy.departure += interval
        copy.arrival += interval
        copy.legs = legs.map { $0.shifted(by: interval) }
        return copy
    }
}

public enum TrafficLevel: Int, Codable, Comparable, Sendable {
    case normal = 0, disrupted = 1, blocked = 2

    public static func < (lhs: TrafficLevel, rhs: TrafficLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LineStatus: Hashable, Codable, Identifiable, Sendable {
    public var id: String { line.id ?? "\(line.mode.rawValue)-\(line.code)" }
    public var line: LineInfo
    public var level: TrafficLevel
    public var messages: [String]

    public init(line: LineInfo, level: TrafficLevel, messages: [String]) {
        self.line = line
        self.level = level
        self.messages = messages
    }
}

public struct Departure: Hashable, Codable, Identifiable, Sendable {
    public var id: String { "\(stopPointID ?? "")-\(direction)-\(time.timeIntervalSince1970)" }
    public var time: Date
    public var baseTime: Date?
    public var direction: String
    public var line: LineInfo
    public var stopPointID: String?
    public var isRealtime: Bool
    /// Voie ou quai annoncé en temps réel (surtout pour les trains SNCF et RER).
    public var platform: String?
    /// Code de mission du RER ou du train (ex. « ZEMA »).
    public var mission: String?
    /// La rame (identifiant Navitia), pour la reconnaître à coup sûr.
    public var vehicleJourneyID: String?
    /// Numéro du train, quand il est connu.
    public var tripName: String?
    /// Heure corrigée d'après le GPS d'un voyageur à bord de ce véhicule (heure de sa position), sinon nil.
    public var observedAt: Date?
    /// Affluence à bord signalée par un voyageur (moins d'un quart d'heure), sinon nil.
    public var crowding: CrowdLevel?

    public init(time: Date, baseTime: Date?, direction: String, line: LineInfo, stopPointID: String?, isRealtime: Bool, platform: String? = nil, mission: String? = nil, vehicleJourneyID: String? = nil, tripName: String? = nil) {
        self.time = time
        self.baseTime = baseTime
        self.direction = direction
        self.line = line
        self.stopPointID = stopPointID
        self.isRealtime = isRealtime
        self.platform = platform
        self.mission = mission
        self.vehicleJourneyID = vehicleJourneyID
        self.tripName = tripName
    }
}
