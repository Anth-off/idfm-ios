import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

final class NavitiaDecodingTests: XCTestCase {
    func testDecodesRealJourney() throws {
        let journeys = try DemoService.decodeJourneys(Fixture.data("journeys"))
        XCTAssertFalse(journeys.isEmpty)
        let j = try XCTUnwrap(journeys.first)

        XCTAssertEqual(j.legs.count, 6)
        XCTAssertEqual(j.transfers, 1)
        XCTAssertEqual(j.fareCents, 255)
        XCTAssertEqual(j.walkingDuration, 416)
        XCTAssertEqual(j.duration, 1519)
        XCTAssertEqual(j.meaningfulLegs.count, 5, "la marche de 0 s est masquée")

        let metro = j.legs[1]
        XCTAssertEqual(metro.kind, .transit)
        XCTAssertEqual(metro.line?.code, "9")
        XCTAssertEqual(metro.line?.mode, .metro)
        XCTAssertEqual(metro.line?.colorHex, "D2D200")
        XCTAssertEqual(metro.line?.textColorHex, "000000")
        XCTAssertEqual(metro.line?.id, "line:IDFM:C01379")
        XCTAssertEqual(metro.line?.shortDirection, "Pont de Sèvres")
        XCTAssertEqual(metro.stops.count, 8)
        XCTAssertEqual(metro.boardingStop?.name, "Oberkampf")
        XCTAssertEqual(metro.alightingStop?.name, "Havre-Caumartin")
        XCTAssertGreaterThan(metro.path.count, 10)

        XCTAssertEqual(j.legs[2].kind, .transfer)
        XCTAssertEqual(j.legs[3].kind, .wait)

        let rer = j.legs[4]
        XCTAssertEqual(rer.line?.code, "A")
        XCTAssertEqual(rer.line?.mode, .rer)
        XCTAssertEqual(rer.line?.displayName, "RER A")
        XCTAssertEqual(rer.boardingStop?.name, "Auber")

        XCTAssertEqual(j.legs[5].kind, .walk)
        XCTAssertEqual(j.legs[5].instructions.count, 6)
        XCTAssertEqual(j.lines.map(\.code), ["9", "A"])
    }

    func testRerPathIsCleaned() throws {
        // PRIM renvoie ici le tracé de toute la ligne A, jusqu'à l'est de Paris.
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let rer = journey.legs[4]
        XCTAssertLessThan(rer.path.map(\.longitude).max() ?? 99, 2.335, "rien au-delà d'Auber vers l'est")
        XCTAssertEqual(rer.path.first, rer.boardingStop?.coordinate)
        XCTAssertEqual(rer.path.last, rer.alightingStop?.coordinate)
        XCTAssertLessThan(rer.path.count, 120)
        XCTAssertEqual(PathCleaner.clean(path: [], stops: []), [])
    }

    func testDecodesPlaces() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let stops = try decoder.decode(NPlacesResponse.self, from: Fixture.data("places-stop")).places!.map(NavitiaMapper.place)
        XCTAssertEqual(stops.first?.kind, .stopArea)
        XCTAssertEqual(stops.first?.name, "Oberkampf")
        XCTAssertEqual(stops.first?.navitiaValue, "stop_area:IDFM:71803")
        XCTAssertNotNil(stops.first?.coordinate)

