import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// « Prochains passages » au format des réponses réelles relevées par la sonde PRIM (scripts/sonde_prim.py) :
/// les lignes RATP n'y donnent que l'heure estimée, avec une destination abrégée à l'affichage.
private let ratpSample = """
{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[{"MonitoredStopVisit":[
 {"MonitoringRef":{"value":"STIF:StopPoint:Q:22101:"},"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01371:"},
  "DirectionName":[{"value":"Château de Vincennes"}],"DestinationName":[{"value":"Château de Vincennes"}],
  "MonitoredCall":{"ExpectedArrivalTime":"2026-11-30T08:04:30.000Z","ExpectedDepartureTime":"2026-11-30T08:05:00.000Z",
   "DestinationDisplay":[{"value":"Chat.vincennes"}],"DepartureStatus":"onTime"}}},
 {"MonitoringRef":{"value":"STIF:StopPoint:Q:22101:"},"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01371:"},
  "DestinationName":[{"value":"Château de Vincennes"}],
  "MonitoredCall":{"ExpectedArrivalTime":"2026-11-30T08:01:10.000Z","ExpectedDepartureTime":"2026-11-30T08:01:40.000Z",
   "DestinationDisplay":[{"value":"Chat.vincennes"}]}}},
 {"MonitoringRef":{"value":"STIF:StopPoint:Q:22101:"},"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01390:"},
  "DestinationName":[{"value":"Porte de Versailles"}],
  "MonitoredCall":{"ExpectedDepartureTime":"2026-11-30T08:02:00.000Z"}}}
]}]}}}
"""

/// Bus de banlieue : heure prévue donnée, destination tronquée à 16 caractères, sens « A » ou « R ».
private let suburbanSample = """
{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[{"MonitoredStopVisit":[
 {"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01422:"},"DirectionName":[{"value":"R"}],
  "DestinationName":[{"value":"Gare de Saint-Ge"}],
  "MonitoredCall":{"AimedDepartureTime":"2026-11-30T01:30:00.000Z","ExpectedDepartureTime":"2026-11-30T01:31:00.000Z",
   "DestinationDisplay":[{"value":"Gare de Saint-Germain"}]}}}
]}]}}}
"""

private let metro1 = LineInfo(id: "line:IDFM:C01371", code: "1", mode: .metro, modeName: "Métro", colorHex: "FFCD00",
                              textColorHex: "000000", direction: "Château de Vincennes (Vincennes)")

final class SiriPassagesTests: XCTestCase {
    private func envelope(_ text: String) throws -> SiriEnvelope {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SiriEnvelope.self, from: Data(text.utf8))
    }

    func testMetroArrivalsWithoutPlannedTimes() throws {
        let passages = Siri.passages(try envelope(ratpSample), line: metro1, arrivals: true)
        XCTAssertEqual(passages.count, 2, "seulement la ligne 1")
        XCTAssertLessThan(passages[0].time, passages[1].time, "dans l'ordre")
        XCTAssertNil(passages[0].baseTime, "RATP : pas d'heure prévue")
        XCTAssertTrue(passages[0].isRealtime)
        XCTAssertEqual(passages[0].direction, "Château de Vincennes", "le nom complet, pas l'abréviation")
        XCTAssertEqual(passages[0].line.headsign, "Chat.vincennes")
        XCTAssertEqual(passages[0].line.code, "1", "la ligne du trajet, avec ses couleurs")
        XCTAssertEqual(passages[0].stopPointID, "stop_point:IDFM:22101")
        XCTAssertEqual(passages[1].time, ISO8601DateFormatter().date(from: "2026-11-30T08:04:30Z"), "heure d'arrivée")

        // L'app reconnaît notre rame comme avant : la plus proche de l'estimation, dans notre sens.
        let estimate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-30T08:04:00Z"))
        let ours = Realtime.nearestPassage(to: estimate, line: metro1, in: passages)
        XCTAssertEqual(ours?.time, passages[1].time)
        let departures = Siri.passages(try envelope(ratpSample), line: metro1, arrivals: false)
        XCTAssertEqual(departures[0].time, ISO8601DateFormatter().date(from: "2026-11-30T08:01:40Z"), "heure de départ")
    }

    func testTruncatedDestinationAndGenericDirection() throws {
        let line = LineInfo(id: "line:IDFM:C01422", code: "N153", mode: .bus, modeName: "Noctilien", colorHex: "000000",
                            textColorHex: "FFFFFF", direction: "Saint-Germain-en-Laye RER (Saint-Germain-en-Laye)")
        let passage = try XCTUnwrap(Siri.passages(try envelope(suburbanSample), line: line, arrivals: false).first)
        XCTAssertEqual(passage.direction, "Gare de Saint-Germain", "la version la plus longue, non tronquée")
        XCTAssertEqual(passage.line.headsign, "Gare de Saint-Ge")
        XCTAssertEqual(passage.time.timeIntervalSince(try XCTUnwrap(passage.baseTime)), 60)
    }
}

