import Foundation

// Trajets et dépenses : l'historique des trajets (guidés par Ligne, ou validations du passe Navigo
// transmises par l'automatisation Raccourcis) et ce qu'ils coûtent selon le titre de transport.

/// Titre de transport de l'utilisateur.
public enum TransportPass: String, Codable, CaseIterable, Identifiable, Sendable {
    case navigoMonth, navigoYear, navigoWeek, libertePlus, tickets

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .navigoMonth: return "Navigo Mois"
        case .navigoYear: return "Navigo Annuel"
        case .navigoWeek: return "Navigo Semaine"
        case .libertePlus: return "Navigo Liberté+"
        case .tickets: return "Tickets à l'unité"
        }
    }

    /// Forfait : prix fixe, trajets illimités. Sinon, on paie chaque trajet.
    public var isFlatRate: Bool { self == .navigoMonth || self == .navigoYear || self == .navigoWeek }
}

/// Tarifs Île-de-France Mobilités au 1er janvier 2026 (guide tarifaire IDFM), toutes zones.
/// Tarif réduit : moitié prix.
public enum Fares2026 {
    public static let navigoMonth = 90.80
    public static let navigoWeek = 32.40
    public static let navigoYear = 998.80
    /// Plafond quotidien de Liberté+ : une fois ce montant atteint dans la journée, la suite est offerte.
    public static let navigoDay = 12.30
    /// Ticket Métro-Train-RER et ticket Bus-Tram, à l'unité.
    public static let ticketRail = 2.55
    public static let ticketBus = 2.05
    /// Navigo Liberté+, par trajet.
    public static let liberteRail = 2.04
    public static let liberteBus = 1.64
    /// Trajet vers ou depuis Orly ou Roissy-Charles-de-Gaulle (ticket ou Liberté+), hors plafond.
    public static let airport = 14.0
}

/// Ce qu'un trajet emprunte, pour le tarif : métro-train-RER, bus-tram, aéroport.
public struct FareKind: Equatable, Sendable {
    public var rail: Bool
    public var bus: Bool
    public var airport: Bool

    public init(rail: Bool, bus: Bool, airport: Bool) {
        self.rail = rail
        self.bus = bus
        self.airport = airport
    }

    public init(lines: [LineInfo], places: [String]) {
        rail = lines.contains { [.metro, .rer, .train, .cable, .other].contains($0.mode) }
        bus = lines.contains { $0.mode == .bus || $0.mode == .tram }
        let airportWords = ["aéroport", "aeroport", "orly", "charles de gaulle", "charles-de-gaulle", "roissy"]
        airport = rail && places.contains { place in
            let folded = place.lowercased()
            return airportWords.contains { folded.contains($0) }
        }
    }
}

/// Un trajet fait : guidé par Ligne, ou déduit d'une validation du passe Navigo.
public struct TripRecord: Codable, Hashable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case guidance, navigo }

    public var id: String
    public var start: Date
    public var end: Date
    public var origin: String
    public var destination: String
    public var lines: [LineInfo]
    public var source: Source
    /// Validation sans trajet guidé : en bus ou tram plutôt qu'en métro (d'après le lieu ou le commerçant).
    public var isBusOnly: Bool

    public init(id: String, start: Date, end: Date, origin: String, destination: String, lines: [LineInfo], source: Source, isBusOnly: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.origin = origin
        self.destination = destination
        self.lines = lines
        self.source = source
        self.isBusOnly = isBusOnly
    }

    /// Le trajet guidé, tel qu'il s'est passé (horaires recalés en route) jusqu'à `end`.
    /// `nil` si aucune ligne n'a été prise.
    public static func make(from journey: Journey, endedAt end: Date) -> TripRecord? {
        let ridden = journey.legs.filter { $0.kind == .transit && $0.departure <= end }
        guard let first = ridden.first, let last = ridden.last else { return nil }
        let finished = last.arrival <= end
        return TripRecord(
            id: "\(journey.id)-\(Int(first.departure.timeIntervalSince1970))",
            start: first.departure,
            end: min(end, journey.arrival),
            origin: first.boardingStop?.name ?? journey.origin?.name ?? "Départ",
            destination: finished ? (journey.destination?.name ?? last.alightingStop?.name ?? "Arrivée")
                                  : (last.alightingStop?.name ?? journey.destination?.name ?? "Arrivée"),
            lines: ridden.compactMap(\.line),
            source: .guidance
        )
    }

    public var fareKind: FareKind {
        if source == .navigo && lines.isEmpty {
            return FareKind(rail: !isBusOnly, bus: isBusOnly, airport: FareKind(lines: [], places: [origin, destination]).airport)
        }
        return FareKind(lines: lines, places: [origin, destination] + lines.map(\.direction))
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Une validation du passe Navigo, transmise par l'automatisation Raccourcis « Transaction ».
public struct NavigoValidation: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(date.timeIntervalSince1970)" }
    public var date: Date
    /// Dernière position connue au moment de la validation (souvent l'entrée de la station).
    public var coordinate: Coordinate?
    public var accuracy: Double?
    /// Station retrouvée (guidage en cours, ou position).
    public var station: String?
    /// Ce que transmet le Wallet, s'il le transmet (commerçant, montant).
    public var merchant: String?
    public var amount: Double?

    public init(date: Date, coordinate: Coordinate? = nil, accuracy: Double? = nil, station: String? = nil, merchant: String? = nil, amount: Double? = nil) {
        self.date = date
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.station = station
        self.merchant = merchant
        self.amount = amount
    }

    /// Un valideur de bus ou de tram plutôt qu'un portique (d'après ce que transmet le Wallet).
    public var looksLikeBus: Bool {
        guard let merchant = merchant?.lowercased() else { return false }
        return merchant.contains("bus") || merchant.contains("tram")
    }
}

