import XCTest
@testable import DBLCore

final class ProductionStopTests: XCTestCase {
    private let calendar = TestClock.calendar
    private var setup = Defaults.setup()
    private var jivaro: Machine { setup.machines[2] }
    private var c56: Machine { setup.machines[3] }

    func testStopLinksOngoingAndNewBreakdownsAndResumesOnLastRepair() {
        var journal = Journal(setup: setup)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 0), autoShift: true)
        let stop = journal.toggleProductionStop(at: TestClock.at(9, 1), autoShift: true)
        XCTAssertEqual(stop.change, .started)
        XCTAssertEqual(stop.entry?.linkedIDs?.count, 1, "liée à la panne en cours")

        _ = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(9, 5), autoShift: true)
        XCTAssertEqual(journal.openStop?.linkedIDs?.count, 2, "la nouvelle panne est liée aussi")

        let first = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 10), autoShift: true)
        XCTAssertTrue(first.closed.isEmpty)
        XCTAssertNotNil(journal.openStop, "la C56 est encore en panne")

        let last = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(9, 20), autoShift: true)
        XCTAssertEqual(last.closed.map(\.kind), [.stop], "dernière panne réparée : prod relancée")
        XCTAssertNil(journal.openStop)

        journal.undo(last.undo)
        XCTAssertNotNil(journal.openStop, "Annuler rouvre aussi l'arrêt")
        XCTAssertNotNil(journal.openBreakdown(machineID: c56.id))
    }

    func testNoAutoResumeWhenDisabledAndMisTapUnlinks() {
        var journal = Journal(setup: setup)
        _ = journal.toggleProductionStop(at: TestClock.at(10, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(10, 1, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(10, 1, 4), autoShift: true)
        XCTAssertNil(journal.openStop?.linkedIDs, "panne effacée : plus de lien")

        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(10, 2), autoShift: true)
        let repaired = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(10, 9), autoShift: true, autoResume: false)
        XCTAssertTrue(repaired.closed.isEmpty)
        XCTAssertNotNil(journal.openStop)
    }

    func testEventsAndAbsencesNotedDuringStopAreLinked() {
        var journal = Journal(setup: setup)
        let coiffes = jivaro.consumables[0]
        _ = journal.toggleProductionStop(at: TestClock.at(11, 0), autoShift: true)
        _ = journal.log(.pallet, machineID: jivaro.id, consumableID: coiffes.id, at: TestClock.at(11, 2), autoShift: true)
        _ = journal.log(.note, note: "rien", at: TestClock.at(11, 3), autoShift: true)
        _ = journal.togglePersonal(.toilet, at: TestClock.at(11, 4), autoShift: true)
        XCTAssertEqual(journal.openStop?.linkedIDs?.count, 2, "palette et toilettes, pas la note")
        let ended = journal.endShift(at: TestClock.at(11, 30), closeBreakdowns: false)
        XCTAssertTrue(ended.closed.contains { $0.kind == .stop }, "fin de poste : l'arrêt se termine")
    }

    func testRefillIsNeverACauseAndChosenCauseWins() {
        var journal = Journal(setup: setup)
        let coiffes = jivaro.consumables[0]
        _ = journal.startShift(at: TestClock.at(5, 0))
        let stop = journal.toggleProductionStop(at: TestClock.at(11, 13), autoShift: true)
        _ = journal.log(.refill, machineID: jivaro.id, consumableID: coiffes.id, at: TestClock.at(11, 15), autoShift: true)
        XCTAssertNil(journal.openStop?.linkedIDs, "un remplissage n'est pas lié")
        _ = journal.toggleProductionStop(at: TestClock.at(11, 20), autoShift: true)

        // Ancienne donnée : un remplissage lié, puis la cause choisie à la main.
        var edited = journal.entry(id: stop.entry!.id)!
        edited.linkedIDs = [journal.entries.first { $0.kind == .refill }!.id]
        edited.reason = "Convoyeur"
        journal.upsert(edited)
        _ = journal.endShift(at: TestClock.at(12, 0), closeBreakdowns: true)
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(13, 0), calendar: calendar)
        XCTAssertEqual(report.stopCauses.map(\.cause), ["Convoyeur"])
        XCTAssertEqual(report.stopCauses.first?.duration, 7 * 60)
    }

    func testChosenCauseWinsOverLinkedEvent() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        let stop = journal.toggleProductionStop(at: TestClock.at(9, 0), autoShift: true)
        _ = journal.log(.pallet, machineID: jivaro.id, consumableID: jivaro.consumables[0].id, at: TestClock.at(9, 1), autoShift: true)
        journal.setReason("Manque de cartons", for: stop.entry!.id)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 10), autoShift: true)
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(10, 0), calendar: calendar)
        XCTAssertEqual(report.stopCauses.map(\.cause), ["Manque de cartons"])
    }

    func testLostProductionIsAttributedByCause() {
        var journal = Journal(setup: setup)
        let trash = setup.customActions.first { $0.name == Defaults.trashActionName }!
        _ = journal.startShift(at: TestClock.at(5, 0))
        // 9:00-9:20 panne Jivaro, prod stoppée 9:02-9:22 (2 min de redémarrage comptées pour la Jivaro).
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 0), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 2), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 20), autoShift: true, autoResume: false)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 22), autoShift: true)
        // 10:00-10:06 arrêt pendant qu'on vide les poubelles.
        _ = journal.toggleProductionStop(at: TestClock.at(10, 0), autoShift: true)
        _ = journal.log(.custom, actionID: trash.id, at: TestClock.at(10, 1), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(10, 6), autoShift: true)
        // 11:00-11:04 arrêt sans rien de noté, cause choisie.
        let other = journal.toggleProductionStop(at: TestClock.at(11, 0), autoShift: true)
        journal.setReason("Manque de cartons", for: other.entry!.id)
        _ = journal.toggleProductionStop(at: TestClock.at(11, 4), autoShift: true)
        // Une panne qui n'arrête pas la prod.
        _ = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(12, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(12, 10), autoShift: true)
        _ = journal.endShift(at: TestClock.at(13, 0), closeBreakdowns: true)

        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(14, 0), calendar: calendar)
        XCTAssertEqual(report.stopCount, 3)
        XCTAssertEqual(report.stopDuration, 30 * 60)
        XCTAssertEqual(report.productionAvailability!, 1 - 1800.0 / (8 * 3600), accuracy: 0.0001)
        XCTAssertEqual(report.stats(for: jivaro.id)?.productionLost, 20 * 60)
        XCTAssertEqual(report.stats(for: jivaro.id)?.productionStops, 1)
        XCTAssertEqual(report.stats(for: c56.id)?.productionLost, 0)
        XCTAssertEqual(report.breakdownsStoppingProd, 1)
        XCTAssertEqual(report.breakdownCount, 2)
        let causes = Dictionary(uniqueKeysWithValues: report.stopCauses.map { ($0.cause, $0.duration) })
        XCTAssertEqual(causes["Panne · Jivaro"], 20 * 60)
        XCTAssertEqual(causes[Defaults.trashActionName], 6 * 60)
        XCTAssertEqual(causes["Manque de cartons"], 4 * 60)
        XCTAssertEqual(report.stopCauses.first?.cause, "Panne · Jivaro")

        XCTAssertTrue(Insights.day(report).first?.hasPrefix("Prod stoppée 30") ?? false)
        let text = ShiftReport.text(report, calendar: calendar, now: TestClock.at(14, 0))
        XCTAssertTrue(text.contains("Prod stoppée : 3 fois · 30"))
        let csv = CSVExport.make(entries: journal.entries, setup: setup, calendar: calendar, now: TestClock.at(14, 0))
        XCTAssertTrue(csv.contains(";Arrêt de prod;;;panne Jivaro;"))

        let period = journal.periodReport(lastDays: 7, now: TestClock.at(14, 0), calendar: calendar)
        XCTAssertEqual(period.stopDuration, 30 * 60)
        XCTAssertEqual(period.stopCauses.first?.cause, "Panne · Jivaro")
        XCTAssertEqual(period.machines.first { $0.machine.id == jivaro.id }?.productionLost, 20 * 60)
    }

    func testSimultaneousBreakdownsShareTheStopTime() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(9, 0), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 0, 30), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(9, 10, 30), autoShift: true)
        _ = journal.toggleBreakdown(machineID: c56.id, at: TestClock.at(9, 10, 30), autoShift: true)
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(10, 0), calendar: calendar)
        XCTAssertEqual(report.stopDuration, 10 * 60)
        XCTAssertEqual(report.stats(for: jivaro.id)?.productionLost ?? 0, 5 * 60, accuracy: 0.001)
        XCTAssertEqual(report.stats(for: c56.id)?.productionLost ?? 0, 5 * 60, accuracy: 0.001)
    }

    func testDemoDataHasLinkedStops() {
        let entries = DemoData.make(setup: setup, days: 14, now: TestClock.at(12, 0), calendar: calendar)
        let stops = entries.filter { $0.kind == .stop }
        XCTAssertFalse(stops.isEmpty)
        let journal = Journal(setup: setup, entries: entries)
        let period = journal.periodReport(lastDays: 14, now: TestClock.at(12, 0), calendar: calendar)
        XCTAssertGreaterThan(period.stopDuration, 0)
        XCTAssertGreaterThan(period.breakdownsStoppingProd, 0)
        XCTAssertFalse(period.stopCauses.isEmpty)
    }
}

