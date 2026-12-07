import Foundation

/// Les statistiques des trajets : totaux, collection de lignes, records, rythmes, et quelques équivalences.
public struct TravelStats: Equatable, Sendable {
    public enum Period: String, CaseIterable, Identifiable, Sendable {
        case month, year, all

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .month: return tr("Ce mois")
            case .year: return tr("Cette année")
            case .all: return tr("Depuis le début")
            }
        }
    }

    public struct LineCount: Equatable, Sendable, Identifiable {
        public var line: LineInfo
        public var count: Int
        public var id: String { "\(line.mode.rawValue)-\(line.code)" }
    }

    public struct NameCount: Equatable, Sendable, Identifiable {
        public var name: String
        public var count: Int
        public var id: String { name }
    }

    /// Une collection de lignes : celles prises parmi toutes celles du réseau.
    public struct Collection: Equatable, Sendable {
        public var all: [String]
        /// Code de la ligne → la ligne telle qu'elle a été prise (pour ses couleurs officielles).
        public var taken: [String: LineInfo]

        public var count: Int { taken.count }
        public var isComplete: Bool { taken.count == all.count }
    }

    public struct Record: Equatable, Sendable {
        public var trip: TripRecord
        public var value: Double
    }

    public struct Day: Equatable, Sendable {
        public var date: Date
        public var trips: Int
    }

    public var trips = 0
    public var guidedTrips = 0
    public var kilometers = 0.0
    public var transitTime: TimeInterval = 0
    public var spent = 0.0
    public var co2Avoided = 0.0
    public var activeDays = 0
    public var lines: [LineCount] = []
    public var metro = Collection(all: TravelStats.metroCodes, taken: [:])
    public var rer = Collection(all: TravelStats.rerCodes, taken: [:])
    public var tram = Collection(all: TravelStats.tramCodes, taken: [:])
    public var stations: [NameCount] = []
    public var longest: Record?
    public var farthest: Record?
    /// Le départ le plus matinal et le plus tardif (heure de la journée, la nuit comptant jusqu'à 4 h).
    public var earliest: Record?
    public var latest: Record?
    public var bestDay: Day?
    public var longestStreak = 0
    /// Du lundi (0) au dimanche (6).
    public var byWeekday = [Int](repeating: 0, count: 7)
    /// Par heure de départ (0 à 23).
    public var byHour = [Int](repeating: 0, count: 24)

    public static let metroCodes = ["1", "2", "3", "3B", "4", "5", "6", "7", "7B", "8", "9", "10", "11", "12", "13", "14"]
    public static let rerCodes = ["A", "B", "C", "D", "E"]
    public static let tramCodes = ["T1", "T2", "T3A", "T3B", "T4", "T5", "T6", "T7", "T8", "T9", "T10", "T11", "T12", "T13", "T14"]

    public init() {}

    /// Le code d'une ligne tel qu'il figure dans les collections (« 3bis » → « 3B », « 3a » → « T3A »).
    public static func collectionCode(_ line: LineInfo) -> String {
        var code = line.code.uppercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "BIS", with: "B")
        if line.mode == .tram, !code.hasPrefix("T") { code = "T" + code }
        return code
    }

    public static func compute(trips allTrips: [TripRecord], period: Period, now: Date, pass: TransportPass, reduced: Bool,
                               calendar: Calendar = Expenses.calendar) -> TravelStats {
        let trips = allTrips.filter { trip in
            switch period {
            case .month: return calendar.isDate(trip.start, equalTo: now, toGranularity: .month)
            case .year: return calendar.isDate(trip.start, equalTo: now, toGranularity: .year)
            case .all: return true
            }
        }.sorted { $0.start < $1.start }
        var stats = TravelStats()
        // Un trajet et ses correspondances (les passages au portique d'un même trajet guidé) comptent pour un.
        let fares = Expenses.fares(trips)
        stats.trips = fares.count
        guard !trips.isEmpty else { return stats }

        let footprint = CarbonFootprint.summary(of: trips)
        stats.kilometers = footprint.kilometers
        stats.co2Avoided = footprint.avoided
        stats.guidedTrips = trips.filter { $0.source == .guidance }.count
        stats.transitTime = trips.reduce(0) { $0 + max(0, $1.end.timeIntervalSince($1.start)) }

        // L'argent : mois par mois, avec le titre choisi.
        var months = Set<DateComponents>()
        for trip in trips { months.insert(calendar.dateComponents([.year, .month], from: trip.start)) }
        stats.spent = months.compactMap { calendar.date(from: $0) }
            .reduce(0) { $0 + Expenses.month($1, trips: trips, pass: pass, reduced: reduced, calendar: calendar).spent }

        // Lignes et collections.
        var lineCounts: [String: LineCount] = [:]
        for trip in trips {
            for line in trip.lines {
                let key = "\(line.mode.rawValue)-\(line.code)"
                lineCounts[key, default: LineCount(line: line, count: 0)].count += 1
                let code = collectionCode(line)
                switch line.mode {
                case .metro where metroCodes.contains(code): stats.metro.taken[code] = line
                case .rer where rerCodes.contains(code): stats.rer.taken[code] = line
                case .tram where tramCodes.contains(code): stats.tram.taken[code] = line
                default: break
                }
            }
        }
        stats.lines = lineCounts.values.sorted { $0.count > $1.count || ($0.count == $1.count && $0.id < $1.id) }

        // Stations (départs et arrivées).
        var stationCounts: [String: Int] = [:]
        for trip in trips {
            for name in [trip.origin, trip.destination] where !name.isEmpty && name != "Validation Navigo" {
                stationCounts[name, default: 0] += 1
            }
        }
        stats.stations = stationCounts.map { NameCount(name: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count || ($0.count == $1.count && $0.name < $1.name) }

        // Records.
        for trip in trips {
            let duration = trip.end.timeIntervalSince(trip.start)
            if duration > 0, duration > (stats.longest?.value ?? 0) { stats.longest = Record(trip: trip, value: duration) }
            if let distance = trip.distance, distance > (stats.farthest?.value ?? 0) { stats.farthest = Record(trip: trip, value: distance) }
            let parts = calendar.dateComponents([.hour, .minute], from: trip.start)
            var minutes = Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            if minutes < 4 * 60 { minutes += 24 * 60 }
            if minutes < (stats.earliest?.value ?? .infinity) { stats.earliest = Record(trip: trip, value: minutes) }
            if minutes > (stats.latest?.value ?? -1) { stats.latest = Record(trip: trip, value: minutes) }
        }
        for fare in fares {
            let weekday = calendar.component(.weekday, from: fare[0].start)
            stats.byWeekday[(weekday + 5) % 7] += 1
            stats.byHour[calendar.component(.hour, from: fare[0].start)] += 1
        }

        // Jours : le plus chargé, et la plus longue série de jours d'affilée.
        let days = Dictionary(grouping: fares) { calendar.startOfDay(for: $0[0].start) }
        stats.activeDays = days.count
        if let best = days.max(by: { $0.value.count < $1.value.count || ($0.value.count == $1.value.count && $0.key > $1.key) }) {
            stats.bestDay = Day(date: best.key, trips: best.value.count)
        }
        var streak = 0
        var previous: Date?
        for day in days.keys.sorted() {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous), calendar.isDate(next, inSameDayAs: day) {
                streak += 1
            } else {
                streak = 1
            }
            stats.longestStreak = max(stats.longestStreak, streak)
            previous = day
        }
        return stats
    }

    /// Le jour de la semaine préféré (0 = lundi).
    public var favoriteWeekday: Int? {
        guard let best = byWeekday.max(), best > 0 else { return nil }
        return byWeekday.firstIndex(of: best)
    }

    /// Quelques équivalences pour donner une idée des chiffres.
    public var funFacts: [String] {
        var facts: [String] = []
        if kilometers >= 35 {
            facts.append(tr("L'équivalent de %@ tour%@ du boulevard périphérique.", Self.number(kilometers / 35), kilometers >= 70 ? "s" : ""))
        } else if kilometers >= 1 {
            facts.append(tr("La tour Eiffel couchée %@ fois bout à bout.", Int((kilometers * 1000 / 330).rounded())))
        }
        if kilometers >= 465 { facts.append(tr("Plus qu'un Paris–Lyon par la route (465 km).")) }
        if transitTime >= 2700 {
            facts.append(tr("%@ épisodes de série de 45 minutes, passés en transport.", Int(transitTime / 2700)))
        }
        if co2Avoided >= 0.5 {
            facts.append(tr("%@ km de voiture qui n'ont pas été faits.", Int((co2Avoided / CarbonFootprint.car * 1000).rounded())))
        }
        if stations.count >= 5 { facts.append(tr("%@ stations différentes au compteur.", stations.count)) }
        if metro.count > 0 {
            facts.append(metro.isComplete ? tr("Toutes les lignes de métro : collection complète !")
                         : tr("Encore %@ ligne%@ de métro à découvrir.", metro.all.count - metro.count, metro.all.count - metro.count > 1 ? "s" : ""))
        }
        return facts
    }

    private static func number(_ value: Double) -> String {
        value >= 10 ? "\(Int(value.rounded()))" : String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }
}
