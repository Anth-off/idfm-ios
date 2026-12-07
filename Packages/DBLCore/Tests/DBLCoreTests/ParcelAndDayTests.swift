import XCTest
@testable import DBLCore

final class ParcelAndDayTests: XCTestCase {
    private let calendar = TestClock.calendar
    private var setup = Defaults.setup()
    private var printer1: Machine { setup.machines[0] }
    private var printer2: Machine { setup.machines[1] }

    func testPrintersCountParcelsByDefaultAndOldSetupsToo() throws {
        XCTAssertEqual(setup.machines.map(\.countsParcels), [true, true, false, false, false])
        let old = #"{"id":"0B1E6B7A-6B2C-4B85-9C55-3A0F8E7A1C11","name":"Imprimante 1","kind":"printer","consumables":[]}"#
        XCTAssertTrue(try JSONDecoder().decode(Machine.self, from: Data(old.utf8)).countsParcels)
    }

    func testParcelCountsGiveRatesAndLostEstimate() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleProductionStop(at: TestClock.at(9, 0), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 30), autoShift: true)
        _ = journal.endShift(at: TestClock.at(13, 0), closeBreakdowns: true)
        let day = TestClock.at(0, 0)
        journal.setParcelCounts([printer1.id: 650, printer2.id: 550], day: day, at: TestClock.at(13, 0), now: TestClock.at(14, 0), calendar: calendar)

        let report = journal.dayReport(day, now: TestClock.at(14, 0), calendar: calendar)
        XCTAssertEqual(report.parcelTotal, 1200)
        XCTAssertEqual(report.parcels.map(\.quantity), [650, 550])
        XCTAssertEqual(report.parcelsPerHour!, 150, accuracy: 0.001)
        XCTAssertEqual(report.parcelsPerRunningHour!, 1200 / 7.5, accuracy: 0.001)
        XCTAssertEqual(report.parcelsLostEstimate, 80)
        XCTAssertTrue(Insights.day(report).first?.hasPrefix("1\u{202F}200 colis (Imprimante 1 : 650") ?? false)
        XCTAssertTrue(ShiftReport.text(report, calendar: calendar, now: TestClock.at(14, 0)).contains("Colis : 1\u{202F}200"))
        XCTAssertTrue(CSVExport.make(entries: journal.entries, setup: setup, calendar: calendar, now: TestClock.at(14, 0)).contains(";Colis passés;Imprimante 1;;;;650"))

        // Corriger un comptage le met à jour, 0 l'efface ; Annuler revient en arrière.
        let undo = journal.setParcelCounts([printer1.id: 700, printer2.id: 0], day: day, at: TestClock.at(13, 0), now: TestClock.at(14, 0), calendar: calendar)
        XCTAssertEqual(journal.dayReport(day, now: TestClock.at(14, 0), calendar: calendar).parcelTotal, 700)
        journal.undo(undo)
        XCTAssertEqual(journal.dayReport(day, now: TestClock.at(14, 0), calendar: calendar).parcelTotal, 1200)
    }

    func testPeriodParcelStats() {
        let now = TestClock.at(12, 0)
        let journal = Journal(setup: setup, entries: DemoData.make(setup: setup, days: 14, now: now, calendar: calendar))
        let period = journal.periodReport(lastDays: 14, now: now, calendar: calendar)
        XCTAssertEqual(period.parcelDays.count, period.days.count)
        XCTAssertGreaterThan(period.parcelTotal ?? 0, 0)
        XCTAssertNotNil(period.parcelsPerShift)
        XCTAssertNotNil(period.parcelsPerRunningHour)
        XCTAssertEqual(period.parcelsByMachine.count, 2)
        XCTAssertNotNil(period.bestParcelDay)
        XCTAssertTrue(Insights.period(period).contains { $0.hasPrefix("Colis : ") })
    }

    func testDeleteDayRemovesItsShiftsAndEntriesOnly() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(21, 0, day: 29))
        _ = journal.log(.conveyor, at: TestClock.at(2, 0, day: 30), autoShift: true)
        _ = journal.endShift(at: TestClock.at(5, 0, day: 30), closeBreakdowns: true)
        _ = journal.startShift(at: TestClock.at(13, 0, day: 30))
        _ = journal.log(.conveyor, at: TestClock.at(14, 0, day: 30), autoShift: true)
        _ = journal.endShift(at: TestClock.at(20, 0, day: 30), closeBreakdowns: true)
        XCTAssertEqual(journal.entries.count, 4)

        let undo = journal.deleteDay(TestClock.at(0, 0, day: 29), now: TestClock.at(21, 0), calendar: calendar)
        XCTAssertEqual(journal.entries.count, 2, "le poste de nuit du 29 et son déblocage de 2 h partent")
        XCTAssertTrue(journal.entries.allSatisfy { $0.start >= TestClock.at(13, 0, day: 30) })
        journal.undo(undo)
        XCTAssertEqual(journal.entries.count, 4)
    }
}
