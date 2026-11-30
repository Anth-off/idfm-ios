import XCTest
@testable import DBLCore

final class StoreAndExportTests: XCTestCase {
    private let calendar = TestClock.calendar
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("dbl-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRoundTripAndOnlyChangedMonthsAreWritten() throws {
        let setup = Defaults.setup()
        var journal = Journal(setup: setup)
        _ = journal.log(.conveyor, at: TestClock.at(9, 0, day: 30, month: 10), autoShift: true)
        _ = journal.log(.conveyor, at: TestClock.at(9, 0, day: 30, month: 11), autoShift: true)

        let store = JournalStore(directory: directory)
        _ = try store.load()
        try store.save(setup: setup)
        XCTAssertEqual(try store.save(entries: journal.entries, calendar: calendar), ["2026-10", "2026-11"])

        _ = journal.log(.conveyor, at: TestClock.at(10, 0, day: 30, month: 11), autoShift: true)
        XCTAssertEqual(try store.save(entries: journal.entries, calendar: calendar), ["2026-11"])

        let reloaded = try JournalStore(directory: directory).load()
        XCTAssertEqual(reloaded.setup, setup)
        XCTAssertEqual(reloaded.entries, journal.entries)
    }

    func testUnreadableMonthIsSetAsideNotOverwritten() throws {
        let store = JournalStore(directory: directory)
        _ = try store.load()
        let file = directory.appendingPathComponent("entries/2026-11.json")
        try Data("pas du json".utf8).write(to: file)
        let loaded = try JournalStore(directory: directory).load()
        XCTAssertEqual(loaded.quarantined.count, 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("entries").path)
        XCTAssertTrue(files.contains { $0.contains("illisible") })
    }

    func testCSVUsesFrenchConventions() {
        let setup = Defaults.setup()
        var journal = Journal(setup: setup)
        let machine = setup.machines[3]
        _ = journal.toggleBreakdown(machineID: machine.id, at: TestClock.at(9, 0), autoShift: false)
        _ = journal.toggleBreakdown(machineID: machine.id, at: TestClock.at(9, 12, 30), autoShift: false)
        _ = journal.log(.note, note: "Capteur; à revoir \"vite\"", at: TestClock.at(9, 20), autoShift: false)
        let csv = CSVExport.make(entries: journal.entries, setup: setup, calendar: calendar, now: TestClock.at(12, 0))
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}Date;Début;Fin"))
        XCTAssertTrue(csv.contains("30/11/2026;09:00;09:12;12,5;Panne;C56;;;"))
        XCTAssertTrue(csv.contains("\"Capteur; à revoir \"\"vite\"\"\""))
    }

    func testShiftReportAndBackup() throws {
        let setup = Defaults.setup()
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.log(.refill, machineID: setup.machines[2].id, consumableID: setup.machines[2].consumables[0].id, at: TestClock.at(6, 0), autoShift: true)
        _ = journal.log(.conveyor, at: TestClock.at(7, 0), autoShift: true)
        _ = journal.endShift(at: TestClock.at(12, 30), closeBreakdowns: true)
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(13, 0), calendar: calendar)
        let text = ShiftReport.text(report, calendar: calendar, now: TestClock.at(13, 0))
        XCTAssertTrue(text.contains("Lundi 30 novembre"))
        XCTAssertTrue(text.contains("05:00 → 12:30"))
        XCTAssertTrue(text.contains("Pannes : aucune"))
        XCTAssertTrue(text.contains("Remplissages : Coiffes ×1"))

        let data = try Backup(setup: setup, entries: journal.entries, exportedAt: TestClock.at(13, 0)).encoded()
        let restored = try Backup.decode(data)
        XCTAssertEqual(restored.entries, journal.entries)
        XCTAssertEqual(restored.setup, setup)
        XCTAssertThrowsError(try Backup.decode(Data(#"{"format":"autre","version":1,"exportedAt":"2026-11-30T12:00:00Z","setup":{},"entries":[]}"#.utf8)))
    }
}
