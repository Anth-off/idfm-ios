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
        XCTAssertTrue(json.contains("\"language\":\"fr\""), "la page des proches s'affiche dans la langue de l'app")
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

    /// Une gare routière a plusieurs poteaux (C1, C2…) : le repère, dans le nom de l'arrêt, dit lequel chercher.
    func testStopCodeOfABusStationPole() throws {
        XCTAssertEqual(LigneFormat.stopCode("Gare Routière (C4)"), "C4")
        XCTAssertEqual(LigneFormat.stopCode("Gare Routière (12B)"), "12B")
        XCTAssertEqual(LigneFormat.stopCode("Gare Routière (A)"), "A")
        XCTAssertNil(LigneFormat.stopCode("Mairie (Zone Nord)"), "une commune n'est pas un repère")
        XCTAssertNil(LigneFormat.stopCode("Mairie"))
        XCTAssertNil(LigneFormat.stopCode("Gare Routière (RER)"))
        XCTAssertEqual(LigneFormat.shortName("Gare Routière (C4)"), "Gare Routière")

        let bus = LineInfo(id: nil, code: "27", mode: .bus, modeName: "Bus", colorHex: "000000", textColorHex: "FFFFFF", direction: "Centre Commercial")
        var leg = journey.legs[1]
        leg.line = bus
        leg.stops[0].name = "Gare Routière (C4)"
        let info = try XCTUnwrap(BoardingInfo.make(leg: leg, realtime: []))
        XCTAssertEqual(info.stopCode, "C4")
        XCTAssertEqual(info.stopLabel, "Arrêt C4")
        XCTAssertEqual(info.title, "Arrêt C4 direction Centre Commercial")
        XCTAssertEqual(TransitMode.metro.stopLabel(code: nil), "Quai")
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

/// Bus dans une impasse : il monte jusqu'au demi-tour et redescend par l'autre voie, 20 m à côté. Synthétique
/// (repère local en mètres), comme un rond-point pris par un bus après un arrêt.
final class BusRideDisplayTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 300_000)

    private func at(_ x: Double, _ y: Double) -> Coordinate {
        Coordinate(latitude: 48.60 + y / 111_195, longitude: 2.00 + x / 73_533)
    }

    private func journey() -> Journey {
        let bus = LineInfo(id: "line:bus", code: "13", mode: .bus, modeName: "Bus", colorHex: "00A88F", textColorHex: "FFFFFF", direction: "Gare")
        let stops = [
            StopTime(id: "a", name: "Départ", coordinate: at(0, 0), arrival: t0, departure: t0),
            StopTime(id: "b", name: "Impasse", coordinate: at(0, 990), arrival: t0 + 300, departure: t0 + 310),
            StopTime(id: "c", name: "Gare", coordinate: at(1500, 600), arrival: t0 + 600, departure: t0 + 600),
        ]
        let path = road([(0, 0), (0, 1100), (20, 1100), (20, 600), (1500, 600)])
        let leg = Leg(id: "bus", kind: .transit, departure: t0, arrival: t0 + 600, from: nil, to: nil, line: bus, stops: stops, path: path)
        return Journey(id: "j", departure: t0, arrival: t0 + 600, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
    }

    /// Un tracé de rue, un point tous les 100 m au plus (une ligne droite de plus d'un kilomètre passe pour un tracé
    /// tiré faute de géométrie).
    private func road(_ corners: [(Double, Double)]) -> [Coordinate] {
        var points = [at(corners[0].0, corners[0].1)]
        for (a, b) in zip(corners, corners.dropFirst()) {
            let steps = max(1, Int((hypot(b.0 - a.0, b.1 - a.1) / 100).rounded(.up)))
            for i in 1...steps {
                let f = Double(i) / Double(steps)
                points.append(at(a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f))
            }
        }
        return points
    }

    private func progress(_ trip: Journey, at time: TimeInterval, _ x: Double, _ y: Double) -> TripProgress {
        TripTracker.progress(for: trip, at: t0 + time, userLocation: at(x, y), userAccuracy: 5)
    }

    private func state(_ trip: Journey, at time: TimeInterval, _ x: Double, _ y: Double, speed: Double) -> StopState {
        TripTracker.stopState(for: progress(trip, at: time, x, y), now: t0 + time, position: at(x, y), speed: speed)
    }

    func testPassedStopIsNotCountedAgainOnTheWayBack() {
        let trip = journey()
        // 15 m avant l'arrêt : il est atteint, et le GPS le confirme.
        let near = progress(trip, at: 200, 0, 975)
        XCTAssertEqual(near.stopsRemaining, 1)
        let passed = TripTracker.passedStop(in: near, position: at(0, 975), accuracy: 5, current: nil)
        XCTAssertEqual(passed, PassedStop(legID: "bus", stopID: "b"))
        XCTAssertNil(TripTracker.passedStop(in: near, position: at(0, 975), accuracy: 5, current: passed), "déjà noté")

        // Au retour, le GPS à 8 m du brin aller (12 m du sien) : recalé avant l'arrêt, le compte remonterait.
        var back = progress(trip, at: 330, 8, 900)
        XCTAssertEqual(back.stopsRemaining, 2, "sans plancher, le compte remonte")
        TripTracker.keepPassed(&back, passed: passed)
        XCTAssertEqual(back.stopsRemaining, 1)
        XCTAssertEqual(back.nextStop?.id, "c")
        XCTAssertEqual(back.upcomingStops.map(\.id), ["c"])

        // Le plancher d'une autre section ne s'applique pas.
        var other = progress(trip, at: 330, 8, 900)
        TripTracker.keepPassed(&other, passed: PassedStop(legID: "autre", stopID: "b"))
        XCTAssertEqual(other.stopsRemaining, 2)
    }

    func testAJumpForwardIsNotKept() {
        let trip = journey()
        // En montant, un point GPS dévié de 14 m vers l'autre voie : le recalage saute après l'arrêt, à 190 m de lui.
        let jump = progress(trip, at: 100, 14, 800)
        XCTAssertEqual(jump.stopsRemaining, 1)
        XCTAssertNil(TripTracker.passedStop(in: jump, position: at(14, 800), accuracy: 5, current: nil))
        // Le point suivant, sur la bonne voie : le compte revient à 2.
        var next = progress(trip, at: 101, 2, 810)
        TripTracker.keepPassed(&next, passed: nil)
        XCTAssertEqual(next.stopsRemaining, 2)
        // Un GPS imprécis ne confirme rien.
        XCTAssertNil(TripTracker.passedStop(in: progress(trip, at: 200, 0, 975), position: at(0, 975), accuracy: 80, current: nil))
        // À 58 m de l'arrêt, même après lui sur le tracé, rien n'est sûr : la route peut en faire le tour.
        let after = progress(trip, at: 330, 20, 935)
        XCTAssertEqual(after.stopsRemaining, 1)
        XCTAssertNil(TripTracker.passedStop(in: after, position: at(20, 935), accuracy: 5, current: nil))
    }

    func testArrivingIsJudgedOnTheDistanceLeft() {
        let trip = journey()
        let stop = trip.legs[0].stops[1]
        XCTAssertEqual(state(trip, at: 280, 0, 500, speed: 8), .moving, "l'horaire dit 20 s, le bus est à 490 m")
        XCTAssertEqual(state(trip, at: 280, 0, 830, speed: 8), .arriving(stop), "160 m à 8 m/s : 20 s")
        XCTAssertEqual(state(trip, at: 250, 0, 908, speed: 0), .arriving(stop), "arrêté au feu 82 m avant : pas « à l'arrêt »")
        XCTAssertEqual(state(trip, at: 250, 0, 840, speed: 2), .moving, "au pas à 150 m : pas encore")
        XCTAssertEqual(state(trip, at: 250, 0, 985, speed: 0), .docked(stop))
        XCTAssertEqual(state(trip, at: 250, 0, 975, speed: 5), .arriving(stop), "15 m avant, déjà compté passé : il y arrive encore")
        // En retard : l'horaire le dit reparti, le GPS le voit encore loin avant l'arrêt.
        XCTAssertEqual(state(trip, at: 320, 0, 500, speed: 8), .moving)
        XCTAssertEqual(state(trip, at: 320, 0, 1040, speed: 6), .departing(stop), "50 m après l'arrêt")
        // Sans GPS, l'horaire décide comme avant.
        let p = TripTracker.progress(for: trip, at: t0 + 290)
        XCTAssertEqual(TripTracker.stopState(for: p, now: t0 + 290), .arriving(stop))
    }

    /// La route fait le tour d'un pâté de maisons avant l'arrêt : à 150 m à vol d'oiseau, il reste 750 m à faire.
    func testArrivingCountsTheRoadNotTheStraightLine() {
        let bus = LineInfo(id: "line:bus", code: "13", mode: .bus, modeName: "Bus", colorHex: "00A88F", textColorHex: "FFFFFF", direction: "Gare")
        let stops = [
            StopTime(id: "a", name: "Départ", coordinate: at(0, 0), arrival: t0, departure: t0),
            StopTime(id: "b", name: "Place", coordinate: at(150, 300), arrival: t0 + 300, departure: t0 + 310),
            StopTime(id: "c", name: "Gare", coordinate: at(150, 0), arrival: t0 + 400, departure: t0 + 400),
        ]
        let path = road([(0, 0), (0, 600), (150, 600), (150, 0)])
        let leg = Leg(id: "bus", kind: .transit, departure: t0, arrival: t0 + 400, from: nil, to: nil, line: bus, stops: stops, path: path)
        let trip = Journey(id: "j", departure: t0, arrival: t0 + 400, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
        XCTAssertEqual(leg.distanceAhead(from: at(0, 300), toStop: 1), 750, accuracy: 3)
        XCTAssertEqual(state(trip, at: 280, 0, 300, speed: 6), .moving, "150 m à vol d'oiseau, 750 m par la route")
        XCTAssertEqual(state(trip, at: 280, 150, 420, speed: 6), .arriving(stops[1]), "120 m par la route")
        // Loin de la ligne (GPS faux ou détour), on garde la distance directe.
        XCTAssertEqual(leg.distanceAhead(from: at(75, 300), toStop: 1), 75, accuracy: 2)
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

/// Bus puis correspondance à pied puis RER : la marche ne doit jamais finir avant l'arrivée du bus.
/// Rejoue une suite d'annonces réelle (bus puis RER B) : retard aberrant du bus, départ du RER recalé
/// plusieurs fois, puis le temps réel du bus qui revient. L'écran passait de « dans le bus » à « en attente
/// du RER » sans jamais montrer la correspondance.
final class ConnectionChainTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 200_000)

    private func journey() -> Journey {
        let bus = LineInfo(id: "line:bus", code: "13", mode: .bus, modeName: "Bus", colorHex: "00A88F", textColorHex: "FFFFFF", direction: "Gare routière")
        let rer = LineInfo(id: "line:rer", code: "B", mode: .rer, modeName: "RER", colorHex: "5291CE", textColorHex: "FFFFFF", direction: "Terminus Nord")
        let busStops = [
            StopTime(id: "a", name: "Départ", coordinate: Coordinate(latitude: 48.60, longitude: 2.00), arrival: t0 + 72, departure: t0 + 72),
            StopTime(id: "b", name: "Milieu", coordinate: Coordinate(latitude: 48.65, longitude: 2.05), arrival: t0 + 1000, departure: t0 + 1020),
            StopTime(id: "c", name: "Gare routière", coordinate: Coordinate(latitude: 48.7000, longitude: 2.1000), arrival: t0 + 1692, departure: t0 + 1692),
        ]
        let rerStops = [
            StopTime(id: "d", name: "Quai", coordinate: Coordinate(latitude: 48.7005, longitude: 2.1020), arrival: t0 + 2426, departure: t0 + 2426),
            StopTime(id: "e", name: "Fin", coordinate: Coordinate(latitude: 48.80, longitude: 2.20), arrival: t0 + 3674, departure: t0 + 3674),
        ]
        let legs = [
            Leg(id: "walk", kind: .walk, departure: t0, arrival: t0 + 72, from: nil, to: nil),
            Leg(id: "bus", kind: .transit, departure: t0 + 72, arrival: t0 + 1692, from: nil, to: nil, line: bus, stops: busStops),
            Leg(id: "transfer", kind: .transfer, departure: t0 + 1692, arrival: t0 + 1966, from: nil, to: nil),
            Leg(id: "wait", kind: .wait, departure: t0 + 1966, arrival: t0 + 2426, from: nil, to: nil),
            Leg(id: "rer", kind: .transit, departure: t0 + 2426, arrival: t0 + 3674, from: nil, to: nil, line: rer, stops: rerStops),
            Leg(id: "end", kind: .walk, departure: t0 + 3674, arrival: t0 + 3800, from: nil, to: nil),
        ]
        return Journey(id: "j", departure: t0, arrival: t0 + 3800, transfers: 1, walkingDuration: 420, fareCents: nil, status: nil, legs: legs)
    }

    /// La marche suit toujours le bus et garde sa durée ; l'attente comble jusqu'au RER.
    private func assertChained(_ trip: Journey, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(trip.legs[2].departure, trip.legs[1].arrival, "la correspondance part à l'arrivée du bus", file: file, line: line)
        XCTAssertEqual(trip.legs[2].duration, 274, accuracy: 0.5, "la marche garde sa durée", file: file, line: line)
        XCTAssertEqual(trip.legs[3].departure, trip.legs[2].arrival, file: file, line: line)
        XCTAssertEqual(trip.legs[3].arrival, max(trip.legs[2].arrival, trip.legs[4].departure), "l'attente finit au départ du RER", file: file, line: line)
    }

    /// Passe validé dans le bus au terminus, 4 min avant son départ : la marche est finie, le bus part à son heure.
    func testValidatedInTheBusBeforeItLeaves() {
        let early = t0 - 170
        let trip = journey().boardedBeforeDeparture(legIndex: 1, at: early)
        XCTAssertEqual(trip.legs[1].departure, t0 + 72, "le bus part à son heure")
        XCTAssertLessThanOrEqual(trip.legs[0].arrival, early, "la marche est finie")
        XCTAssertEqual(TripTracker.progress(for: trip, at: early + 1).phase, .waiting)
        XCTAssertEqual(TripTracker.progress(for: trip, at: t0 + 80).phase, .riding)
        XCTAssertEqual(trip.arrival, journey().arrival)
        assertChained(trip)
        // Bus déjà parti : comme le bouton « Je suis dans ».
        XCTAssertEqual(journey().boardedBeforeDeparture(legIndex: 1, at: t0 + 100), journey().boardedManually(legIndex: 1, at: t0 + 100))
    }

    func testRealtimeAnnouncementsKeepTheTransferWalk() {
        var trip = journey()
        trip = trip.delayed(by: 1762, fromLeg: 1, stop: 2)
        assertChained(trip)
        XCTAssertEqual(trip.firstBrokenConnection(after: t0 + 1064), 4, "le RER est compromis tant que le bus a 29 min de retard")

        // Le départ du RER annoncé : ce n'est pas une montée, le bus et la marche ne sont pas ramenés avant.
        trip = trip.boardingRetimed(legIndex: 4, departingAt: t0 + 2503)
        XCTAssertEqual(trip.legs[1].arrival, t0 + 1692 + 1762, "le bus garde son heure")
        XCTAssertEqual(trip.legs[4].departure, t0 + 2503)
        assertChained(trip)

        for delta in [-548.0, -321] { trip = trip.delayed(by: delta, fromLeg: 1, stop: 2); assertChained(trip) }
        trip = trip.boardingRetimed(legIndex: 4, departingAt: t0 + 2413)
        assertChained(trip)
        for delta in [368.0, 162] { trip = trip.delayed(by: delta, fromLeg: 1, stop: 2); assertChained(trip) }

        // Le bus arrive pour de vrai : la correspondance commence là et dure ses 4 min 34.
        trip = trip.arrived(legIndex: 1, stopIndex: 2, at: t0 + 1714)
        assertChained(trip)
        XCTAssertEqual(trip.legs[2].departure, t0 + 1714)
        XCTAssertEqual(trip.legs[4].departure, t0 + 2413, "le RER garde l'heure annoncée")
        XCTAssertEqual(TripTracker.progress(for: trip, at: t0 + 1720).phase, .transfer)
        XCTAssertEqual(TripTracker.progress(for: trip, at: t0 + 1980).phase, .transfer)
        XCTAssertEqual(TripTracker.progress(for: trip, at: t0 + 2000).phase, .waiting)
        XCTAssertNil(trip.firstBrokenConnection(after: t0 + 1720))
        XCTAssertEqual(trip.arrival, t0 + 3787, "l'arrivée ne bouge qu'avec le RER (13 s plus tôt)")
    }

    /// Un RER annoncé plus tôt que la fin de la marche : la correspondance est cassée, on ne fait pas comme si
    /// le voyageur était déjà au quai.
    func testEarlierTrainThanTheWalkBreaksTheConnection() {
        let trip = journey().boardingRetimed(legIndex: 4, departingAt: t0 + 1900)
        XCTAssertEqual(trip.legs[2].arrival, t0 + 1966, "la marche n'est pas raccourcie par une annonce")
        XCTAssertEqual(trip.legs[3].duration, 0)
        XCTAssertEqual(trip.firstBrokenConnection(after: t0 + 1500), 4)
    }

    /// À bord pour de vrai (validation, bouton) : là, les sections d'avant sont finies.
    func testRealBoardingEndsTheEarlierLegs() {
        let trip = journey().boardedManually(legIndex: 4, at: t0 + 1900)
        XCTAssertLessThanOrEqual(trip.legs[1].arrival, t0 + 1900)
        XCTAssertLessThanOrEqual(trip.legs[2].arrival, t0 + 1900)
        XCTAssertEqual(TripTracker.progress(for: trip, at: t0 + 1910).phase, .riding)
    }

    /// Descendu du bus : la carte dit où aller (le quai du RER B, voie 2), à combien de minutes, avec quelle marge,
    /// et pas le nom de la gare où l'on est déjà.
    func testTransferCardSaysWhereToGo() throws {
        let trip = journey()
        let now = t0 + 1720
        let progress = TripTracker.progress(for: trip, at: now)
        XCTAssertEqual(progress.phase, .transfer)
        let guide = try XCTUnwrap(TransferGuide.make(progress: progress, distanceToQuay: 300, atQuay: false, platform: "2", now: now))
        XCTAssertEqual(guide.caption, "À pied jusqu'au quai")
        XCTAssertEqual(guide.headline, "RER B · voie 2")
        XCTAssertEqual(guide.walkMinutes, 5, "300 m : un peu moins de 5 min à pied")
        XCTAssertTrue(guide.departure.hasSuffix("7 min d'avance"), guide.departure)
        XCTAssertEqual(guide.urgency, .relaxed)

        XCTAssertEqual(TransferGuide.make(progress: progress, distanceToQuay: nil, atQuay: false, platform: nil, now: now)?.headline, "RER B",
                       "sans GPS ni voie connue : la ligne")
        XCTAssertNil(TransferGuide.make(progress: progress, distanceToQuay: 10, atQuay: true, platform: "2", now: now),
                     "déjà au quai : la carte d'attente habituelle")
    }

    /// L'horaire dit « sur le quai » mais le GPS voit le voyageur encore loin : on lui dit toujours où aller.
    func testStillWalkingWhenTheScheduleSaysWaiting() throws {
        let trip = journey()
        let now = t0 + 2000
        let progress = TripTracker.progress(for: trip, at: now)
        XCTAssertEqual(progress.phase, .waiting)
        XCTAssertEqual(TransferGuide.make(progress: progress, distanceToQuay: 150, atQuay: false, platform: "2", now: now)?.headline,
                       "RER B · voie 2", "après le bus : la ligne et sa voie, pas le nom de la gare")
        XCTAssertNil(TransferGuide.make(progress: progress, distanceToQuay: nil, atQuay: false, platform: "2", now: now),
                     "sans GPS, on croit l'horaire")
        let late = try XCTUnwrap(TransferGuide.make(progress: TripTracker.progress(for: trip, at: t0 + 2300), distanceToQuay: 400,
                                                    atQuay: false, platform: nil, now: t0 + 2300))
        XCTAssertEqual(late.urgency, .compromised, "2 min avant le départ, à 400 m")
        XCTAssertNil(TransferGuide.make(progress: TripTracker.progress(for: trip, at: t0 + 1000), distanceToQuay: 300,
                                        atQuay: false, platform: nil, now: t0 + 1000), "dans le bus : la carte du trajet")
    }

    /// Un retard sur la dernière ligne déplace l'arrivée de la même façon, marche finale comprise.
    func testDelayOnTheLastLineMovesTheFinalWalk() {
        let trip = journey().delayed(by: 120, fromLeg: 4, stop: 1)
        XCTAssertEqual(trip.legs[5].departure, t0 + 3794)
        XCTAssertEqual(trip.legs[5].duration, 126, accuracy: 0.5)
        XCTAssertEqual(trip.arrival, t0 + 3920)
    }
}
