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
        case .tickets: return tr("Tickets à l'unité")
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
    /// Distance parcourue en transport, en mètres (trajets guidés), pour le bilan carbone.
    public var distance: Double?
    /// La part de cette distance par mode (métro, RER, bus…), en mètres.
    public var distanceByMode: [String: Double]?
    /// Arrivée prévue par l'horaire à la dernière descente (trajets guidés), pour le justificatif de retard.
    public var plannedArrival: Date?
    /// Retard à la dernière descente, en secondes (positif en retard).
    public var arrivalDelay: TimeInterval?
    /// Les arrêts de la dernière ligne prise, après la montée et jusqu'à la descente prévue (trajets guidés) : le
    /// voyageur peut dire lui-même où il est descendu.
    public var stops: [Stop]?
    /// L'arrêt de `stops` où le voyageur dit être descendu ; nil : la descente prévue (le dernier).
    public var alightedAt: Int?
    /// Les passages au portique (validations Navigo) sur lesquels repose ce trajet guidé : l'entrée, et la sortie au
    /// portique d'une gare de RER. Vide : aucun passage (automatisation Raccourcis pas installée) ; nil : trajet
    /// enregistré par une ancienne version.
    public var validations: [Date]?
    /// Le trajet guidé dont il fait partie : ses passages suivants sont des correspondances (payées une fois).
    public var journey: String?
    /// L'arrivée a été choisie par le voyageur (« Où êtes-vous descendu ? ») : le guidage ne la remplace plus.
    public var exitChosen: Bool?

    /// Un arrêt de la dernière ligne prise : son nom, l'heure de passage (recalée en route, et prévue), et la
    /// distance parcourue depuis la montée.
    public struct Stop: Codable, Hashable, Sendable {
        public var name: String
        public var arrival: Date?
        public var plannedArrival: Date?
        /// En mètres, depuis l'arrêt de montée.
        public var distance: Double

        public init(name: String, arrival: Date? = nil, plannedArrival: Date? = nil, distance: Double) {
            self.name = name
            self.arrival = arrival
            self.plannedArrival = plannedArrival
            self.distance = distance
        }
    }

    public init(id: String, start: Date, end: Date, origin: String, destination: String, lines: [LineInfo], source: Source,
                isBusOnly: Bool = false, distance: Double? = nil, distanceByMode: [String: Double]? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.origin = origin
        self.destination = destination
        self.lines = lines
        self.source = source
        self.isBusOnly = isBusOnly
        self.distance = distance
        self.distanceByMode = distanceByMode
    }

    /// Le trajet guidé, tel qu'il s'est passé (horaires recalés en route) jusqu'à `end`.
    /// `nil` si aucune ligne n'a été prise.
    public static func make(from journey: Journey, endedAt end: Date) -> TripRecord? {
        let ridden = journey.legs.filter { $0.kind == .transit && $0.departure <= end }
        guard let first = ridden.first, let last = ridden.last else { return nil }
        let finished = last.arrival <= end
        // Le trajet entier est fait (sa dernière ligne prise et finie) : sa destination. Sinon, l'arrêt où l'on descend
        // de la dernière ligne prise : guidage relancé en route après le bus 4451, enregistré « Rue de Châteaudun →
        // Montmartre » alors qu'il n'y va pas (07/12).
        let complete = finished && journey.legs.last(where: { $0.kind == .transit })?.id == last.id
        var byMode: [String: Double] = [:]
        for leg in ridden {
            byMode[(leg.line?.mode ?? .other).rawValue, default: 0] += leg.rideDistance
        }
        let total = byMode.values.reduce(0, +)
        // L'horaire prévu de la dernière descente, et le retard qu'on y a eu.
        let alighting = last.alightingStop
        let planned = alighting?.baseArrival ?? alighting?.baseDeparture
        var record = TripRecord(
            id: "\(journey.id)-\(Int(first.departure.timeIntervalSince1970))",
            start: first.departure,
            end: complete ? min(end, journey.arrival) : (finished ? min(end, last.arrival) : end),
            origin: first.boardingStop?.name ?? journey.origin?.name ?? tr("Départ"),
            destination: complete ? (journey.destination?.name ?? last.alightingStop?.name ?? tr("Arrivée"))
                                  : (last.alightingStop?.name ?? journey.destination?.name ?? tr("Arrivée")),
            lines: ridden.compactMap(\.line),
            source: .guidance,
            distance: total > 0 ? total : nil,
            distanceByMode: total > 0 ? byMode : nil
        )
        if finished, let planned, let actual = alighting?.arrival {
            record.plannedArrival = planned
            record.arrivalDelay = actual.timeIntervalSince(planned)
        }
        record.stops = stops(after: last)
        return record
    }

    /// Les arrêts d'une ligne après la montée, avec la distance parcourue jusqu'à chacun (d'arrêt en arrêt, ramenée
    /// à la distance de la section quand IDFM la donne).
    static func stops(after leg: Leg) -> [Stop]? {
        guard leg.stops.count >= 2 else { return nil }
        var cumulative: [Double] = [0]
        for k in 1..<leg.stops.count {
            let step = leg.stops[k - 1].coordinate.flatMap { a in leg.stops[k].coordinate.map { a.distance(to: $0) } } ?? 0
            cumulative.append(cumulative[k - 1] + step)
        }
        let total = cumulative[cumulative.count - 1]
        let ride = leg.rideDistance
        let scale = total > 0 && ride > 0 ? ride / total : 1
        return leg.stops.indices.dropFirst().map { k in
            Stop(name: leg.stops[k].name, arrival: leg.stops[k].arrival, plannedArrival: leg.stops[k].baseArrival,
                 distance: cumulative[k] * scale)
        }
    }

    /// L'arrêt où le voyageur dit être descendu, parmi `stops` : l'arrivée, l'heure, la distance et le bilan carbone
    /// suivent (un arrêt plus tôt retire le bout de ligne non parcouru, ou le rend).
    public func alighting(atStop index: Int) -> TripRecord {
        guard let stops, stops.indices.contains(index) else { return self }
        var copy = self
        let chosen = stops[index]
        let current = stops[alightedAt.flatMap { stops.indices.contains($0) ? $0 : nil } ?? stops.count - 1]
        let delta = chosen.distance - current.distance
        if let distance {
            copy.distance = max(0, distance + delta)
            if var byMode = distanceByMode {
                let mode = (lines.last?.mode ?? .other).rawValue
                byMode[mode] = max(0, (byMode[mode] ?? 0) + delta)
                copy.distanceByMode = byMode
            }
        }
        copy.destination = chosen.name
        copy.exitChosen = true
        copy.alightedAt = index == stops.count - 1 ? nil : index
        if let arrival = chosen.arrival, arrival > start { copy.end = arrival }
        copy.plannedArrival = chosen.plannedArrival
        copy.arrivalDelay = chosen.arrival.flatMap { arrival in chosen.plannedArrival.map { arrival.timeIntervalSince($0) } }
        return copy
    }

    /// Descendu ailleurs (gare ou arrêt écrit par le voyageur) : seulement le nom de l'arrivée.
    public func alighting(named name: String) -> TripRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        var copy = self
        copy.destination = trimmed
        copy.exitChosen = true
        return copy
    }

    /// Où l'on est sans doute descendu : là où commence, peu après, le trajet suivant (validation ou trajet guidé),
    /// s'il part d'ailleurs. Le 07/12 : bus 4451 fini à 14:34, validation à 14:51 à la Gare de Dourdan.
    public func likelyExit(among trips: [TripRecord], within window: TimeInterval = 2 * 3600) -> (name: String, at: Date)? {
        let next = trips
            .filter { $0.id != id && $0.start > start && $0.start >= end.addingTimeInterval(-60) && $0.start <= end.addingTimeInterval(window) }
            .min { $0.start < $1.start }
        guard let next, next.origin != "Validation Navigo" else { return nil }
        let name = next.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let same = { (other: String) in name.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        guard !name.isEmpty, !same(origin), !same(destination) else { return nil }
        return (name, next.start)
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
    /// Où le voyageur dit être descendu (une validation ne dit que l'entrée).
    public var exit: String?
    /// La ou les lignes prises depuis ce passage, d'après le guidage (trajets d'avant le découpage par passage).
    public var lines: [LineInfo]?
    /// Validation à la sortie d'une gare de RER : elle finit un trajet, elle n'en commence pas un.
    public var isExit: Bool?
    /// Le trajet guidé dont ce passage fait partie : ses passages suivants sont des correspondances.
    public var journey: String?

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
            // Bus ou tram puis métro, train ou RER (ou l'inverse) : une seule course, au prix du métro-train-RER (IDFM
            // 2026 : seul Liberté+ permet cette correspondance).
            return (kind.rail ? Fares2026.liberteRail : (kind.bus ? Fares2026.liberteBus : 0)) * factor
        case .navigoMonth, .navigoYear, .navigoWeek:
            return nil
        }
    }

    /// Les courses : un trajet et ses correspondances, payés une fois. Ce sont les passages au portique d'un même trajet
    /// guidé, dans les délais d'IDFM : 2 h depuis une première validation en métro, train ou RER, 1 h 30 depuis un bus
    /// ou un tram. Les autres validations, sans trajet guidé, comptent chacune pour une course.
    public static func fares(_ trips: [TripRecord]) -> [[TripRecord]] {
        var groups: [[TripRecord]] = []
        for trip in trips.sorted(by: { $0.start < $1.start }) {
            if let journey = trip.journey, let first = groups.last?.first, first.journey == journey,
               !trip.fareKind.airport, !first.fareKind.airport,
               trip.start.timeIntervalSince(first.start) <= (first.fareKind.rail ? 2 * 3600 : 90 * 60) {
                groups[groups.count - 1].append(trip)
            } else {
                groups.append([trip])
            }
        }
        return groups
    }

    /// Ce qu'emprunte une course, toutes correspondances comprises.
    public static func kind(ofFare group: [TripRecord]) -> FareKind {
        let kinds = group.map(\.fareKind)
        return FareKind(rail: kinds.contains { $0.rail }, bus: kinds.contains { $0.bus }, airport: kinds.contains { $0.airport })
    }

    /// Ce que coûte chaque trajet dans sa course : le premier son prix, une correspondance ce qu'elle ajoute (souvent
    /// rien ; le passage du bus au RER avec Liberté+, la différence). Par identifiant de trajet.
    public static func prices(of trips: [TripRecord], pass: TransportPass, reduced: Bool) -> [String: TripPrice] {
        var result: [String: TripPrice] = [:]
        for group in fares(trips) {
            var paid = 0.0
            for (index, trip) in group.enumerated() {
                guard let total = price(of: kind(ofFare: Array(group[...index])), pass: pass, reduced: reduced) else {
                    result[trip.id] = TripPrice(amount: nil, isConnection: index > 0)
                    continue
                }
                result[trip.id] = TripPrice(amount: max(0, total - paid), isConnection: index > 0)
                paid = max(paid, total)
            }
        }
        return result
    }

    /// Le mois de `month` (n'importe quel jour du mois) : trajets, dépense, comparaison des titres.
    public static func month(_ month: Date, trips: [TripRecord], pass: TransportPass, reduced: Bool,
                             calendar: Calendar = Expenses.calendar) -> MonthlyExpenses {
        let inMonth = trips.filter { calendar.isDate($0.start, equalTo: month, toGranularity: .month) }
        var byPass: [TransportPass: Double] = [:]
        for candidate in TransportPass.allCases {
            byPass[candidate] = cost(of: inMonth, pass: candidate, reduced: reduced, calendar: calendar)
        }
        // Un trajet et ses correspondances comptent pour un seul trajet, comme sur la facture d'IDFM.
        let kinds = fares(inMonth).map { kind(ofFare: $0) }
        return MonthlyExpenses(
            trips: kinds.count,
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
            // Un ticket par course, et un de chaque sorte quand on passe du bus au métro.
            return fares(trips).reduce(0) { $0 + (price(of: kind(ofFare: $1), pass: .tickets, reduced: reduced) ?? 0) }
        case .libertePlus:
            // Plafond du Navigo Jour par journée, hors aéroports.
            var total = 0.0
            let days = Dictionary(grouping: fares(trips)) { calendar.startOfDay(for: $0[0].start) }
            for (_, dayFares) in days {
                var capped = 0.0, airports = 0.0
                for fare in dayFares {
                    let fareKind = Self.kind(ofFare: fare)
                    if fareKind.airport {
                        airports += Fares2026.airport * factor
                        if fareKind.bus { capped += Fares2026.liberteBus * factor }
                    } else {
                        capped += price(of: fareKind, pass: .libertePlus, reduced: reduced) ?? 0
                    }
                }
                total += min(capped, Fares2026.navigoDay * factor) + airports
            }
            return total
        }
    }

    /// Des validations Navigo qu'aucun trajet guidé ne couvre deviennent des trajets (une validation à l'entrée
    /// d'une station = un trajet en métro-train-RER ; à un valideur de bus = un trajet en bus-tram), avec la ligne prise
    /// quand le guidage l'a notée. Une validation de sortie (gare de RER) n'est pas un trajet : elle donne la sortie de
    /// la validation d'avant.
    public static func trips(from validations: [NavigoValidation], besides guided: [TripRecord]) -> [TripRecord] {
        let sorted = validations.sorted { $0.date < $1.date }
        return sorted.enumerated().compactMap { index, validation in
            guard validation.isExit != true, !guided.contains(where: { $0.covers(validation) }) else { return nil }
            var exit = validation.exit
            if exit == nil, let next = sorted.dropFirst(index + 1).first, next.isExit == true,
               next.date.timeIntervalSince(validation.date) < 3 * 3600 {
                exit = next.station
            }
            var trip = TripRecord(id: "navigo-\(Int(validation.date.timeIntervalSince1970))", start: validation.date, end: validation.date,
                                  origin: validation.station ?? "Validation Navigo", destination: exit ?? "", lines: validation.lines ?? [],
                                  source: .navigo, isBusOnly: validation.looksLikeBus)
            trip.journey = validation.journey
            return trip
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

// MARK: Bilan carbone

extension Leg {
    /// Distance parcourue sur cette section : celle donnée par IDFM, sinon d'arrêt en arrêt.
    var rideDistance: Double {
        if distance > 0 { return distance }
        let points = stops.compactMap(\.coordinate)
        return zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }
}

/// Le CO₂ évité en prenant les transports plutôt que la voiture, d'après les distances des trajets guidés.
/// Ordres de grandeur ADEME (impactco2.fr), en grammes d'équivalent CO₂ par km et par voyageur ; la voiture
/// est comptée thermique, seule à bord. Une estimation, pas une mesure.
public enum CarbonFootprint {
    public static let car = 218.0

    public static func factor(for mode: TransitMode) -> Double {
        switch mode {
        case .metro: return 4.4
        case .rer, .train: return 5.0
        case .tram: return 4.3
        case .bus: return 113
        case .cable, .other: return 10
        }
    }

    public struct Summary: Equatable, Sendable {
        /// Kilomètres en transport (trajets dont la distance est connue).
        public var kilometers: Double
        /// Kilogrammes de CO₂ émis en transport.
        public var emitted: Double
        /// Kilogrammes de CO₂ qu'aurait émis la voiture, moins ceux émis : évités.
        public var avoided: Double
        /// Trajets comptés (avec une distance connue).
        public var trips: Int
    }

    public static func summary(of trips: [TripRecord]) -> Summary {
        var kilometers = 0.0
        var emitted = 0.0
        var counted = 0
        for trip in trips {
            guard let byMode = trip.distanceByMode ?? trip.distance.map({ ["other": $0] }) else { continue }
            counted += 1
            for (mode, meters) in byMode {
                let km = meters / 1000
                kilometers += km
                emitted += km * factor(for: TransitMode(rawValue: mode) ?? .other) / 1000
            }
        }
        let avoided = max(0, kilometers * car / 1000 - emitted)
        return Summary(kilometers: kilometers, emitted: emitted, avoided: avoided, trips: counted)
    }
}

// MARK: Conseil de titre

public enum PassAdvice {
    /// « Avec vos trajets de ce mois, le Navigo Mois vous aurait coûté 14 € de moins. » (au moins 3 € d'écart)
    public static func saving(in summary: MonthlyExpenses, current: TransportPass) -> (pass: TransportPass, amount: Double)? {
        guard summary.trips > 0, let cheapest = summary.cheapest, cheapest != current,
              let mine = summary.byPass[current], let best = summary.byPass[cheapest], mine - best >= 3 else { return nil }
        return (cheapest, mine - best)
    }
}
