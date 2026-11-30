import XCTest
@testable import LigneCore

/// Réponse SIRI d'exemple, construite d'après le format documenté par IDFM (pas une capture réelle).
private let siriSample = """
{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[{"MonitoredStopVisit":[
 {"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01742:"},"DestinationName":[{"value":"Saint-Germain-en-Laye"}],"JourneyNote":[{"value":"ZEMA"}],
  "MonitoredCall":{"AimedDepartureTime":"2026-11-28T08:14:39.000Z","ExpectedDepartureTime":"2026-11-28T08:16:09.000Z","DeparturePlatformName":{"value":"2"},"DestinationDisplay":[{"value":"Saint-Germain-en-Laye"}]}}},
 {"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01742:"},"DestinationName":[{"value":"Cergy-le-Haut"}],"JourneyNote":[{"value":"QIKY"}],
  "MonitoredCall":{"AimedDepartureTime":"2026-11-28T08:19:00Z","DeparturePlatformName":{"value":"-"}}}},
 {"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01742:"},"MonitoredCall":{}}}
]}]}}}
"""

final class PlatformTests: XCTestCase {
    private func decode() throws -> [Departure] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return Siri.departures(try decoder.decode(SiriEnvelope.self, from: Data(siriSample.utf8)))
    }

    func testReadsPlatformAndMissionFromSiri() throws {
        let hints = try decode()
        XCTAssertEqual(hints.count, 2, "un passage sans horaire est ignoré")
        XCTAssertEqual(hints[0].platform, "2")
        XCTAssertEqual(hints[0].mission, "ZEMA")
        XCTAssertEqual(hints[0].direction, "Saint-Germain-en-Laye")
        XCTAssertEqual(hints[0].line.id, "line:IDFM:C01742")
        XCTAssertEqual(hints[0].time.timeIntervalSince(try XCTUnwrap(hints[0].baseTime)), 90)
        XCTAssertNil(hints[1].platform, "« - » veut dire voie inconnue")
        XCTAssertEqual(Siri.monitoringRef(for: "stop_point:IDFM:473924"), "STIF:StopPoint:Q:473924:")
        XCTAssertEqual(Siri.monitoringRef(for: "stop_point:IDFM:monomodalStopPlace:45873"), "STIF:StopArea:SP:45873:",
                       "gare RER : sa zone d'arrêt")
        XCTAssertNil(Siri.monitoringRef(for: "stop_point:IDFM:autre:45873"))
        XCTAssertEqual(Siri.lineRef(for: "line:IDFM:C01742"), "STIF:Line::C01742:")
    }

    func testBoardingInfoUsesThePlatformOfThePlannedTrainOnly() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        var rer = journey.legs[4]
        XCTAssertEqual(rer.line?.headsign, "ZEMA")
        let base = try XCTUnwrap(rer.boardingStop?.baseDeparture)
        let line = try XCTUnwrap(rer.line)
        let hint = Departure(time: base.addingTimeInterval(60), baseTime: base, direction: "Saint-Germain-en-Laye", line: line,
                             stopPointID: nil, isRealtime: true, platform: "2", mission: "ZEMA")
        let other = Departure(time: base.addingTimeInterval(600), baseTime: base.addingTimeInterval(600), direction: "Poissy", line: line,
                              stopPointID: nil, isRealtime: true, platform: "1")

        let info = try XCTUnwrap(BoardingInfo.make(leg: rer, realtime: [other, hint]))
        XCTAssertEqual(info.title, "Voie 2")
        XCTAssertEqual(info.detail, "direction Saint-Germain-en-Laye · mission ZEMA")

        let unknown = try XCTUnwrap(BoardingInfo.make(leg: rer, realtime: [other]))
        XCTAssertEqual(unknown.title, "Quai direction Saint-Germain-en-Laye", "pas de voie si elle n'est pas celle de notre train")
        XCTAssertEqual(unknown.detail, "mission ZEMA")

        let metro = try XCTUnwrap(BoardingInfo.make(leg: journey.legs[1], realtime: []))
        XCTAssertEqual(metro.title, "Quai direction Pont de Sèvres")
        XCTAssertNil(metro.mission, "le terminus d'un métro n'est pas un code de mission")

        rer.line?.headsign = nil
        let navitia = Departure(time: base, baseTime: base, direction: "x", line: line, stopPointID: nil, isRealtime: true)
        let enriched = Platforms.enrich([navitia], with: [hint, other])
        XCTAssertEqual(enriched.first?.platform, "2")
        XCTAssertEqual(enriched.first?.mission, "ZEMA")
    }
}