        let addresses = try decoder.decode(NPlacesResponse.self, from: Fixture.data("places-address")).places!.map(NavitiaMapper.place)
        let address = try XCTUnwrap(addresses.first)
        XCTAssertEqual(address.kind, .address)
        XCTAssertEqual(address.label, "12 Rue Oberkampf (Paris)")
        XCTAssertEqual(address.navitiaValue, "2.368718;48.863135")
        XCTAssertTrue(addresses.contains { $0.kind == .poi })
    }

    func testDecodesDepartures() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(NDeparturesResponse.self, from: Fixture.data("departures"))
        let departures = (response.departures ?? []).compactMap(NavitiaMapper.departure)
        XCTAssertEqual(departures.count, 4)
        XCTAssertEqual(departures.first?.direction, "Pont de Sèvres")
        XCTAssertEqual(departures.first?.line.code, "9")
        XCTAssertEqual(departures.first?.line.id, "line:IDFM:C01379")
        XCTAssertEqual(departures.map(\.time), departures.map(\.time).sorted())
    }

    func testLineStatuses() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let rer = NavitiaMapper.statuses(try decoder.decode(NLinesResponse.self, from: Fixture.data("lines-rer")), mode: .rer)
        XCTAssertEqual(rer.map(\.line.code), ["A", "B", "C", "D", "E"])
        let b = try XCTUnwrap(rer.first { $0.line.code == "B" })
        XCTAssertEqual(b.level, .disrupted)
        XCTAssertEqual(b.messages.first, "RER B: Samedi 28 et dimanche 29 novembre")
        XCTAssertEqual(rer.first { $0.line.code == "A" }?.level, .normal)
        XCTAssertTrue(rer.allSatisfy { $0.line.mode == .rer })

        let metro = NavitiaMapper.statuses(try decoder.decode(NLinesResponse.self, from: Fixture.data("lines-metro")), mode: .metro)
        XCTAssertEqual(metro.count, 16)
        XCTAssertEqual(metro.first { $0.line.code == "1" }?.level, .normal, "les travaux à venir ne comptent pas")
        let ordered = LineOrdering.sorted(metro + rer).map(\.line.code)
        XCTAssertEqual(Array(ordered.prefix(5)), ["1", "2", "3", "3B", "4"])
        XCTAssertEqual(ordered.last, "E")
    }

    func testDisruptionTitleStripsHTML() {
        let disruption = NDisruption(id: "x", status: "active", severity: nil, messages: [
            NMessage(text: "<p>Trafic <b>perturbé</b>&nbsp;ce soir</p>", channel: NChannel(name: "moteur", contentType: "text/html")),
        ])
        XCTAssertEqual(NavitiaMapper.title(of: disruption), "Trafic perturbé ce soir")
        XCTAssertEqual(NavitiaMapper.level(for: "NO_SERVICE"), .blocked)
        XCTAssertEqual(NavitiaMapper.level(for: "SIGNIFICANT_DELAYS"), .disrupted)
    }
}

final class TripTrackerTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    func testBeforeDeparture() {
        let p = TripTracker.progress(for: journey, at: journey.departure.addingTimeInterval(-300))
        XCTAssertEqual(p.phase, .notStarted)
        XCTAssertEqual(p.targetName, "Oberkampf")
        XCTAssertEqual(p.nextTransitLeg?.line?.code, "9")
    }

    func testRidingBetweenStops() throws {
        let metro = journey.legs[1]
        let a = metro.stops[2], b = metro.stops[3]
        let midpoint = a.departure.addingTimeInterval(b.arrival.timeIntervalSince(a.departure) / 2)
        let p = TripTracker.progress(for: journey, at: midpoint)

        XCTAssertEqual(p.phase, .riding)
        XCTAssertEqual(p.legIndex, 1)
        XCTAssertEqual(p.stopsRemaining, 5)
        XCTAssertEqual(p.nextStop?.id, b.id)
        XCTAssertEqual(p.upcomingStops.count, 5)
        XCTAssertEqual(p.targetName, "Havre-Caumartin")
        XCTAssertEqual(p.nextLeg?.kind, .transfer)
        XCTAssertTrue(p.positionIsEstimated)

        // La position estimée est entre les deux stations.
        let position = try XCTUnwrap(p.position)
        let ca = try XCTUnwrap(a.coordinate), cb = try XCTUnwrap(b.coordinate)
        let gap = ca.distance(to: cb)
        XCTAssertLessThan(position.distance(to: ca), gap)
        XCTAssertLessThan(position.distance(to: cb), gap)
    }

    func testTransferWaitingAndArrival() {
        let transfer = journey.legs[2]
        let p1 = TripTracker.progress(for: journey, at: transfer.departure.addingTimeInterval(60))
        XCTAssertEqual(p1.phase, .transfer)
        XCTAssertEqual(p1.targetName, "Auber")
        XCTAssertEqual(p1.nextTransitLeg?.line?.code, "A")

        let wait = journey.legs[3]
        let p2 = TripTracker.progress(for: journey, at: wait.departure.addingTimeInterval(30))
        XCTAssertEqual(p2.phase, .waiting)
        XCTAssertEqual(p2.targetName, "Auber")

        let p3 = TripTracker.progress(for: journey, at: journey.arrival.addingTimeInterval(1))
        XCTAssertEqual(p3.phase, .arrived)
        XCTAssertEqual(p3.journeyFraction, 1)
    }

    func testRidingUsesGPSOnlyWhenOnTheTrack() throws {
        let metro = journey.legs[1]
        let a = metro.stops[2], b = metro.stops[3]
        let now = a.departure.addingTimeInterval(b.arrival.timeIntervalSince(a.departure) / 2)

        let onTrack = try XCTUnwrap(metro.path.dropFirst(metro.path.count / 2).first)
        let p1 = TripTracker.progress(for: journey, at: now, userLocation: onTrack)
        XCTAssertLessThan(try XCTUnwrap(p1.position).distance(to: onTrack), 1)
        XCTAssertFalse(p1.positionIsEstimated)
        XCTAssertEqual(p1.stopsRemaining, 5, "les arrêts restants viennent toujours des horaires")

        let farAway = Coordinate(latitude: 48.80, longitude: 2.20)
        let p2 = TripTracker.progress(for: journey, at: now, userLocation: farAway)
        XCTAssertNotEqual(p2.position, farAway)
        XCTAssertTrue(p2.positionIsEstimated)
    }

    func testFinalWalkUsesGPSWhenAvailable() {
        let walk = journey.legs[5]
        let here = Coordinate(latitude: 48.8921, longitude: 2.2380)
        let p = TripTracker.progress(for: journey, at: walk.departure.addingTimeInterval(20), userLocation: here)
        XCTAssertEqual(p.phase, .walking)
        XCTAssertEqual(p.position, here)
        XCTAssertFalse(p.positionIsEstimated)
        XCTAssertNotNil(p.currentInstruction)
    }

    func testProgressNeverGoesBackwards() {
        var last = -1.0
        var t = journey.departure
        while t <= journey.arrival {
            let f = TripTracker.progress(for: journey, at: t).journeyFraction
            XCTAssertGreaterThanOrEqual(f, last)
            last = f
            t += 30
        }
    }

    func testDemoClockRunsFaster() {
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = TripClock(realStart: start, tripStart: start, speed: 8)
        XCTAssertEqual(clock.now(start.addingTimeInterval(10)), start.addingTimeInterval(80))
    }
}