/// Le bilan d'un mois : nombre de trajets, dépense avec son titre, et ce qu'elle aurait été avec les autres.
public struct MonthlyExpenses: Equatable, Sendable {
    public var trips: Int
    public var railTrips: Int
    public var busTrips: Int
    /// Ce que coûte le mois avec le titre choisi.
    public var spent: Double
    /// Avec chaque titre (pour comparer).
    public var byPass: [TransportPass: Double]

    /// Forfait : ce que revient chaque trajet.
    public var costPerTrip: Double? { trips > 0 ? spent / Double(trips) : nil }

    /// Le titre le moins cher pour ces trajets.
    public var cheapest: TransportPass? { byPass.min { $0.value < $1.value }?.key }
}

public enum Expenses {
    /// Ce que coûte un trajet payé à l'usage (tickets ou Liberté+). `nil` pour un forfait.
    public static func price(of kind: FareKind, pass: TransportPass, reduced: Bool) -> Double? {
        let factor = reduced ? 0.5 : 1
        switch pass {
        case .tickets:
            if kind.airport { return Fares2026.airport * factor + (kind.bus ? Fares2026.ticketBus * factor : 0) }
            return ((kind.rail ? Fares2026.ticketRail : 0) + (kind.bus ? Fares2026.ticketBus : 0)) * factor
        case .libertePlus:
            if kind.airport { return Fares2026.airport * factor + (kind.bus ? Fares2026.liberteBus * factor : 0) }
            return ((kind.rail ? Fares2026.liberteRail : 0) + (kind.bus ? Fares2026.liberteBus : 0)) * factor
        case .navigoMonth, .navigoYear, .navigoWeek:
            return nil
        }
    }

    /// Le mois de `month` (n'importe quel jour du mois) : trajets, dépense, comparaison des titres.
    public static func month(_ month: Date, trips: [TripRecord], pass: TransportPass, reduced: Bool,
                             calendar: Calendar = Expenses.calendar) -> MonthlyExpenses {
        let inMonth = trips.filter { calendar.isDate($0.start, equalTo: month, toGranularity: .month) }
        var byPass: [TransportPass: Double] = [:]
        for candidate in TransportPass.allCases {
            byPass[candidate] = cost(of: inMonth, pass: candidate, reduced: reduced, calendar: calendar)
        }
        let kinds = inMonth.map(\.fareKind)
        return MonthlyExpenses(
            trips: inMonth.count,
            railTrips: kinds.filter(\.rail).count,
            busTrips: kinds.filter { $0.bus && !$0.rail }.count,
            spent: byPass[pass] ?? 0,
            byPass: byPass
        )
    }

    /// Ce que coûtent ces trajets (d'un même mois) avec un titre donné.
    static func cost(of trips: [TripRecord], pass: TransportPass, reduced: Bool, calendar: Calendar) -> Double {
        let factor = reduced ? 0.5 : 1
        switch pass {
        case .navigoMonth:
            return trips.isEmpty ? 0 : Fares2026.navigoMonth * factor
        case .navigoYear:
            return trips.isEmpty ? 0 : Fares2026.navigoYear / 12 * factor
        case .navigoWeek:
            // Une semaine de Navigo par semaine où l'on a voyagé.
            let weeks = Set(trips.map { calendar.dateInterval(of: .weekOfYear, for: $0.start)?.start ?? $0.start })
            return Double(weeks.count) * Fares2026.navigoWeek * factor
        case .tickets:
            return trips.reduce(0) { $0 + (price(of: $1.fareKind, pass: .tickets, reduced: reduced) ?? 0) }
        case .libertePlus:
            // Plafond du Navigo Jour par journée, hors aéroports.
            var total = 0.0
            let days = Dictionary(grouping: trips) { calendar.startOfDay(for: $0.start) }
            for (_, dayTrips) in days {
                var capped = 0.0, airports = 0.0
                for trip in dayTrips {
                    let kind = trip.fareKind
                    if kind.airport {
                        airports += Fares2026.airport * factor
                        if kind.bus { capped += Fares2026.liberteBus * factor }
                    } else {
                        capped += price(of: kind, pass: .libertePlus, reduced: reduced) ?? 0
                    }
                }
                total += min(capped, Fares2026.navigoDay * factor) + airports
            }
            return total
        }
    }

    /// Des validations Navigo qu'aucun trajet guidé ne couvre deviennent des trajets (une validation à l'entrée
    /// d'une station = un trajet en métro-train-RER ; à un valideur de bus = un trajet en bus-tram).
    public static func trips(from validations: [NavigoValidation], besides guided: [TripRecord]) -> [TripRecord] {
        validations.compactMap { validation in
            let covered = guided.contains {
                validation.date >= $0.start.addingTimeInterval(-900) && validation.date <= $0.end.addingTimeInterval(120)
            }
            guard !covered else { return nil }
            return TripRecord(id: "navigo-\(Int(validation.date.timeIntervalSince1970))", start: validation.date, end: validation.date,
                              origin: validation.station ?? "Validation Navigo", destination: "", lines: [], source: .navigo,
                              isBusOnly: validation.looksLikeBus)
        }
    }

    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NavitiaDate.timeZone
        calendar.locale = Locale(identifier: "fr_FR")
        calendar.firstWeekday = 2
        return calendar
    }
}