final class LivePassagesClientTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.handler = nil
    }

    private func client() -> PrimClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return PrimClient(baseURL: URL(string: "https://relais.example")!, token: "jeton", session: URLSession(configuration: config))
    }

    func testMetroUsesNextDeparturesApi() async throws {
        var paths: [String] = []
        StubURLProtocol.handler = { request in
            paths.append(request.url?.absoluteString ?? "")
            return (200, Data(ratpSample.utf8))
        }
        let passages = try await client().passages(stopPointID: "stop_point:IDFM:22101", line: metro1, arrivals: true, count: 1)
        XCTAssertEqual(passages.count, 1)
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].contains("/stop-monitoring?MonitoringRef=STIF:StopPoint:Q:22101:"), paths[0])
    }

    func testCalculatorWhenNothingIsAnnounced() async throws {
        var paths: [String] = []
        StubURLProtocol.handler = { request in
            let url = request.url?.absoluteString ?? ""
            paths.append(url)
            return (200, Data((url.contains("stop-monitoring") ? #"{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[{}]}}}"# : #"{"arrivals":[]}"#).utf8))
        }
        _ = try await client().passages(stopPointID: "stop_point:IDFM:22101", line: metro1, arrivals: true, count: 4)
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths[1].contains("/v2/navitia/stop_points/stop_point:IDFM:22101/lines/line:IDFM:C01371/arrivals"), paths[1])
    }

    func testRerUsesNextDeparturesWithTheStationAndLine() async throws {
        var paths: [String] = []
        StubURLProtocol.handler = { request in
            paths.append(request.url?.absoluteString ?? "")
            return (200, Data(rerSample.utf8))
        }
        let passages = try await client().passages(stopPointID: "stop_point:IDFM:monomodalStopPlace:470549", line: rerA,
                                                    arrivals: false, count: 1)
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].contains("MonitoringRef=STIF:StopArea:SP:470549:"), paths[0])
        XCTAssertTrue(paths[0].contains("LineRef=STIF:Line::C01742:"), paths[0])
        XCTAssertEqual(passages.map(\.tripName), ["QIKY12", "NEGE44"], "toute la liste (dans l'ordre), pour retrouver notre rame à son numéro")
    }

    func testBusStaysOnTheCalculator() async throws {
        var paths: [String] = []
        StubURLProtocol.handler = { request in
            paths.append(request.url?.absoluteString ?? "")
            return (200, Data(#"{"departures":[]}"#.utf8))
        }
        var bus = metro1
        bus.mode = .bus
        bus.id = "line:IDFM:C01415"
        _ = try await client().passages(stopPointID: "stop_point:IDFM:426149", line: bus, arrivals: false, count: 4)
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].contains("/v2/navitia/stop_points/"), paths[0])
    }
}

