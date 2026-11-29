import XCTest
@testable import LigneCore

final class TravelStatsTests: XCTestCase {
    private var calendar: Calendar { Expenses.calendar }

    private func line(_ code: String, _ mode: TransitMode) -> LineInfo {
        LineInfo(id: "line:\(code)", code: code, mode: mode, modeName: "", colorHex: "FFCD00", textColorHex: "000000", direction: "")
    }

    private func trip(_ day: Int, _ hour: Int, _ minute: Int = 0, minutes: Double = 30, km: Double? = 10, from: String = "Châtelet",
                      to: String = "La Défense", lines: [LineInfo]) -> TripRecord {
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
        return TripRecord(id: "\(day)-\(hour)-\(minute)", start: start, end: start.addingTimeInterval(minutes * 60), origin: from,
                          destination: to, lines: lines, source: .guidance, distance: km.map { $0 * 1000 },
                          distanceByMode: km.map { [lines.first?.mode.rawValue ?? "metro": $0 * 1000] })
    }

    func testTotalsCollectionsRecordsAndRhythm() {
        let m1 = line("1", .metro), m3b = line("3bis", .metro), rerA = line("A", .rer), t3a = line("3a", .tram)
        let trips = [
            trip(2, 8, 10, lines: [m1]),             // lundi
            trip(3, 8, 5, lines: [m1, rerA]),        // mardi
            trip(4, 5, 42, minutes: 55, km: 25, lines: [rerA]),
            trip(4, 18, lines: [m3b]),
            trip(4, 23, 50, lines: [t3a]),
            trip(6, 1, 15, km: nil, lines: [m1]),    // vendredi, 1 h 15 du matin : le plus tardif
        ]
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20))!
        let stats = TravelStats.compute(trips: trips, period: .month, now: now, pass: .libertePlus, reduced: false)
        XCTAssertEqual(stats.trips, 6)
        XCTAssertEqual(stats.kilometers, 65, accuracy: 0.01, "le trajet sans distance n'est pas compté")
        XCTAssertEqual(stats.transitTime, (5 * 30 + 55) * 60)
        XCTAssertEqual(stats.lines.first?.line.code, "1")
        XCTAssertEqual(stats.lines.first?.count, 3)
        XCTAssertEqual(Set(stats.metro.taken.keys), ["1", "3B"])
        XCTAssertEqual(Set(stats.rer.taken.keys), ["A"])
        XCTAssertEqual(Set(stats.tram.taken.keys), ["T3A"])
        XCTAssertEqual(stats.longest?.value, 55 * 60)
        XCTAssertEqual(stats.farthest?.value, 25_000)
        XCTAssertEqual(stats.earliest?.value, 5 * 60 + 42, "5 h 42")
        XCTAssertEqual(stats.latest?.trip.id, "6-1-15", "1 h 15 du matin compte comme la fin de la soirée")
        XCTAssertEqual(stats.bestDay?.trips, 3)
        XCTAssertEqual(stats.longestStreak, 3, "2, 3 et 4 novembre")
        XCTAssertEqual(stats.activeDays, 4)
        XCTAssertEqual(stats.byWeekday[0], 1, "lundi")
        XCTAssertEqual(stats.favoriteWeekday, 2, "mercredi 4 novembre, trois trajets")
        XCTAssertEqual(stats.byHour[8], 2)
        XCTAssertEqual(stats.stations.first?.name, "Châtelet")
        XCTAssertGreaterThan(stats.spent, 0)
        XCTAssertGreaterThan(stats.co2Avoided, 10)
        XCTAssertTrue(stats.funFacts.contains { $0.contains("périphérique") })
        XCTAssertTrue(stats.funFacts.contains { $0.contains("Encore 14 lignes de métro") })
    }

    func testPeriodsAndEmptyStats() {
        let old = trip(1, 9, lines: [line("1", .metro)])
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        XCTAssertEqual(TravelStats.compute(trips: [old], period: .month, now: now, pass: .navigoMonth, reduced: false).trips, 0)
        XCTAssertEqual(TravelStats.compute(trips: [old], period: .year, now: now, pass: .navigoMonth, reduced: false).trips, 1)
        let empty = TravelStats.compute(trips: [], period: .all, now: now, pass: .navigoMonth, reduced: false)
        XCTAssertNil(empty.longest)
        XCTAssertTrue(empty.funFacts.isEmpty)
        XCTAssertEqual(TravelStats.collectionCode(line("7bis", .metro)), "7B")
        XCTAssertEqual(TravelStats.collectionCode(line("T3b", .tram)), "T3B")
    }
}
