import XCTest
@testable import LigneCore

final class CommunityTests: XCTestCase {
    func testReportsDecodeFromServer() throws {
        let json = """
        {"reports":[{"key":"line:IDFM:C01727|pontoise|delay","line":{"id":"line:IDFM:C01727","code":"C","mode":"rer","modeName":"RER",
        "colorHex":"F6C813","textColorHex":"000000","direction":""},"direction":"Pontoise","kind":"delay","minutes":15,"stops":["Javel"],
        "count":3,"confirmed":true,"firstAt":"2026-11-30T06:40:00.000Z","lastAt":"2026-11-30T06:45:00.000Z","mine":false,"myVote":null},
        {"key":"x","line":{"code":"N","mode":"inconnu"},"direction":null,"kind":"cancelled","minutes":null,"stops":[],"count":1,
        "confirmed":false,"firstAt":"2026-11-30T06:40:00Z","lastAt":"2026-11-30T06:41:00Z","mine":true,"myVote":null}]}
        """
        struct Body: Decodable { let reports: [CommunityReport] }
        let reports = try ServerCoding.decoder().decode(Body.self, from: Data(json.utf8)).reports
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports[0].summary, "3 voyageurs signalent un retard (~15 min)")
        XCTAssertNil(reports[1].line, "ligne illisible : le signalement reste lisible")
        XCTAssertEqual(reports[1].summary, "Un voyageur signale un train supprimé")
        XCTAssertEqual(reports[0].lastAt, ISO8601DateFormatter().date(from: "2026-11-30T06:45:00Z"))
    }

    func testReportConcernsTheRightLineAndDirection() {
        let rer = LineInfo(id: "line:IDFM:C01727", code: "C", mode: .rer, modeName: "RER", colorHex: "F6C813", textColorHex: "000000", direction: "Versailles Château (Yvelines)")
        let report = CommunityReport(key: "k", line: rer, direction: "Versailles Château", kind: .delay, minutes: 10, stops: [], count: 2,
                                     confirmed: true, firstAt: Date(), lastAt: Date())
        XCTAssertTrue(report.concerns(rer, direction: "Versailles Château (Yvelines)"))
        XCTAssertFalse(report.concerns(rer, direction: "Pontoise"), "l'autre sens n'est pas concerné")
        XCTAssertTrue(report.concerns(rer), "sens inconnu : la ligne suffit")
        var other = rer
        other.id = "line:IDFM:autre"
        XCTAssertFalse(report.concerns(other))
        XCTAssertEqual(CommunityReport.lineKey(rer), "line:IDFM:C01727")
        XCTAssertEqual(BoardingTip.purpose(next: rer), "correspondance c")
        XCTAssertEqual(BoardingTip.purpose(next: nil), "sortie")
    }

    func testVelibStationsNearAPlace() throws {
        let information = """
        {"data":{"stations":[{"station_id":1,"name":"Gare de Lyon - Diderot","lat":48.8452,"lon":2.3735,"capacity":30},
        {"station_id":2,"name":"Bercy","lat":48.8400,"lon":2.3800},{"station_id":3,"name":"Vide","lat":48.8451,"lon":2.3736}]}}
        """
        let status = """
        {"data":{"stations":[{"station_id":1,"num_bikes_available":5,"num_bikes_available_types":[{"mechanical":3},{"ebike":2}],
        "num_docks_available":20,"is_renting":1},{"station_id":2,"num_bikes_available":4,"num_docks_available":1,"is_renting":1},
        {"station_id":3,"num_bikes_available":0,"num_docks_available":12,"is_renting":1}]}}
        """
        let stations = try Velib.stations(information: Data(information.utf8), status: Data(status.utf8))
        XCTAssertEqual(stations.count, 3)
        let near = Velib.nearby(stations, to: Coordinate(latitude: 48.8449, longitude: 2.3733))
        XCTAssertEqual(near.map(\.station.name), ["Gare de Lyon - Diderot"], "Bercy trop loin, la station vide ignorée")
        XCTAssertEqual(near.first?.station.ebikes, 2)
    }

    func testLastDepartureTonight() throws {
        let journeys = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")))
        let earliest = try XCTUnwrap(journeys.map(\.departure).min())
        XCTAssertEqual(LastDeparture.latest(journeys, after: earliest)?.departure, journeys.map(\.departure).max())
        XCTAssertNil(LastDeparture.latest(journeys, after: try XCTUnwrap(journeys.map(\.departure).max()).addingTimeInterval(1)))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 22)))
        let limit = LastDeparture.nightLimit(after: evening, calendar: calendar)
        XCTAssertEqual(calendar.dateComponents([.day, .hour], from: limit), DateComponents(day: 1, hour: 3))
        let afterMidnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0, minute: 30)))
        XCTAssertEqual(calendar.dateComponents([.day, .hour], from: LastDeparture.nightLimit(after: afterMidnight, calendar: calendar)), DateComponents(day: 1, hour: 3))
    }
}
