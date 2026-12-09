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

final class ReplanTests: XCTestCase {
    func testSplicingKeepsTheRideUntilTheNextStop() throws {
        let journeys = try DemoService.decodeJourneys(Fixture.data("journeys"))
        let current = journeys[0]
        let alternative = journeys[1]
        let metro = current.legs[1]
        let spliced = current.splicing(ride: metro, upToStop: 3, then: alternative)
        XCTAssertEqual(spliced.legs.count, alternative.legs.count + 1)
        XCTAssertEqual(spliced.legs[0].stops.count, 4)
        XCTAssertEqual(spliced.legs[0].arrival, metro.stops[3].arrival)
        XCTAssertEqual(spliced.legs[0].to?.id, metro.stops[3].id)
        XCTAssertEqual(spliced.legs[0].path.last, metro.stops[3].coordinate)
        XCTAssertEqual(spliced.arrival, alternative.arrival)
        XCTAssertEqual(Journey.replanStart(for: metro.stops[3]).navitiaValue, metro.stops[3].id)
    }

    func testShareMessage() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let text = ShareText.message(journey: journey, url: URL(string: "https://relais.example/s/abc"), sender: "Anthony")
        XCTAssertTrue(text.hasPrefix("Je suis en route vers 14 Place Carpeaux (Métro 9 puis RER A). Arrivée prévue à "))
        XCTAssertTrue(text.contains("https://relais.example/s/abc"))
        XCTAssertTrue(text.hasSuffix("— Anthony"))
    }
}

final class BearingTests: XCTestCase {
    func testBearing() {
        let here = Coordinate(latitude: 48.85, longitude: 2.35)
        XCTAssertEqual(here.bearing(to: Coordinate(latitude: 48.86, longitude: 2.35)), 0, accuracy: 0.5)
        XCTAssertEqual(here.bearing(to: Coordinate(latitude: 48.85, longitude: 2.36)), 90, accuracy: 0.5)
        XCTAssertEqual(here.bearing(to: Coordinate(latitude: 48.84, longitude: 2.35)), 180, accuracy: 0.5)
        XCTAssertEqual(here.bearing(to: Coordinate(latitude: 48.85, longitude: 2.34)), 270, accuracy: 0.5)
    }
}

final class OnBoardTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    /// Un point du tracé du métro, entre le 3e et le 4e arrêt, et le cap de la ligne à cet endroit.
    private func pointOnMetro() throws -> (Coordinate, Double) {
        let metro = journey.legs[1]
        let a = try XCTUnwrap(metro.stops[2].coordinate), b = try XCTUnwrap(metro.stops[3].coordinate)
        let mid = Coordinate(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
        let cum = PolylineMath.cumulative(metro.path)
        let onTrack = try XCTUnwrap(PolylineMath.point(on: metro.path, cumulative: cum, at: PolylineMath.project(mid, onto: metro.path, cumulative: cum)))
        return (onTrack, a.bearing(to: b))
    }

    func testDetectsAnEarlierTrain() throws {
        let (position, course) = try pointOnMetro()
        let metro = journey.legs[1]
        // 20 minutes avant le passage prévu : on est dans un train plus tôt.
        let now = metro.stops[2].departure.addingTimeInterval(-20 * 60)
        let match = try XCTUnwrap(OnBoard.detect(in: journey, at: position, course: course, speed: 12, now: now))
        XCTAssertEqual(match.legIndex, 1)
        XCTAssertEqual(match.delta, -20 * 60, accuracy: 120)

        let recaled = journey.boarding(legIndex: match.legIndex, shiftedBy: match.delta)
        let progress = TripTracker.progress(for: recaled, at: now, userLocation: position)
        XCTAssertEqual(progress.phase, .riding, "on suit le train réel, pas une marche vers la gare")
        XCTAssertEqual(progress.legIndex, 1)
        XCTAssertEqual(recaled.legs[4].departure, journey.legs[4].departure, "le RER garde son horaire")
    }

    func testIgnoresWalkingSpeedOppositeDirectionAndFarAway() throws {
        let (position, course) = try pointOnMetro()
        let now = journey.legs[1].stops[2].departure
        XCTAssertNil(OnBoard.detect(in: journey, at: position, course: course, speed: 1.4, now: now), "à pied")
        XCTAssertNil(OnBoard.detect(in: journey, at: position, course: (course + 180).truncatingRemainder(dividingBy: 360), speed: 12, now: now), "train d'en face")
        XCTAssertNil(OnBoard.detect(in: journey, at: Coordinate(latitude: 48.80, longitude: 2.20), course: course, speed: 12, now: now), "loin de la ligne")
        XCTAssertNotNil(OnBoard.detect(in: journey, at: position, course: nil, speed: 12, now: now), "sans cap, on se fie au tracé")
    }
}

