import XCTest
@testable import DBLCore

final class StatsTests: XCTestCase {
    private let calendar = TestClock.calendar
    private var setup = Defaults.setup()

    func testDayReportCountsAndAvailability() {
        var journal = Journal(setup: setup)
        let jivaro = setup.machines[2]
        let coiffes = jivaro.consumables[0]
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(6, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(6, 30), autoShift: true)
        if let id = journal.entries.last(where: { $0.kind == .breakdown })?.id { journal.setReason("Bourrage", for: id) }
        _ = journal.log(.refill, machineID: jivaro.id, consumableID: coiffes.id, at: TestClock.at(7, 0), autoShift: true)
        _ = journal.log(.refill, machineID: jivaro.id, consumableID: coiffes.id, at: TestClock.at(7, 40), autoShift: true)
        _ = journal.log(.pallet, machineID: jivaro.id, consumableID: coiffes.id, at: TestClock.at(8, 0), autoShift: true)
        _ = journal.log(.conveyor, at: TestClock.at(9, 5), autoShift: true)
        _ = journal.log(.conveyor, reason: "Sortie Jivaro", at: TestClock.at(9, 35), autoShift: true)
        _ = journal.togglePersonal(.toilet, at: TestClock.at(10, 0), autoShift: true)
        _ = journal.togglePersonal(.toilet, at: TestClock.at(10, 5), autoShift: true)
        _ = journal.endShift(at: TestClock.at(13, 0), closeBreakdowns: true)

        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(14, 0), calendar: calendar)
        XCTAssertEqual(report.activeDuration, 8 * 3600)
        XCTAssertEqual(report.breakdownCount, 1)
        XCTAssertEqual(report.totalDowntime, 30 * 60)
        XCTAssertEqual(report.stats(for: jivaro.id)?.mttr, 30 * 60)
        XCTAssertEqual(report.consumableStats(machineID: jivaro.id, consumableID: coiffes.id)?.refills, 2)
        XCTAssertEqual(report.consumableStats(machineID: jivaro.id, consumableID: coiffes.id)?.averageRefillInterval, 40 * 60)
        XCTAssertEqual(report.palletCount, 1)
        XCTAssertEqual(report.conveyorCount, 2)
        XCTAssertEqual(report.zones.map(\.zone).sorted(), [noZoneLabel, "Sortie Jivaro"].sorted())
        XCTAssertEqual(report.toilet.count, 1)
        XCTAssertEqual(report.toilet.total, 5 * 60)
        XCTAssertEqual(report.reasons.first?.reason, "Bourrage")
        XCTAssertEqual(report.hours[9].conveyors, 2)
        // 5 machines × 8 h, 30 min d'arrêt.
        XCTAssertEqual(report.availability!, 1 - 1800.0 / (5 * 8 * 3600), accuracy: 0.0001)
        XCTAssertFalse(Insights.day(report).isEmpty)
    }

    func testOngoingBreakdownIsCountedUntilNowAndClippedToShift() {
        var journal = Journal(setup: setup)
        let printer = setup.machines[0]
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleBreakdown(machineID: printer.id, at: TestClock.at(4, 0), autoShift: true)
        // La panne notée « en retard » a avancé le poste à 4 h.
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(4, 30), calendar: calendar)
        XCTAssertEqual(report.stats(for: printer.id)?.downtime, 30 * 60)
        XCTAssertTrue(report.stats(for: printer.id)?.isDown ?? false)
    }

    func testNightShiftStaysOnItsStartDay() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(21, 0, day: 29))
        _ = journal.log(.conveyor, at: TestClock.at(2, 0, day: 30), autoShift: true)
        _ = journal.endShift(at: TestClock.at(5, 0, day: 30), closeBreakdowns: true)
        _ = journal.log(.conveyor, at: TestClock.at(14, 0, day: 30), autoShift: false)
        let days = journal.workDays(now: TestClock.at(15, 0), calendar: calendar)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].day, calendar.startOfDay(for: TestClock.at(12, 0, day: 29)))
        XCTAssertEqual(days[0].entries.count, 1)
        XCTAssertEqual(days[1].entries.count, 1)
        XCTAssertEqual(journal.focusDay(now: TestClock.at(6, 0), calendar: calendar), days[0].day)
    }

    func testPeriodReportAggregatesDemoData() {
        let now = TestClock.at(12, 0)
        let entries = DemoData.make(setup: setup, days: 28, now: now, calendar: calendar)
        XCTAssertFalse(entries.isEmpty)
        XCTAssertTrue(entries.allSatisfy(\.isDemo))
        let journal = Journal(setup: setup, entries: entries)
        let week = journal.periodReport(lastDays: 7, now: now, calendar: calendar)
        XCTAssertEqual(week.days.count, 4, "du mardi au vendredi : aujourd'hui n'a pas encore de données")
        XCTAssertNotNil(week.availability)
        XCTAssertNotNil(week.previousAvailability)
        XCTAssertGreaterThan(week.refillCount, 0)
        XCTAssertGreaterThan(week.conveyorCount, 0)
        XCTAssertEqual(week.machines.count, 5)
        XCTAssertFalse(Insights.period(week).isEmpty)

        let all = journal.periodReport(lastDays: nil, now: now, calendar: calendar)
        XCTAssertEqual(all.days.count, 20)
        XCTAssertGreaterThanOrEqual(all.breakdownCount, week.breakdownCount)
        XCTAssertEqual(all.weekdays.reduce(0) { $0 + $1.days }, 20)
    }

    func testFormats() {
        XCTAssertEqual(Fmt.duration(42), "42\u{00A0}s")
        XCTAssertEqual(Fmt.duration(12 * 60 + 20), "12\u{00A0}min")
        XCTAssertEqual(Fmt.duration(3600 + 5 * 60), "1\u{00A0}h\u{00A0}05")
        XCTAssertEqual(Fmt.duration(2 * 3600), "2\u{00A0}h")
        XCTAssertEqual(Fmt.percent(0.936), "94\u{202F}%")
        XCTAssertEqual(Fmt.clock(TestClock.at(5, 2), calendar: calendar), "05:02")
        XCTAssertEqual(Fmt.dayTitle(TestClock.at(5, 2), calendar: calendar), "Lundi 30 novembre")
        XCTAssertEqual(Fmt.mondayBasedWeekday(TestClock.at(5, 2), calendar: calendar), 1)
        XCTAssertEqual(Fmt.relativeDay(TestClock.at(5, 2), now: TestClock.at(18, 0), calendar: calendar), "Aujourd'hui")
        XCTAssertEqual(Fmt.ofNoun("Papier"), "de papier")
        XCTAssertEqual(Fmt.ofNoun("Étiquettes"), "d'étiquettes")
        XCTAssertEqual(Fmt.lowercasedName("ID Pack"), "ID Pack")
    }
}