final class CleaningTests: XCTestCase {
    private let calendar = TestClock.calendar
    private var setup = Defaults.setup()
    private var jivaro: Machine { setup.machines[2] }

    func testCleaningStopsTheMachineAndCountsInAvailability() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        let start = journal.toggleCleaning(machineID: jivaro.id, at: TestClock.at(11, 0), autoShift: true)
        XCTAssertEqual(start.change, .started)
        XCTAssertNotNil(journal.openCleaning(machineID: jivaro.id))
        let end = journal.toggleCleaning(machineID: jivaro.id, at: TestClock.at(11, 15), autoShift: true)
        XCTAssertEqual(end.change, .ended)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(12, 0), autoShift: true)
        _ = journal.toggleBreakdown(machineID: jivaro.id, at: TestClock.at(12, 5), autoShift: true)
        _ = journal.endShift(at: TestClock.at(13, 0), closeBreakdowns: true)

        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(14, 0), calendar: calendar)
        let stats = report.stats(for: jivaro.id)!
        XCTAssertEqual(stats.cleaningTime, 15 * 60)
        XCTAssertEqual(stats.downtime, 5 * 60, "le nettoyage n'est pas une panne")
        XCTAssertEqual(stats.breakdowns.count, 1)
        XCTAssertEqual(stats.availability!, 1 - 1200.0 / (8 * 3600), accuracy: 0.0001)
        XCTAssertEqual(report.cleaningCount, 1)
        XCTAssertEqual(report.totalStoppedTime, 20 * 60)
        XCTAssertTrue(Insights.day(report).contains { $0.hasPrefix("Nettoyage : 15") })
        XCTAssertTrue(ShiftReport.text(report, calendar: calendar, now: TestClock.at(14, 0)).contains("Nettoyages : Jivaro 15"))
    }

    func testCleaningIsLinkedToProductionStopAndResumesIt() {
        var journal = Journal(setup: setup)
        _ = journal.startShift(at: TestClock.at(5, 0))
        _ = journal.toggleCleaning(machineID: jivaro.id, at: TestClock.at(9, 0), autoShift: true)
        _ = journal.toggleProductionStop(at: TestClock.at(9, 0, 30), autoShift: true)
        XCTAssertEqual(journal.openStop?.linkedIDs?.count, 1)
        let done = journal.toggleCleaning(machineID: jivaro.id, at: TestClock.at(9, 10, 30), autoShift: true)
        XCTAssertEqual(done.closed.map(\.kind), [.stop], "fin du nettoyage : prod relancée")
        let report = journal.dayReport(TestClock.at(0, 0), now: TestClock.at(10, 0), calendar: calendar)
        XCTAssertEqual(report.stopCauses.first?.cause, "Nettoyage · Jivaro")
        XCTAssertEqual(report.stopCauses.first?.duration, 10 * 60)
        XCTAssertEqual(report.breakdownsStoppingProd, 0)
    }

    func testEndOfShiftClosesCleaning() {
        var journal = Journal(setup: setup)
        _ = journal.toggleCleaning(machineID: jivaro.id, at: TestClock.at(12, 40), autoShift: true)
        _ = journal.endShift(at: TestClock.at(13, 0), closeBreakdowns: false)
        XCTAssertTrue(journal.openCleanings.isEmpty)
    }

    func testDefaultsHaveBinsButNoGlobalCleaningButton() {
        let names = Defaults.setup().customActions.map(\.name)
        XCTAssertTrue(names.contains(Defaults.trashActionName))
        XCTAssertFalse(names.contains("Nettoyage"))
        XCTAssertTrue(Defaults.setup().machines.allSatisfy(\.showsCleaning))
    }
}
