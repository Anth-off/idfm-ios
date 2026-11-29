import XCTest
@testable import LigneCore

final class SyncLedgerTests: XCTestCase {
    func testLocalChangesArePendingUntilSent() throws {
        var ledger = SyncLedger()
        ledger.touch(.place, "home", at: 1000)
        ledger.touch(.trip, "t1", at: 1000)
        XCTAssertEqual(ledger.pending, ["place/home", "trip/t1"])

        let out = try XCTUnwrap(ledger.outgoing("place/home", data: "{}", now: 5))
        XCTAssertEqual(out, SyncItem(kind: .place, id: "home", updatedAt: 1000, data: "{}"))
        let gone = try XCTUnwrap(ledger.outgoing("trip/t1", data: nil, now: 5))
        XCTAssertTrue(gone.deleted)
        XCTAssertNil(gone.data)

        // Modifié à nouveau pendant l'envoi : reste en attente.
        ledger.touch(.trip, "t1", at: 1000)
        ledger.sent([out, gone])
        XCTAssertEqual(ledger.pending, ["trip/t1"])
        XCTAssertEqual(ledger.versions["trip/t1"], 1001, "toujours plus récent que la version précédente")
    }

    func testMostRecentWins() {
        var ledger = SyncLedger()
        ledger.touch(.place, "home", at: 2000)
        XCTAssertFalse(ledger.accepts(SyncItem(kind: .place, id: "home", updatedAt: 1500, data: "{}")), "plus ancien : ignoré")
        XCTAssertFalse(ledger.accepts(SyncItem(kind: .place, id: "home", updatedAt: 2000, data: "{}")), "le même : ignoré")
        let newer = SyncItem(kind: .place, id: "home", updatedAt: 2500, data: "{\"a\":1}")
        XCTAssertTrue(ledger.accepts(newer))
        ledger.applied(newer)
        XCTAssertTrue(ledger.pending.isEmpty, "la version du serveur remplace la modification locale")
        XCTAssertTrue(ledger.accepts(SyncItem(kind: .favorite, id: "inconnu", updatedAt: 0, data: "{}")))
    }

    func testSettingsAreObservedWithoutBouncingBack() {
        var ledger = SyncLedger()
        ledger.observe(.setting, "pass", json: "\"navigoMonth\"", at: 100)
        XCTAssertEqual(ledger.pending, ["setting/pass"])
        ledger.sent([SyncItem(kind: .setting, id: "pass", updatedAt: 100, data: "\"navigoMonth\"")])
        ledger.observe(.setting, "pass", json: "\"navigoMonth\"", at: 200)
        XCTAssertTrue(ledger.pending.isEmpty, "inchangé : rien à envoyer")

        // Réglage changé sur un autre appareil : appliqué ici, il ne doit pas repartir.
        ledger.applied(SyncItem(kind: .setting, id: "pass", updatedAt: 300, data: "\"libertePlus\""))
        ledger.observe(.setting, "pass", json: "\"libertePlus\"", at: 400)
        XCTAssertTrue(ledger.pending.isEmpty)
    }

    func testKeysRoundTrip() {
        XCTAssertEqual(SyncLedger.split("favorite/abc/def")?.id, "abc/def")
        XCTAssertEqual(SyncLedger.split("trip/x")?.kind, .trip)
        XCTAssertNil(SyncLedger.split("inconnu/x"))
        XCTAssertNil(SyncLedger.split("sans-barre"))
    }
}

final class SyncCodingTests: XCTestCase {
    func testTripRoundTripWithISODates() throws {
        let line = LineInfo(id: "line:IDFM:C01727", code: "C", mode: .rer, modeName: "RER", colorHex: "F6C813", textColorHex: "000000", direction: "Dourdan")
        let start = Date(timeIntervalSince1970: 1_795_000_000.123)
        let trip = TripRecord(id: "t1", start: start, end: start.addingTimeInterval(1800), origin: "Austerlitz", destination: "Dourdan", lines: [line], source: .guidance)
        let json = try XCTUnwrap(SyncCoding.json(trip))
        XCTAssertTrue(json.contains("\"start\":\"2026-11-18T"), json)
        XCTAssertTrue(json.contains(".123Z"), "à la milliseconde")
        let back = try XCTUnwrap(SyncCoding.decode(TripRecord.self, from: json))
        XCTAssertEqual(back.id, trip.id)
        XCTAssertEqual(back.start.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(back.lines, [line])
    }

    func testValidationIDIsStableAtTheMillisecond() {
        let validation = NavigoValidation(date: Date(timeIntervalSince1970: 1_795_000_000.1234))
        XCTAssertEqual(SyncCoding.validationID(validation), "1795000000123")
        let decoded = SyncCoding.decode(NavigoValidation.self, from: SyncCoding.json(validation))
        XCTAssertEqual(decoded.map(SyncCoding.validationID), "1795000000123")
    }

    func testHabitsDecodeFromServer() throws {
        let json = """
        {"tripCount":4,"validationCount":2,
         "routes":[{"origin":"Place d'Italie","destination":"Dourdan","count":3,"lastAt":"2026-11-25T07:08:00.000Z",
                    "usualDeparture":"08:10","onWeekdays":true,"averageMinutes":38}],
         "lines":[{"line":{"id":null,"code":"C","mode":"rer","modeName":"RER","colorHex":"F6C813","textColorHex":"000000","direction":"Dourdan"},"count":3},
                  {"line":{"code":"?"},"count":1}],
         "stations":[{"name":"Place d'Italie","count":2}],
         "months":[{"month":"2026-11","trips":4,"minutes":150}]}
        """
        let habits = try JSONDecoder().decode(Habits.self, from: Data(json.utf8))
        XCTAssertEqual(habits.routes.first?.usualDeparture, "08:10")
        XCTAssertEqual(habits.lines.first?.line?.code, "C")
        XCTAssertNil(habits.lines.last?.line, "ligne illisible ignorée, le reste est lu")
        XCTAssertEqual(habits.months.first?.minutes, 150)
    }
}
