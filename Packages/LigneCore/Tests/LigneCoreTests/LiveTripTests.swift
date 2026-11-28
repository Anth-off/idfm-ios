import XCTest
@testable import LigneCore

final class LiveTripTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    private func passage(_ time: Date, base: Date?) -> Departure {
        let line = LineInfo(id: nil, code: "9", mode: .metro, modeName: "Métro", colorHex: "D2D200", textColorHex: "000000", direction: "")
        return Departure(time: time, baseTime: base, direction: "x", line: line, stopPointID: nil, isRealtime: true)
    }

    func testRealtimeFindsThePlannedVehicleOnly() {
        let base = Date(timeIntervalSince1970: 10_000)
        let passages = [
            passage(base.addingTimeInterval(-200), base: base.addingTimeInterval(-300)),  // la rame précédente
            passage(base.addingTimeInterval(180), base: base.addingTimeInterval(30)),     // la nôtre, 3 min de retard
            passage(base.addingTimeInterval(400), base: base.addingTimeInterval(300)),
        ]
        XCTAssertEqual(Realtime.delta(plannedBase: base, current: base, in: passages), 180)
        XCTAssertNil(Realtime.delta(plannedBase: base.addingTimeInterval(1_000), current: base, in: passages))
        XCTAssertNil(Realtime.delta(plannedBase: nil, current: base, in: passages))
    }

    func testDelayOnTheMetroBreaksTheRerConnection() {
        let late = journey.delayed(by: 240, fromLeg: 1, stop: 3)
        XCTAssertEqual(late.legs[1].arrival, journey.legs[1].arrival.addingTimeInterval(240))
        XCTAssertEqual(late.legs[1].stops[2].departure, journey.legs[1].stops[2].departure, "les arrêts déjà passés ne bougent pas")
        XCTAssertEqual(late.legs[1].stops[3].arrival, journey.legs[1].stops[3].arrival.addingTimeInterval(240))
        XCTAssertEqual(late.legs[2].arrival, journey.legs[2].arrival.addingTimeInterval(240), "la correspondance à pied suit")
        XCTAssertEqual(late.legs[4].departure, journey.legs[4].departure, "le RER ne nous attend pas")
        XCTAssertEqual(late.arrival, journey.arrival)
        XCTAssertEqual(late.firstBrokenConnection(after: journey.departure), 4)

        let slightlyLate = journey.delayed(by: 60, fromLeg: 1, stop: 3)
        XCTAssertNil(slightlyLate.firstBrokenConnection(after: journey.departure), "l'attente sur le quai absorbe 1 min")
        XCTAssertNil(journey.firstBrokenConnection(after: journey.departure))
    }

    func testDelayOnTheLastLineMovesTheArrival() {
        let late = journey.delayed(by: 120, fromLeg: 4)
        XCTAssertEqual(late.arrival, journey.arrival.addingTimeInterval(120))
        XCTAssertEqual(late.legs[5].departure, journey.legs[5].departure.addingTimeInterval(120))
    }

    func testAlertsBeforeAlighting() throws {
        let alerts = TripAlerts.alighting(for: journey)
        XCTAssertEqual(alerts.count, 2)
        let metro = journey.legs[1]
        XCTAssertEqual(alerts[0].id, "ligne.alight.1")
        XCTAssertEqual(alerts[0].date, metro.stops[metro.stops.count - 2].departure)
        XCTAssertEqual(alerts[0].title, "Prochain arrêt : Havre-Caumartin")
        XCTAssertTrue(alerts[0].body.contains("RER A à Auber"))
        XCTAssertTrue(alerts[1].body.contains("à pied"))
        XCTAssertEqual(alerts[1].title, "Prochain arrêt : La Défense")

        let leave = try XCTUnwrap(TripAlerts.leaveNow(for: journey))
        XCTAssertEqual(leave.date, journey.departure.addingTimeInterval(-120))
        XCTAssertTrue(leave.body.hasPrefix("Métro 9 à "))
    }

    func testTextsWhileRiding() {
        let metro = journey.legs[1]
        let now = metro.stops[2].departure.addingTimeInterval(30)
        let progress = TripTracker.progress(for: journey, at: now)
        let texts = TripTexts.make(progress: progress, journey: journey, now: now)
        XCTAssertEqual(texts.caption, "Descendez à")
        XCTAssertEqual(texts.headline, "Havre-Caumartin")
        XCTAssertEqual(texts.bigValue, "5")
        XCTAssertEqual(texts.bigUnit, "arrêts")
        XCTAssertEqual(texts.line?.code, "9")
        XCTAssertEqual(texts.next?.hasPrefix("Ensuite"), true)
    }

    func testShareSnapshot() throws {
        let now = journey.legs[1].stops[2].departure.addingTimeInterval(30)
        let progress = TripTracker.progress(for: journey, at: now)
        let snapshot = TripShareSnapshot.make(journey: journey, progress: progress, now: now, status: .active, delay: 190,
                                              sender: "  ", notice: nil, demo: false, includeLegs: true)
        XCTAssertEqual(snapshot.destination, "14 Place Carpeaux")
        XCTAssertEqual(snapshot.origin, "Oberkampf")
        XCTAssertNil(snapshot.sender, "un prénom vide n'est pas envoyé")
        XCTAssertEqual(snapshot.delayMinutes, 3)
        XCTAssertEqual(snapshot.line?.round, true)
        let legs = try XCTUnwrap(snapshot.legs)
        XCTAssertEqual(legs.count, 5)
        XCTAssertTrue(legs.allSatisfy { $0.path.count <= 80 })
        XCTAssertEqual(legs[0].line?.code, "9")
        XCTAssertEqual(legs[1].kind, "transfer")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = String(decoding: try encoder.encode(snapshot), as: UTF8.self)
        XCTAssertTrue(json.contains("\"status\":\"active\""))
        XCTAssertTrue(json.contains("Z\""), "dates ISO 8601")

        let light = TripShareSnapshot.make(journey: journey, progress: progress, now: now, status: .arrived, delay: 0,
                                           sender: "Anthony", notice: nil, demo: false, includeLegs: false)
        XCTAssertNil(light.legs)
        XCTAssertEqual(light.sender, "Anthony")
    }
}