final class FollowTests: XCTestCase {
    func testWhenToNotifyRelatives() {
        let arrival = Date(timeIntervalSince1970: 50_000)
        XCTAssertEqual(FollowPolicy.due(lastSentArrival: nil, currentArrival: arrival, arrived: false, sentArrived: false), .started)
        XCTAssertNil(FollowPolicy.due(lastSentArrival: arrival, currentArrival: arrival.addingTimeInterval(240), arrived: false, sentArrived: false), "4 min : pas de message")
        XCTAssertEqual(FollowPolicy.due(lastSentArrival: arrival, currentArrival: arrival.addingTimeInterval(360), arrived: false, sentArrived: false), .later(previous: arrival))
        XCTAssertEqual(FollowPolicy.due(lastSentArrival: arrival, currentArrival: arrival.addingTimeInterval(-400), arrived: false, sentArrived: false), .earlier(previous: arrival))
        XCTAssertEqual(FollowPolicy.due(lastSentArrival: arrival, currentArrival: arrival, arrived: true, sentArrived: false), .arrived)
        XCTAssertNil(FollowPolicy.due(lastSentArrival: arrival, currentArrival: arrival, arrived: true, sentArrived: true))
    }

    func testMessages() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let url = URL(string: "https://relais.example/s/abc")
        let late = FollowPolicy.message(for: .later(previous: journey.arrival.addingTimeInterval(-420)), journey: journey, url: url, sender: nil)
        XCTAssertTrue(late.hasPrefix("Petit retard : j'arriverai à 14 Place Carpeaux vers "))
        XCTAssertTrue(late.hasSuffix("Suivi en direct : https://relais.example/s/abc"))
        XCTAssertEqual(FollowPolicy.message(for: .arrived, journey: journey, url: url, sender: "Anthony"), "Je suis arrivé à 14 Place Carpeaux. — Anthony")
        XCTAssertTrue(FollowPolicy.message(for: .started, journey: journey, url: nil, sender: nil).hasPrefix("Je suis en route vers"))
        XCTAssertTrue(FollowPolicy.summary(for: .later(previous: journey.arrival), journey: journey).hasPrefix("Arrivée repoussée à "))
    }
}

final class PlatformAndMissedTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    func testPlatformLengthsAndWording() throws {
        XCTAssertEqual(TransitMode.rer.platformLength, 225)
        XCTAssertGreaterThan(TransitMode.rer.atStopTolerance, 130, "en tête d'un RER, on est à plus de 100 m du point du quai")
        XCTAssertLessThan(TransitMode.bus.atStopTolerance, 40)
        let bus = LineInfo(id: nil, code: "N01", mode: .bus, modeName: "Noctilien", colorHex: "000000", textColorHex: "FFFFFF", direction: "Gare de Lyon")
        XCTAssertEqual(bus.displayName, "Noctilien N01")
        var leg = journey.legs[1]
        leg.line = bus
        XCTAssertEqual(BoardingInfo.make(leg: leg, realtime: [])?.title, "Arrêt direction Gare de Lyon")
    }

    func testOnBoardIgnoresALongTrainStillAlongThePlatform() throws {
        let rer = journey.legs[4]
        let cum = PolylineMath.cumulative(rer.path)
        // 90 m après le point du quai d'Auber : encore le long du quai (RER de 225 m).
        // On est à la correspondance (section 2) : le métro 9, déjà fait, passe tout près.
        let alongPlatform = try XCTUnwrap(PolylineMath.point(on: rer.path, cumulative: cum, at: 90))
        XCTAssertNil(OnBoard.detect(in: journey, at: alongPlatform, course: nil, speed: 6, now: rer.departure, fromLeg: 2))
        let leftStation = try XCTUnwrap(PolylineMath.point(on: rer.path, cumulative: cum, at: 400))
        XCTAssertEqual(OnBoard.detect(in: journey, at: leftStation, course: nil, speed: 12, now: rer.departure.addingTimeInterval(60), fromLeg: 2)?.legIndex, 4)
    }

    func testPlatformSlice() {
        let path = [Coordinate(latitude: 48.85, longitude: 2.30), Coordinate(latitude: 48.85, longitude: 2.32)]
        let slice = PolylineMath.slice(path, from: 100, to: 325)
        XCTAssertEqual(slice.count, 2)
        XCTAssertEqual(slice[0].distance(to: slice[1]), 225, accuracy: 1)
    }

    func testMissedDeparture() throws {
        let rer = journey.legs[4]
        let auber = try XCTUnwrap(rer.boardingStop?.coordinate)
        let after = rer.departure.addingTimeInterval(90)
        XCTAssertTrue(Missed.departure(of: rer, now: after, position: auber, speed: 0, grace: 45), "resté sur le quai")
        XCTAssertFalse(Missed.departure(of: rer, now: rer.departure.addingTimeInterval(20), position: auber, speed: 0), "trop tôt pour conclure")
        XCTAssertFalse(Missed.departure(of: rer, now: after, position: auber, speed: 10), "le train roule : on est dedans")
        let onTrack = try XCTUnwrap(PolylineMath.point(on: rer.path, fraction: 0.4))
        XCTAssertFalse(Missed.departure(of: rer, now: after, position: onTrack, speed: 0), "train arrêté en ligne")
        XCTAssertTrue(Missed.departure(of: rer, now: after, position: Coordinate(latitude: 48.80, longitude: 2.45), speed: 1), "ailleurs")

        let far = Coordinate(latitude: auber.latitude + 0.009, longitude: auber.longitude)  // ~1 km
        XCTAssertTrue(Missed.walkingRisk(from: far, to: auber, tolerance: 137, departure: rer.departure, now: rer.departure.addingTimeInterval(-300)))
        XCTAssertFalse(Missed.walkingRisk(from: far, to: auber, tolerance: 137, departure: rer.departure, now: rer.departure.addingTimeInterval(-1200)))
    }
}

