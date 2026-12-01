import XCTest
@testable import DBLCore

final class SupplyUnitTests: XCTestCase {
    func testPaperComesInBoxesAndOldSetupsAreMigrated() throws {
        let paper = Defaults.consumables(for: .printer)[0]
        XCTAssertEqual(paper.supplyUnit, .box)
        XCTAssertEqual(Defaults.consumables(for: .lidder)[0].supplyUnit, .pallet)

        let old = #"[{"id":"0B1E6B7A-6B2C-4B85-9C55-3A0F8E7A1C11","name":"Papier","symbol":"doc.text.fill","usesPallets":true},"#
            + #"{"id":"1B1E6B7A-6B2C-4B85-9C55-3A0F8E7A1C11","name":"Coiffes","symbol":"square.stack.3d.up.fill","usesPallets":true}]"#
        let decoded = try JSONDecoder().decode([Consumable].self, from: Data(old.utf8))
        XCTAssertEqual(decoded.map(\.supplyUnit), [.box, .pallet])
    }

    func testReportsSayCartonForPaper() {
        let calendar = TestClock.calendar
        let setup = Defaults.setup()
        let printer = setup.machines[0]
        let jivaro = setup.machines[2]
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.log(.pallet, machineID: printer.id, consumableID: printer.consumables[0].id, at: TestClock.at(6, 0), autoShift: true)
        _ = journal.log(.pallet, machineID: printer.id, consumableID: printer.consumables[0].id, at: TestClock.at(8, 0), autoShift: true)
        _ = journal.log(.pallet, machineID: jivaro.id, consumableID: jivaro.consumables[0].id, at: TestClock.at(7, 0), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 0), autoShift: true)
        _ = journal.log(.pallet, machineID: printer.id, consumableID: printer.consumables[0].id, at: TestClock.at(9, 1), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 5), autoShift: true)
        _ = journal.endShift(at: TestClock.at(12, 0), closeBreakdowns: true)

        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(13, 0), calendar: calendar)
        let text = ShiftReport.text(report, calendar: calendar, now: TestClock.at(13, 0))
        XCTAssertTrue(text.contains("Changements : 3 cartons de papier · 1 palette de coiffes"), text)
        XCTAssertEqual(report.stopCauses.first?.cause, "Changement de carton")
        let csv = CSVExport.make(entries: journal.entries, setup: setup, calendar: calendar, now: TestClock.at(13, 0))
        XCTAssertTrue(csv.contains(";Changement de carton;Imprimante 1;Papier;"))
        XCTAssertTrue(csv.contains(";Changement de palette;Jivaro;Coiffes;"))
    }
}