final class FormattingTests: XCTestCase {
    func testFrenchFormats() throws {
        XCTAssertEqual(LigneFormat.duration(2040), "34 min")
        XCTAssertEqual(LigneFormat.duration(3900), "1 h 05")
        XCTAssertEqual(LigneFormat.fare(cents: 255), "2,55 €")
        XCTAssertEqual(LigneFormat.stops(1), "1 arrêt")
        XCTAssertEqual(LigneFormat.stops(4), "4 arrêts")
        XCTAssertEqual(LigneFormat.time(try XCTUnwrap(NavitiaDate.parse("20261128T083800"))), "8:38")
        XCTAssertEqual(LigneFormat.shortName("Havre-Caumartin (Paris)"), "Havre-Caumartin")
        XCTAssertEqual(LigneFormat.transfers(1, hasTransit: true), "1 correspondance")
    }

    func testCatchability() {
        let now = Date(timeIntervalSince1970: 0)
        let line = LineInfo(id: nil, code: "A", mode: .rer, modeName: "RER", colorHex: "FF1400", textColorHex: "FFFFFF", direction: "")
        let deps = [120.0, 360, 600].map {
            Departure(time: now.addingTimeInterval($0), baseTime: nil, direction: "x", line: line, stopPointID: nil, isRealtime: true)
        }
        let result = Catchability.classify(deps, readyAt: now.addingTimeInterval(300))
        XCTAssertEqual(result, [.tooTight, .yours(marginMinutes: 1), .later])
    }

    func testPolylineInterpolation() throws {
        let path = [Coordinate(latitude: 48.85, longitude: 2.30), Coordinate(latitude: 48.85, longitude: 2.32), Coordinate(latitude: 48.86, longitude: 2.32)]
        let mid = try XCTUnwrap(PolylineMath.interpolate(path: path, from: path[0], to: path[1], fraction: 0.5))
        XCTAssertEqual(mid.latitude, 48.85, accuracy: 1e-6)
        XCTAssertEqual(mid.longitude, 2.31, accuracy: 1e-4)
        let end = try XCTUnwrap(PolylineMath.point(on: path, fraction: 1))
        XCTAssertEqual(end, path[2])
    }
}

