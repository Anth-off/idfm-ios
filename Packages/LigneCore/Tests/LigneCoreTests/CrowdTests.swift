import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// Horaires corrigés par les véhicules que des voyageurs à bord ont recalés (GPS).
final class CrowdTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_796_112_000)
    private let rerA = LineInfo(id: "line:IDFM:C01742", code: "A", mode: .rer, modeName: "RER", colorHex: "E2231A", textColorHex: "FFFFFF", direction: "Marne-la-Vallée")
    private let bus = LineInfo(id: "line:IDFM:C01100", code: "38", mode: .bus, modeName: "Bus", colorHex: "8A93A3", textColorHex: "FFFFFF", direction: "Porte d'Orléans")

    /// Le bus 38 recalé : 3 min de retard, attendu à l'arrêt Q:22084 à t0 + 5 min, annoncé à t0 + 2 min.
    private var lateBus: ObservedVehicle {
        ObservedVehicle(id: "B1", line: "C01100", dest: "Porte d'Orléans", trip: nil,
                        observed: .init(at: Int(t0.timeIntervalSince1970) - 20, shift: 180),
                        calls: [
                            .init(key: "Q:22084", name: "Luxembourg", at: Int(t0.timeIntervalSince1970) + 300, was: Int(t0.timeIntervalSince1970) + 120),
                            .init(key: "Q:22090", name: "Port-Royal", at: Int(t0.timeIntervalSince1970) + 420, was: Int(t0.timeIntervalSince1970) + 240),
                        ])
    }

    func testIdentifiersOfLinesAndStops() {
        XCTAssertEqual(CrowdCorrection.lineCode("line:IDFM:C01742"), "C01742")
        XCTAssertEqual(CrowdCorrection.lineCode("STIF:Line::C01742:"), "C01742")
        XCTAssertNil(CrowdCorrection.lineCode("RER A"))
        XCTAssertEqual(CrowdCorrection.stopKey("stop_point:IDFM:22084"), "Q:22084")
        XCTAssertEqual(CrowdCorrection.stopKey("STIF:StopPoint:Q:22084:"), "Q:22084")
        XCTAssertEqual(CrowdCorrection.stopKey("stop_point:IDFM:monomodalStopPlace:45739"), "SP:45739")
        XCTAssertEqual(CrowdCorrection.stopKey("STIF:StopArea:SP:45739:"), "SP:45739")
        XCTAssertNil(CrowdCorrection.stopKey(nil))
    }

    func testDeparturesOfAnObservedVehicleAreCorrected() {
        let departures = [
            Departure(time: t0.addingTimeInterval(120), baseTime: nil, direction: "Porte d'Orléans", line: bus, stopPointID: "stop_point:IDFM:22084", isRealtime: true),
            Departure(time: t0.addingTimeInterval(360), baseTime: nil, direction: "Porte d'Orléans", line: bus, stopPointID: "stop_point:IDFM:22084", isRealtime: true),
        ]
        let corrected = CrowdCorrection.apply([lateBus], to: departures)
        XCTAssertEqual(corrected.count, 2)
        // Le bus annoncé dans 2 min passe en fait dans 5 min, après… rien : il reste premier, l'autre est à 6 min.
        XCTAssertEqual(corrected[0].time, t0.addingTimeInterval(300))
        XCTAssertNotNil(corrected[0].observedAt, "position réelle")
        XCTAssertEqual(corrected[1].time, t0.addingTimeInterval(360), "le bus suivant n'est pas ce véhicule")
        XCTAssertNil(corrected[1].observedAt)
    }

    func testCrowdingReachesThoseWaitingForTheVehicle() {
        // Pas de GPS (métro, souterrain) : l'heure ne bouge pas, mais l'affluence signalée suit le passage.
        let crowded = ObservedVehicle(id: "M1", line: "C01100", dest: "X", trip: nil, observed: nil,
                                      crowd: .init(level: 3, at: Int(t0.timeIntervalSince1970)),
                                      calls: [.init(key: "Q:22084", name: "Luxembourg", at: Int(t0.timeIntervalSince1970) + 120, was: Int(t0.timeIntervalSince1970) + 120)])
        let departure = Departure(time: t0.addingTimeInterval(130), baseTime: nil, direction: "", line: bus, stopPointID: "stop_point:IDFM:22084", isRealtime: true)
        let corrected = CrowdCorrection.apply([crowded], to: [departure])[0]
        XCTAssertEqual(corrected.crowding, .full)
        XCTAssertEqual(corrected.time, departure.time, "heure inchangée")
        XCTAssertNil(corrected.observedAt)
        // Le signalement : ligne, arrêt de descente, heure d'arrivée prévue.
        let stops = [
            StopTime(id: "stop_point:IDFM:22084", name: "Luxembourg", coordinate: nil, arrival: t0, departure: t0),
            StopTime(id: "stop_point:IDFM:monomodalStopPlace:45739", name: "Châtelet", coordinate: nil, arrival: t0.addingTimeInterval(400), departure: t0.addingTimeInterval(400)),
        ]
        let ride = Leg(id: "r", kind: .transit, departure: t0, arrival: t0.addingTimeInterval(400), from: nil, to: nil, line: bus, stops: stops)
        let report = CrowdingReport.make(leg: ride, level: .standing, ride: nil)
        XCTAssertEqual(report, CrowdingReport(ride: nil, line: "C01100", stop: "SP:45739", at: Int(t0.timeIntervalSince1970) + 400, level: .standing, trip: nil))
        XCTAssertNil(CrowdingReport.make(leg: Leg(id: "w", kind: .walk, departure: t0, arrival: t0, from: nil, to: nil), level: .full, ride: nil))
    }

    func testOnlyTheMatchingPassageIsCorrected() {
        // Annoncé à 5 min de l'heure que le serveur a corrigée : ce n'est pas le même passage.
        let far = Departure(time: t0.addingTimeInterval(420), baseTime: nil, direction: "", line: bus, stopPointID: "stop_point:IDFM:22084", isRealtime: true)
        XCTAssertNil(CrowdCorrection.apply([lateBus], to: [far])[0].observedAt)
        // Autre arrêt, autre ligne : rien.
        let elsewhere = Departure(time: t0.addingTimeInterval(120), baseTime: nil, direction: "", line: bus, stopPointID: "stop_point:IDFM:99999", isRealtime: true)
        XCTAssertNil(CrowdCorrection.apply([lateBus], to: [elsewhere])[0].observedAt)
        let otherLine = Departure(time: t0.addingTimeInterval(120), baseTime: nil, direction: "", line: rerA, stopPointID: "stop_point:IDFM:22084", isRealtime: true)
        XCTAssertNil(CrowdCorrection.apply([lateBus], to: [otherLine])[0].observedAt)
    }

    func testTrainNumberDecidesForTrains() {
        let train = ObservedVehicle(id: "R1", line: "C01742", dest: "Marne-la-Vallée", trip: "QIKI12",
                                    observed: .init(at: Int(t0.timeIntervalSince1970), shift: 240),
                                    calls: [.init(key: "SP:45739", name: "Châtelet", at: Int(t0.timeIntervalSince1970) + 600, was: Int(t0.timeIntervalSince1970) + 360)])
        var mine = Departure(time: t0.addingTimeInterval(360), baseTime: nil, direction: "", line: rerA, stopPointID: "stop_point:IDFM:monomodalStopPlace:45739", isRealtime: true)
        mine.tripName = "qiki12"
        XCTAssertEqual(CrowdCorrection.apply([train], to: [mine])[0].time, t0.addingTimeInterval(600))
        mine.tripName = "ZEMA34"
        XCTAssertEqual(CrowdCorrection.apply([train], to: [mine])[0].time, t0.addingTimeInterval(360), "autre train")
    }

    func testJourneyLegFollowsTheObservedVehicle() {
        let stops = [
            StopTime(id: "stop_point:IDFM:22084", name: "Luxembourg", coordinate: nil, arrival: t0.addingTimeInterval(120), departure: t0.addingTimeInterval(120)),
            StopTime(id: "stop_point:IDFM:22090", name: "Port-Royal", coordinate: nil, arrival: t0.addingTimeInterval(240), departure: t0.addingTimeInterval(240)),
        ]
        let walk = Leg(id: "w", kind: .walk, departure: t0, arrival: t0.addingTimeInterval(100), from: nil, to: nil)
        let ride = Leg(id: "b", kind: .transit, departure: t0.addingTimeInterval(120), arrival: t0.addingTimeInterval(240), from: nil, to: nil, line: bus, stops: stops)
        let after = Leg(id: "w2", kind: .walk, departure: t0.addingTimeInterval(240), arrival: t0.addingTimeInterval(300), from: nil, to: nil)
        let journey = Journey(id: "j", departure: t0, arrival: t0.addingTimeInterval(300), transfers: 0, walkingDuration: 160, fareCents: nil, status: nil, legs: [walk, ride, after])
        let corrected = CrowdCorrection.apply([lateBus], to: [journey])[0]
        XCTAssertEqual(corrected.legs[1].departure, t0.addingTimeInterval(300), "départ à l'heure corrigée")
        XCTAssertEqual(corrected.legs[1].arrival, t0.addingTimeInterval(420), "arrivée à l'heure corrigée")
        XCTAssertNotNil(corrected.legs[1].observedAt)
        XCTAssertTrue(corrected.legs[1].isRealtime)
        XCTAssertEqual(corrected.arrival, t0.addingTimeInterval(480), "la marche finale suit")
        XCTAssertEqual(corrected.legs[0].departure, t0, "la marche d'avant ne bouge pas")
        XCTAssertEqual(CrowdCorrection.lines(of: [journey]), ["C01100"])
    }

    func testRecorderSendsGPSPositionsOfTheRideOnly() {
        var recorder = CrowdRecorder()
        let ride = Leg(id: "b", kind: .transit, departure: t0, arrival: t0.addingTimeInterval(600), from: nil, to: nil, line: bus)
        let walk = Leg(id: "w", kind: .walk, departure: t0, arrival: t0.addingTimeInterval(60), from: nil, to: nil)
        func fix(_ seconds: TimeInterval, accuracy: Double = 10) -> (coordinate: Coordinate, accuracy: Double, at: Date) {
            (Coordinate(latitude: 48.85, longitude: 2.34 + seconds * 1e-5), accuracy, t0.addingTimeInterval(seconds))
        }
        XCTAssertNil(recorder.record(leg: walk, fix: fix(0), hasGPS: true, now: t0), "à pied : rien")
        var sent: [CrowdProbe] = []
        for second in stride(from: 0.0, through: 65, by: 1) {
            // Une position imprécise (Wi-Fi) ou sans vrai GPS ne compte pas.
            let probe = recorder.record(leg: ride, fix: fix(second, accuracy: second == 7 ? 300 : 10), hasGPS: second != 8,
                                        now: t0.addingTimeInterval(second))
            if let probe { sent.append(probe) }
        }
        XCTAssertEqual(sent.count, 3, "un lot toutes les 20 s")
        XCTAssertEqual(sent[0].line, "C01100")
        XCTAssertEqual(sent[0].dest, "Porte d'Orléans")
        XCTAssertEqual(sent[0].points.map(\.t).map { $0 - t0.timeIntervalSince1970 }, [0, 5, 10], "une position toutes les 5 s, envoyées dès 10 s de route")
        XCTAssertEqual(sent[1].points.first?.t, sent[0].points.last?.t, "le lot suivant part de la dernière position")
        XCTAssertEqual(Set(sent.map(\.ride)).count, 1, "même section, même identifiant")
        let other = Leg(id: "b2", kind: .transit, departure: t0, arrival: t0.addingTimeInterval(600), from: nil, to: nil, line: bus)
        _ = recorder.record(leg: other, fix: fix(70), hasGPS: true, now: t0.addingTimeInterval(70))
        XCTAssertNotEqual(recorder.ride, sent[0].ride, "nouvelle section, nouvel identifiant")
        // Sous terre (plus de GPS) : rien de nouveau, rien n'est envoyé.
        var underground = CrowdRecorder()
        XCTAssertNil(underground.record(leg: ride, fix: nil, hasGPS: false, now: t0))
        XCTAssertNil(underground.record(leg: ride, fix: nil, hasGPS: false, now: t0.addingTimeInterval(40)))
    }

    func testCorrectedServiceAsksOnlyForTheLinesItShows() async throws {
        let now = Date()
        var asked: [String] = []
        StubURLProtocol.handler = { request in
            asked.append(request.url?.query ?? "")
            let json = """
            {"at":1,"vehicles":[{"id":"B1","line":"C01100","dest":"X","trip":null,"observed":{"at":\(Int(now.timeIntervalSince1970)),"shift":180},
              "calls":[{"key":"Q:22084","name":"Luxembourg","at":\(Int(now.timeIntervalSince1970) + 300),"was":\(Int(now.timeIntervalSince1970) + 120)}]}]}
            """
            return (200, Data(json.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = CrowdClient(baseURL: URL(string: "https://serveur.example")!, token: nil, session: URLSession(configuration: config))
        let base = FixedDepartures(departures: [
            Departure(time: now.addingTimeInterval(120), baseTime: nil, direction: "", line: bus, stopPointID: "stop_point:IDFM:22084", isRealtime: true),
        ])
        let service = CrowdCorrectedService(base: base, client: client)
        let first = try await service.departures(stopPointID: "stop_point:IDFM:22084", lineID: nil, count: 4)
        XCTAssertEqual(first[0].time.timeIntervalSince1970, (now.timeIntervalSince1970 + 300).rounded(.down), accuracy: 1)
        _ = try await service.departures(stopPointID: "stop_point:IDFM:22084", lineID: nil, count: 4)
        XCTAssertEqual(asked, ["lines=C01100"], "une seule demande en 15 s, pour la seule ligne affichée")
    }

    func testUsualDelayIsShownOnTheJourney() async throws {
        let stops = [
            StopTime(id: "stop_point:IDFM:monomodalStopPlace:45739", name: "Châtelet", coordinate: nil, arrival: t0, departure: t0, baseDeparture: t0),
            StopTime(id: "stop_point:IDFM:2", name: "Gare de Lyon", coordinate: nil, arrival: t0.addingTimeInterval(300), departure: t0.addingTimeInterval(300)),
        ]
        let ride = Leg(id: "r", kind: .transit, departure: t0, arrival: t0.addingTimeInterval(300), from: nil, to: nil, line: rerA, stops: stops)
        let key = try XCTUnwrap(Reliability.key(for: ride))
        XCTAssertEqual(key, "C01742|SP:45739@\(Int(t0.timeIntervalSince1970))")
        var asked: String?
        StubURLProtocol.handler = { request in
            if request.url?.path == "/v1/reliability" {
                asked = request.url?.query
                return (200, Data(#"{"results":{"\#(key)":{"n":40,"delay":240,"late":0.23}}}"#.utf8))
            }
            return (200, Data(#"{"at":1,"vehicles":[]}"#.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = CrowdClient(baseURL: URL(string: "https://serveur.example")!, token: nil, session: URLSession(configuration: config))
        let journey = Journey(id: "j", departure: t0, arrival: t0.addingTimeInterval(300), transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [ride])
        let service = CrowdCorrectedService(base: FixedJourneys(journeys: [journey]), client: client)
        let place = Place(id: "p", name: "Ici", kind: .address, coordinate: nil)
        let result = try await service.journeys(JourneyRequest(from: place, to: place))
        let reliability = try XCTUnwrap(result[0].legs[0].reliability)
        XCTAssertTrue(reliability.isOftenLate)
        XCTAssertEqual(reliability.label, "D'habitude 4 min de retard à cette heure (23 % de retards de 5 min ou plus)")
        XCTAssertNotNil(asked)
        let step = try XCTUnwrap(RouteSteps.make(result[0]).first { $0.kind == .ride })
        XCTAssertTrue(step.details.contains(reliability.label), "dans le détail de l'itinéraire")
        XCTAssertEqual(Reliability(n: 30, delay: 20, late: 0.02).label, "D'habitude à l'heure à cette heure-ci")
        XCTAssertTrue(Reliability(n: 30, delay: 20, late: 0.02).isDependable)
    }

    func testClientSendsPositionsAndReadsObservedVehicles() async throws {
        var requests: [URLRequest] = []
        StubURLProtocol.handler = { request in
            requests.append(request)
            if request.url?.path == "/v1/observed" {
                return (200, Data("""
                {"at":1,"vehicles":[{"id":"B1","line":"C01100","dest":"X","trip":null,"observed":{"at":1,"shift":180},
                  "calls":[{"key":"Q:22084","name":"Luxembourg","at":300,"was":120}]},{"id":"illisible"}]}
                """.utf8))
            }
            return (202, Data(#"{"accepted":2}"#.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = CrowdClient(baseURL: URL(string: "https://serveur.example")!, token: "jeton", session: URLSession(configuration: config))
        let probe = CrowdProbe(ride: "abcdef12-3456", line: "C01100", trip: nil, dest: "Porte d'Orléans",
                               points: [.init(t: 1, lat: 48.85, lon: 2.34, acc: 8)])
        try await client.send(probe)
        let observed = try await client.observed(lines: ["C01100", "C01742"])
        XCTAssertEqual(observed.map(\.id), ["B1"], "le véhicule illisible est ignoré")
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "POST")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-Ligne-Token"), "jeton")
        XCTAssertTrue(requests[1].url?.absoluteString.contains("lines=C01100,C01742") == true)
    }
}

/// Un service qui donne toujours les mêmes itinéraires.
private struct FixedJourneys: TransitService {
    let journeys: [Journey]
    var isDemo: Bool { false }
    func places(matching query: String, near: Coordinate?) async throws -> [Place] { [] }
    func journeys(_ request: JourneyRequest) async throws -> [Journey] { journeys }
    func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure] { [] }
    func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] { [] }
    func platformHints(stopPointID: String) async throws -> [Departure] { [] }
    func lineStatuses() async throws -> [LineStatus] { [] }
}

/// Un service qui donne toujours les mêmes passages.
private struct FixedDepartures: TransitService {
    let departures: [Departure]
    var isDemo: Bool { false }
    func places(matching query: String, near: Coordinate?) async throws -> [Place] { [] }
    func journeys(_ request: JourneyRequest) async throws -> [Journey] { [] }
    func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure] { departures }
    func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] { departures }
    func platformHints(stopPointID: String) async throws -> [Departure] { [] }
    func lineStatuses() async throws -> [LineStatus] { [] }
}
