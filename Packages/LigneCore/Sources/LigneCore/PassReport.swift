import Foundation

/// Bilans locaux du Pass. Seul l'historique normal intervient, jamais les journaux de diagnostic.
public struct PassReport: Sendable {
    public enum Period: Int, CaseIterable, Sendable {
        case week = 7, month = 30, quarter = 90
    }

    public struct Summary: Equatable, Sendable {
        public let start: Date
        public let lastDay: Date
        public let journeys: Int
        public let activeDays: Int
        public let duration: TimeInterval?
        public let averageDuration: TimeInterval?
        public let distance: Double?
        public let avoidedCO2: Double?
        public let byWeekday: [Int]
        public let connections: Int
        public let byHour: [Int]
        public let longestJourney: TimeInterval?
        public let longestStreak: Int
        public let lines: [TravelStats.LineCount]
        public let measuredArrivals: Int
        public let withinFiveMinutes: Int

        fileprivate init(start: Date, until end: Date, groups: [[TripRecord]], calendar: Calendar) {
            self.start = start
            lastDay = calendar.date(byAdding: .day, value: -1, to: end) ?? start
            // Une correspondance qui franchit minuit garde la date du début de la course.
            let rides = groups.filter { group in
                guard let first = group.first else { return false }
                return first.start >= start && first.start < end
            }
            let dates = rides.compactMap { $0.first?.start }
            journeys = dates.count
            let days = Set(dates.map { calendar.startOfDay(for: $0) }).sorted()
            activeDays = days.count
            var streak = 0
            var best = 0
            var previous: Date?
            for day in days {
                if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day {
                    streak += 1
                } else {
                    streak = 1
                }
                previous = day
                best = max(best, streak)
            }
            longestStreak = best
            connections = rides.filter { $0.count > 1 }.count
            var counts = Array(repeating: 0, count: 7)
            for date in dates { counts[(calendar.component(.weekday, from: date) + 5) % 7] += 1 }
            byWeekday = counts
            var hours = Array(repeating: 0, count: 24)
            for date in dates { hours[calendar.component(.hour, from: date)] += 1 }
            byHour = hours

            // Une ligne par trajet, même si plusieurs tronçons se succèdent sur cette ligne.
            var usage: [String: TravelStats.LineCount] = [:]
            for group in rides {
                var seen = Set<String>()
                for line in group.flatMap(\.lines) where !line.code.isEmpty {
                    let entry = TravelStats.LineCount(line: line, count: 0)
                    if seen.insert(entry.id).inserted {
                        usage[entry.id, default: entry].count += 1
                    }
                }
            }
            lines = usage.values.sorted { $0.count > $1.count || ($0.count == $1.count && $0.id < $1.id) }
            // Seule l'arrivée finale peut qualifier le trajet. Ne pas compter les retards inconnus.
            let delays = rides.compactMap { $0.last?.arrivalDelay }.filter(\.isFinite)
            measuredArrivals = delays.count
            withinFiveMinutes = delays.filter { $0 <= 300 }.count

            // Une validation seule ne donne pas une durée de trajet nulle.
            let durations = rides.compactMap { group -> TimeInterval? in
                guard let first = group.first, let arrival = group.map(\.end).max(),
                      arrival > first.start, group.allSatisfy({ $0.end > $0.start }) else { return nil }
                return arrival.timeIntervalSince(first.start)
            }
            let total = durations.reduce(0, +)
            longestJourney = durations.max()
            duration = durations.isEmpty ? nil : total
            averageDuration = durations.isEmpty ? nil : total / Double(durations.count)
            let carbon = CarbonFootprint.summary(of: rides.flatMap { $0 })
            distance = carbon.trips == 0 ? nil : carbon.kilometers
            avoidedCO2 = carbon.trips == 0 ? nil : carbon.avoided
        }
    }

    public let current: Summary
    public let previous: Summary

    public init(trips: [TripRecord], period: Period, now: Date, calendar: Calendar = Expenses.calendar) {
        let today = calendar.startOfDay(for: now)
        // Des jours civils plutôt qu'un nombre fixe de secondes, y compris au changement d'heure.
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let start = calendar.date(byAdding: .day, value: -period.rawValue, to: end) ?? today
        let before = calendar.date(byAdding: .day, value: -period.rawValue, to: start) ?? start
        let groups = Expenses.fares(trips.filter { $0.start <= now })
        current = Summary(start: start, until: end, groups: groups, calendar: calendar)
        previous = Summary(start: before, until: start, groups: groups, calendar: calendar)
    }
}

/// Les deux formules du même groupe ouvrent exactement les mêmes fonctions.
public enum NetworkPlan: String, CaseIterable, Sendable {
    case monthly, annual

    public func productID(bundle: String) -> String { bundle + ".pass." + rawValue }

    public static func match(_ identifier: String, bundle: String) -> NetworkPlan? {
        allCases.first { $0.productID(bundle: bundle) == identifier }
    }
}
