import XCTest
@testable import DBLCore

/// Outils communs : calendrier de Paris et dates lisibles.
enum TestClock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        calendar.firstWeekday = 2
        return calendar
    }()

    /// 30 novembre 2026 (un lundi) à hh:mm:ss, heure de Paris.
    static func at(_ hour: Int, _ minute: Int, _ second: Int = 0, day: Int = 30, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
    }
}

final class JournalTests: XCTestCase {
    private var setup = Defaults.setup()
    private var printer: Machine { setup.machines[0] }
    private var jivaro: Machine { setup.machines[2] }

    func testBreakdownToggleStartsThenEnds() {
        var journal = Journal(setup: setup)
        let start = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 41), autoShift: true)
        XCTAssertEqual(start.change, .started)
        XCTAssertTrue(start.autoStartedShift)
        XCTAssertNotNil(journal.openShift)
        XCTAssertNotNil(journal.openBreakdown(machineID: jivaro.id))

        let end = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 53), autoShift: true)
        XCTAssertEqual(end.change, .ended)
        XCTAssertEqual(end.entry?.duration(now: TestClock.at(12, 0)), 12 * 60)
        XCTAssertNil(journal.openBreakdown(machineID: jivaro.id))
        XCTAssertEqual(journal.entries.filter { $0.kind == .shift }.count, 1)
    }

    func testDoubleTapWithinTenSecondsCancels() {
        var journal = Journal(setup: setup)
        _ = journal.toggleBreakdown(machineID: printer.id, at: TestClock.at(10, 0, 0), autoShift: false)
        let second = journal.toggleBreakdown(machineID: printer.id, at: TestClock.at(10, 0, 6), autoShift: false)
        XCTAssertEqual(second.change, .cancelled)
        XCTAssertTrue(journal.entries.isEmpty)
    }

    func testToiletClosesPauseAndPersonalIsExclusive() {
        var journal = Journal(setup: setup)
        _ = journal.togglePersonal(.pause, at: TestClock.at(10, 0), autoShift: true)
        let toilet = journal.togglePersonal(.toilet, at: TestClock.at(10, 20), autoShift: true)
        XCTAssertEqual(toilet.change, .started)
        XCTAssertEqual(toilet.closed.map(\.kind), [.pause])
        XCTAssertEqual(journal.openPersonal?.kind, .toilet)
        let end = journal.togglePersonal(.toilet, at: TestClock.at(10, 26), autoShift: true)
        XCTAssertEqual(end.change, .ended)
        XCTAssertNil(journal.openPersonal)
    }

    func testRetroActionMovesShiftStartBack() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 10))
        _ = journal.log(.conveyor, at: TestClock.at(4, 58), autoShift: true)
        XCTAssertEqual(journal.openShift?.start, TestClock.at(4, 58))
    }

    func testUndoRestoresPreviousState() {
        var journal = Journal(setup: setup)
        let first = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 0), autoShift: true)
        let snapshot = journal
        let end = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 30), autoShift: true)
        journal.undo(end.undo)
        XCTAssertEqual(journal, snapshot)
        journal.undo(first.undo)
        XCTAssertTrue(journal.entries.isEmpty, "le poste démarré automatiquement disparaît aussi")
    }

    func testEndShiftClosesPersonalAndOptionallyBreakdowns() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(11, 0), autoShift: true)
        _ = journal.togglePersonal(.toilet, at: TestClock.at(12, 20), autoShift: true)
        let result = journal.endShift(at: TestClock.at(12, 30), closeBreakdowns: false)
        XCTAssertEqual(result.change, .ended)
        XCTAssertNil(journal.openShift)
        XCTAssertNil(journal.openPersonal)
        XCTAssertNotNil(journal.openBreakdown(machineID: jivaro.id), "la panne reste ouverte pour le poste suivant")

        var other = Journal(setup: setup)
        _ = other.startShift(at: TestClock.at(5, 0))
        _ = other.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(11, 0), autoShift: true)
        _ = other.endShift(at: TestClock.at(12, 30), closeBreakdowns: true)
        XCTAssertTrue(other.openBreakdowns.isEmpty)
    }

    func testStaleShiftClosesAtLastActivity() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.log(.conveyor, at: TestClock.at(12, 10), autoShift: true)
        XCTAssertNil(journal.closeStaleShift(now: TestClock.at(18, 0)))
        let closed = journal.closeStaleShift(now: TestClock.at(5, 0, day: 1, month: 12))
        XCTAssertEqual(closed?.entry?.end, TestClock.at(12, 10))
        XCTAssertNil(journal.openShift)
    }

    func testEntriesStaySortedAfterEdits() {
        var journal = Journal(setup: setup)
        _ = journal.log(.conveyor, at: TestClock.at(10, 0), autoShift: false)
        _ = journal.log(.conveyor, at: TestClock.at(8, 0), autoShift: false)
        var late = journal.entries[0]
        late.start = TestClock.at(11, 0)
        journal.upsert(late)
        XCTAssertEqual(journal.entries.map(\.start), [TestClock.at(10, 0), TestClock.at(11, 0)])
    }

    func testShortNames() {
        XCTAssertEqual(Machine.abbreviate("Imprimante 1"), "Imp. 1")
        XCTAssertEqual(Machine.abbreviate("Jivaro"), "Jivaro")
        XCTAssertEqual(Machine.abbreviate("ID Pack"), "ID Pack")
        XCTAssertEqual(Machine.abbreviate("Séparateurs"), "Sépar.")
    }

    func testUnknownKindsDecodeSafely() throws {
        let json = #"[{"id":"0B1E6B7A-6B2C-4B85-9C55-3A0F8E7A1C11","kind":"futur","start":1000}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let entries = try decoder.decode([Entry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.first?.kind, .note)
    }
}