/// RER A en heure de pointe, au format relevé par la sonde : heure prévue, numéro de train (comme le
/// `trip_short_name` du Calculateur), mission et voie.
private let rerSample = """
{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[{"MonitoredStopVisit":[
 {"MonitoringRef":{"value":"STIF:StopArea:SP:470549:"},"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01742:"},
  "DestinationName":[{"value":"Boissy-Saint-Léger"}],"JourneyNote":[{"value":"NEGE"}],"VehicleJourneyName":[{"value":"NEGE44"}],
  "TrainNumbers":{"TrainNumberRef":[{"value":"NEGE44"}]},
  "MonitoredCall":{"AimedDepartureTime":"2026-11-30T07:10:00.000Z","ExpectedDepartureTime":"2026-11-30T07:16:30.000Z",
   "DeparturePlatformName":{"value":"1"},"DestinationDisplay":[{"value":"Boissy-Saint-Léger"}]}}},
 {"MonitoringRef":{"value":"STIF:StopArea:SP:470549:"},"MonitoredVehicleJourney":{"LineRef":{"value":"STIF:Line::C01742:"},
  "DestinationName":[{"value":"Cergy-le-Haut"}],"JourneyNote":[{"value":"QIKY"}],"VehicleJourneyName":[],
  "TrainNumbers":{"TrainNumberRef":[{"value":"QIKY12"}]},
  "MonitoredCall":{"AimedDepartureTime":"2026-11-30T07:12:00.000Z","DeparturePlatformName":{"value":"unknown"}}}}
]}]}}}
"""

private let rerA = LineInfo(id: "line:IDFM:C01742", code: "A", mode: .rer, modeName: "RER", colorHex: "E3051C",
                            textColorHex: "FFFFFF", direction: "Boissy-Saint-Léger (Boissy-Saint-Léger)", headsign: "NEGE")

final class SiriRailTests: XCTestCase {
    private func passages() throws -> [Departure] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return Siri.passages(try decoder.decode(SiriEnvelope.self, from: Data(rerSample.utf8)), line: rerA, arrivals: false)
    }

    func testTrainNumberMissionAndPlatform() throws {
        let found = try passages()
        XCTAssertEqual(found.count, 2)
        let late = try XCTUnwrap(found.first { $0.tripName == "NEGE44" })
        XCTAssertEqual(late.mission, "NEGE")
        XCTAssertEqual(late.platform, "1")
        XCTAssertTrue(late.isRealtime)
        XCTAssertEqual(late.time.timeIntervalSince(try XCTUnwrap(late.baseTime)), 390, "6 min 30 de retard")
        let next = try XCTUnwrap(found.first { $0.tripName == "QIKY12" }, "sans nom de rame : le numéro du train")
        XCTAssertNil(next.platform, "« unknown » : voie inconnue")
        XCTAssertFalse(next.isRealtime)
        XCTAssertEqual(found.map(\.tripName), ["QIKY12", "NEGE44"], "dans l'ordre des heures")
    }

    func testOurTrainIsFoundByItsNumberEvenWhenLate() throws {
        let found = try passages()
        let base = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-30T07:10:00Z"))
        let stop = StopTime(id: "stop_point:IDFM:monomodalStopPlace:470549", name: "La Défense", coordinate: nil,
                            arrival: base, departure: base, baseDeparture: base, baseArrival: base)
        var leg = Leg(id: "rer", kind: .transit, departure: base, arrival: base.addingTimeInterval(1200),
                      from: nil, to: nil, line: rerA, stops: [stop, stop])
        leg.tripName = "NEGE44"
        XCTAssertEqual(Realtime.passage(of: leg, at: 0, arrival: false, in: found)?.tripName, "NEGE44")
        XCTAssertEqual(Realtime.delta(of: leg, at: 0, arrival: false, in: found), 390)
        // Le train d'après, même direction, ne passe jamais pour le nôtre.
        leg.tripName = "QIKY12"
        XCTAssertEqual(Realtime.passage(of: leg, at: 0, arrival: false, in: found)?.tripName, "QIKY12")
    }
}