final class PrimClientTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.handler = nil
    }

    private func client() -> PrimClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return PrimClient(baseURL: URL(string: "https://relais.example")!, token: "jeton", session: URLSession(configuration: config))
    }

    func testJourneysRequestAndDecoding() async throws {
        var seen: URLRequest?
        StubURLProtocol.handler = { request in
            seen = request
            return (200, try Fixture.data("journeys"))
        }
        let from = DemoService.oberkampf
        let to = DemoService.laDefense
        let journeys = try await client().journeys(JourneyRequest(from: from, to: to, wheelchair: true))
        XCTAssertFalse(journeys.isEmpty)

        let request = try XCTUnwrap(seen)
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(url.hasPrefix("https://relais.example/v2/navitia/journeys?"))
        XCTAssertTrue(url.contains("from=stop_area:IDFM:71803"))
        XCTAssertTrue(url.contains("to=2.238400;48.892400"))
        XCTAssertTrue(url.contains("wheelchair=true"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ligne-Token"), "jeton")
    }

    /// Recherche du voyageur : 6 solutions, puis les mêmes sans la ligne principale de la meilleure (d'autres lignes),
    /// fusionnées sans doublon. Les recalculs du guidage gardent une seule requête.
    func testVarietyAsksForOtherLines() async throws {
        let lock = NSLock()
        var urls: [String] = []
        StubURLProtocol.handler = { request in
            lock.lock(); urls.append(request.url?.absoluteString.removingPercentEncoding ?? ""); lock.unlock()
            return (200, try Fixture.data("journeys"))
        }
        let single = try await client().journeys(JourneyRequest(from: DemoService.oberkampf, to: DemoService.laDefense))
        XCTAssertEqual(urls.count, 1)
        XCTAssertTrue(urls[0].contains("count=4"))

        urls = []
        let many = try await client().journeys(JourneyRequest(from: DemoService.oberkampf, to: DemoService.laDefense, variety: true))
        XCTAssertGreaterThanOrEqual(urls.count, 2)
        XCTAssertEqual(urls.filter { $0.contains("count=6") }.count, 1)
        let avoided = urls.filter { $0.contains("forbidden_uris[]=line:") }
        XCTAssertEqual(avoided.count, urls.count - 1, "chaque recherche de plus écarte une ligne")
        // Mêmes réponses (la fixture) : aucun doublon ajouté, identifiants uniques.
        XCTAssertEqual(many.count, single.count)
        XCTAssertEqual(Set(many.map(\.id)).count, many.count)
    }

    func testDirectModeSendsPrimKey() async throws {
        var seen: URLRequest?
        StubURLProtocol.handler = { request in
            seen = request
            return (200, try Fixture.data("places-stop"))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let direct = PrimClient(baseURL: PrimClient.directBaseURL, token: "cle", authHeader: "apikey", session: URLSession(configuration: config))
        let places = try await direct.places(matching: "oberkampf", near: nil)
        XCTAssertEqual(places.first?.name, "Oberkampf")
        let request = try XCTUnwrap(seen)
        XCTAssertEqual(request.url?.path, "/marketplace/v2/navitia/places")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "cle")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Ligne-Token"))
    }

    func testWalkOnlyAnswerMeansNoSolution() async throws {
        StubURLProtocol.handler = { _ in (200, try Fixture.data("no-solution")) }
        do {
            _ = try await client().journeys(JourneyRequest(from: DemoService.oberkampf, to: DemoService.oberkampf))
            XCTFail("une erreur était attendue")
        } catch {
            XCTAssertEqual(error as? TransitError, .noSolution)
        }
    }

    func testQuotaError() async throws {
        StubURLProtocol.handler = { _ in (429, Data("{}".utf8)) }
        do {
            _ = try await client().places(matching: "chatelet", near: nil)
            XCTFail("une erreur était attendue")
        } catch {
            XCTAssertEqual(error as? TransitError, .quota)
        }
    }

    func testDepartureRoute() async throws {
        var path = ""
        StubURLProtocol.handler = { request in
            path = request.url?.path ?? ""
            return (200, try Fixture.data("departures"))
        }
        let deps = try await client().departures(stopPointID: "stop_point:IDFM:463054", lineID: "line:IDFM:C01379", count: 4)
        XCTAssertEqual(deps.count, 4)
        XCTAssertEqual(path, "/v2/navitia/stop_points/stop_point:IDFM:463054/lines/line:IDFM:C01379/departures")
    }

    func testDemoServiceStartsSoon() async throws {
        let now = Date()
        let demo = DemoService(now: { now })
        let journeys = try await demo.journeys(JourneyRequest(from: DemoService.oberkampf, to: DemoService.laDefense))
        let first = try XCTUnwrap(journeys.first)
        XCTAssertEqual(first.departure.timeIntervalSince(now), 120, accuracy: 1)
        XCTAssertEqual(journeys.count, 2, "le trajet de 3 h à pied est masqué")
        let deps = try await demo.departures(stopPointID: first.legs[4].boardingStop!.id, lineID: nil, count: 3)
        XCTAssertEqual(deps.count, 3)
        XCTAssertEqual(deps.first?.line.code, "A")
    }
}

// MARK: - Outils de test

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"), "fixture \(name) manquante")
        return try Data(contentsOf: url)
    }
}

final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