final class StopStateTests: XCTestCase {
    func testDockedDepartingArrivingMoving() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let metro = journey.legs[1]

        func state(at date: Date, position: Coordinate? = nil, speed: Double? = nil) -> StopState {
            TripTracker.stopState(for: TripTracker.progress(for: journey, at: date), now: date, position: position, speed: speed)
        }

        // Une station précédée d'au moins 70 s de trajet, pour séparer nettement les états.
        let index = try XCTUnwrap((2..<metro.stops.count - 1).first {
            metro.stops[$0].arrival.timeIntervalSince(TripTracker.dwellEnd(metro.stops[$0 - 1])) >= 70
        })
        let station = metro.stops[index]
        let previous = metro.stops[index - 1]

        XCTAssertEqual(state(at: station.arrival.addingTimeInterval(2)), .arriving(station), "horaire seul : « arrive à », pas « à quai »")
        XCTAssertEqual(state(at: TripTracker.dwellEnd(station).addingTimeInterval(5)), .departing(station))
        XCTAssertEqual(state(at: station.arrival.addingTimeInterval(-20)), .arriving(station))
        XCTAssertEqual(state(at: TripTracker.dwellEnd(previous).addingTimeInterval(20)), .moving)

        // GPS : immobile à la station suivante, en avance sur l'horaire → à quai.
        let early = station.arrival.addingTimeInterval(-40)
        XCTAssertEqual(state(at: early, position: station.coordinate, speed: 0), .docked(station))
        XCTAssertEqual(TransitMode.bus.dockedLabel, "À l'arrêt")
        XCTAssertEqual(StopState.docked(station).key, "docked-\(station.id)")
    }
}

final class TrackTests: XCTestCase {
    /// Juvisy → Paris : la voie suit la Seine et s'écarte de plus de 2 km de la ligne droite entre les gares.
    func testLongCurvedTrackIsKept() {
        let south = Coordinate(latitude: 48.70, longitude: 2.40)
        let north = Coordinate(latitude: 48.80, longitude: 2.40)
        let curve = (0...40).map { i -> Coordinate in
            let t = Double(i) / 40
            return Coordinate(latitude: 48.70 + 0.10 * t, longitude: 2.40 + 0.03 * sin(t * .pi))
        }
        let cleaned = PathCleaner.clean(path: curve, stops: [south, north])
        XCTAssertGreaterThan(cleaned.map(\.longitude).max() ?? 0, 2.428, "le tracé garde la courbe")
        XCTAssertLessThan(cleaned.first.map { $0.distance(to: south) } ?? 99, 0.01)
        XCTAssertLessThan(cleaned.last.map { $0.distance(to: north) } ?? 99, 0.01)
    }

    /// Morceaux dans le désordre, avec un trou : le chemin passe par les voies, pas en ligne droite.
    func testPiecesInDisorderWithAGap() {
        let a = Coordinate(latitude: 48.85, longitude: 2.30)
        let b = Coordinate(latitude: 48.85, longitude: 2.36)
        let east = (20...40).map { Coordinate(latitude: 48.85 + 0.004 * sin(Double($0) / 40 * .pi), longitude: 2.30 + 0.0015 * Double($0)) }
        let west = (0...18).map { Coordinate(latitude: 48.85 + 0.004 * sin(Double($0) / 40 * .pi), longitude: 2.30 + 0.0015 * Double($0)) }
        let junk = (0...10).map { Coordinate(latitude: 48.90, longitude: 2.40 + 0.002 * Double($0)) }
        let cleaned = PathCleaner.clean(path: east + junk + west, stops: [a, b])
        XCTAssertLessThan(cleaned.map(\.latitude).max() ?? 99, 48.86, "rien du morceau parasite")
        XCTAssertGreaterThan(cleaned.map(\.latitude).max() ?? 0, 48.853, "on suit l'arc de la voie")
    }
}
