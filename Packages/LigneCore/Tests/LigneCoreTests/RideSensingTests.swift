import XCTest
@testable import LigneCore

/// Générateur pseudo-aléatoire reproductible pour simuler l'accéléromètre.
private struct Noise {
    var state: UInt64 = 42
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// Simule l'accéléromètre à 50 Hz : à quai presque rien, en marche des secousses permanentes.
private struct Accelerometer {
    var noise = Noise()
    var time: Date

    mutating func feed(_ detector: TrainMotionDetector, seconds: Double, level: Double, spread: Double) {
        let samples = Int(seconds * 50)
        for _ in 0..<samples {
            let value = max(0, level + (noise.next() - 0.5) * 2 * spread)
            detector.add(acceleration: value, at: time)
            time += 0.02
        }
    }
}

final class TrainMotionDetectorTests: XCTestCase {
    func testDetectsStopsAndDeparturesWithTheirRealTime() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let detector = TrainMotionDetector()
        var accel = Accelerometer(time: start)

        accel.feed(detector, seconds: 30, level: 0.04, spread: 0.03)   // à quai
        accel.feed(detector, seconds: 70, level: 0.5, spread: 0.35)    // entre deux stations
        accel.feed(detector, seconds: 25, level: 0.05, spread: 0.03)   // station suivante
        accel.feed(detector, seconds: 20, level: 0.55, spread: 0.4)

        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.stopped, .moving, .stopped, .moving])
        XCTAssertEqual(events[1].at.timeIntervalSince(start), 30, accuracy: 2.5, "départ daté au début des secousses")
        XCTAssertEqual(events[2].at.timeIntervalSince(start), 100, accuracy: 2.5, "arrêt daté au début du calme")
        XCTAssertEqual(detector.phase, .moving)
        XCTAssertTrue(detector.drainEvents().isEmpty)
    }

    func testShortCalmIsNotAStopAndHandlingIsIgnored() {
        let detector = TrainMotionDetector()
        var accel = Accelerometer(time: Date(timeIntervalSince1970: 0))
        accel.feed(detector, seconds: 20, level: 0.5, spread: 0.3)
        accel.feed(detector, seconds: 3, level: 0.05, spread: 0.02)    // ligne droite très douce, 3 s
        accel.feed(detector, seconds: 20, level: 0.5, spread: 0.3)
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.moving])

        // À quai, on sort l'iPhone de sa poche : grosses secousses, mais ce n'est pas un départ.
        accel.feed(detector, seconds: 10, level: 0.05, spread: 0.02)
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.stopped])
        for _ in 0..<4 {
            accel.feed(detector, seconds: 1, level: 4.5, spread: 1)
            accel.feed(detector, seconds: 1, level: 1.0, spread: 0.6)
        }
        accel.feed(detector, seconds: 2, level: 0.05, spread: 0.02)
        XCTAssertTrue(detector.drainEvents().isEmpty)
        XCTAssertEqual(detector.phase, .stopped)

        // Le podomètre compte des pas : rien n'est déduit pendant ce temps.
        detector.userIsWalking(at: accel.time, for: 10)
        accel.feed(detector, seconds: 9, level: 0.6, spread: 0.3)
        XCTAssertTrue(detector.drainEvents().isEmpty)
    }

    func testThresholdAdaptsToASmoothRubberTyredMetro() {
        let detector = TrainMotionDetector()
        var accel = Accelerometer(time: Date(timeIntervalSince1970: 0))
        // Métro sur pneus : ça vibre peu (0,16 m/s²), mais toujours plus qu'à quai.
        accel.feed(detector, seconds: 20, level: 0.03, spread: 0.02)
        accel.feed(detector, seconds: 40, level: 0.3, spread: 0.15)
        accel.feed(detector, seconds: 20, level: 0.03, spread: 0.02)
        accel.feed(detector, seconds: 40, level: 0.3, spread: 0.15)
        _ = detector.drainEvents()
        XCTAssertLessThan(detector.threshold, 0.15, "seuil abaissé entre le calme et les vibrations mesurés")
        accel.feed(detector, seconds: 20, level: 0.03, spread: 0.02)
        accel.feed(detector, seconds: 40, level: 0.16, spread: 0.07)
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.stopped, .moving])
    }
}

final class RideObserverTests: XCTestCase {
    var journey: Journey!
    var metro: Leg { journey.legs[1] }

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    private func event(_ kind: TrainMotionEvent.Kind, _ date: Date) -> TrainMotionEvent {
        TrainMotionEvent(kind: kind, at: date)
    }

    func testCountsStationsAndSkipsASignalStop() throws {
        var observer = RideObserver()
        let stops = metro.stops
        // Départ d'Oberkampf 40 s plus tard que prévu.
        let left = stops[0].departure.addingTimeInterval(40)
        var update = observer.handle(event(.moving, left), journey: journey, legIndex: 1, riding: true)
        XCTAssertEqual(update, .departed(legIndex: 1, stopIndex: 0, at: left))
        journey = journey.applying(try XCTUnwrap(update))

        // Arrêt au signal après un tiers du trajet : pas une station.
        let run = stops[1].arrival.timeIntervalSince(stops[0].departure)
        update = observer.handle(event(.stopped, left.addingTimeInterval(run / 3)), journey: journey, legIndex: 1, riding: true)
        XCTAssertNil(update)
        XCTAssertNil(observer.handle(event(.moving, left.addingTimeInterval(run / 3 + 20)), journey: journey, legIndex: 1, riding: true))

        // Arrivée à la station suivante, 20 s après l'heure recalée.
        let docked = journey.legs[1].stops[1].arrival.addingTimeInterval(20)
        update = observer.handle(event(.stopped, docked), journey: journey, legIndex: 1, riding: true)
        XCTAssertEqual(update, .docked(legIndex: 1, stopIndex: 1, at: docked))
        journey = journey.applying(try XCTUnwrap(update))
        XCTAssertEqual(observer.dockedStop(in: journey.legs[1])?.id, stops[1].id)
        let progress = TripTracker.progress(for: journey, at: docked.addingTimeInterval(5))
        XCTAssertEqual(progress.stopsRemaining, stops.count - 2)
        XCTAssertEqual(progress.position, stops[1].coordinate, "à quai à la bonne station")
    }

    func testMissedStationIsRecoveredFromTheTiming() {
        var observer = RideObserver()
        let stops = metro.stops
        let left = stops[0].departure
        _ = observer.handle(event(.moving, left), journey: journey, legIndex: 1, riding: true)
        // L'arrêt à la station 1 n'a pas été détecté : prochain arrêt détecté vers l'heure de la station 2.
        let at = stops[2].arrival.addingTimeInterval(10)
        XCTAssertEqual(observer.handle(event(.stopped, at), journey: journey, legIndex: 1, riding: true),
                       .docked(legIndex: 1, stopIndex: 2, at: at))
    }

    func testHoldsTheTrainWhileItIsStillMovingOrDocked() throws {
        var observer = RideObserver()
        let stops = metro.stops
        _ = observer.handle(event(.moving, stops[0].departure), journey: journey, legIndex: 1, riding: true)
        // L'horaire voit la rame arrivée, mais elle roule encore.
        let late = stops[1].arrival.addingTimeInterval(10)
        let hold = try XCTUnwrap(observer.tick(now: late, journey: journey, legIndex: 1, riding: true, phase: .moving))
        XCTAssertEqual(hold, .notBefore(legIndex: 1, stopIndex: 1, at: late.addingTimeInterval(6)))
        let held = journey.applying(hold)
        XCTAssertEqual(TripTracker.progress(for: held, at: late).nextStop?.id, stops[1].id, "pas encore arrivée")
        // Au-delà de la limite, on laisse filer (un arrêt a pu nous échapper).
        XCTAssertNil(observer.tick(now: late.addingTimeInterval(600), journey: held, legIndex: 1, riding: true, phase: .moving))

        // À quai plus longtemps que prévu : elle ne repart pas tant que ça ne roule pas.
        var docked = RideObserver()
        _ = docked.handle(event(.moving, stops[0].departure), journey: journey, legIndex: 1, riding: true)
        _ = docked.handle(event(.stopped, stops[1].arrival), journey: journey, legIndex: 1, riding: true)
        let now = stops[1].departure.addingTimeInterval(30)
        XCTAssertEqual(docked.tick(now: now, journey: journey, legIndex: 1, riding: true, phase: .stopped),
                       .departed(legIndex: 1, stopIndex: 1, at: now.addingTimeInterval(6)))
    }

    func testBoardingIsConfirmedAfterTwentySecondsOfRiding() {
        var observer = RideObserver()
        let leave = metro.departure.addingTimeInterval(-50)   // rame plus tôt que prévu
        XCTAssertNil(observer.handle(event(.moving, leave), journey: journey, legIndex: 1, riding: false))
        XCTAssertNil(observer.tick(now: leave.addingTimeInterval(10), journey: journey, legIndex: 1, riding: false, phase: .moving))
        XCTAssertEqual(observer.tick(now: leave.addingTimeInterval(21), journey: journey, legIndex: 1, riding: false, phase: .moving),
                       .departed(legIndex: 1, stopIndex: 0, at: leave))
        let boarded = journey.departed(legIndex: 1, stopIndex: 0, at: leave)
        XCTAssertEqual(TripTracker.progress(for: boarded, at: leave.addingTimeInterval(21)).phase, .riding)

        // Un escalator : quelques secondes de vibrations puis plus rien.
        var escalator = RideObserver()
        _ = escalator.handle(event(.moving, leave), journey: journey, legIndex: 1, riding: false)
        _ = escalator.handle(event(.stopped, leave.addingTimeInterval(15)), journey: journey, legIndex: 1, riding: false)
        XCTAssertNil(escalator.tick(now: leave.addingTimeInterval(30), journey: journey, legIndex: 1, riding: false, phase: .stopped))
    }
}

final class ObservedJourneyTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    func testEarlyArrivalAtTheAlightingStopEndsTheRide() {
        let metro = journey.legs[1]
        let last = metro.stops.count - 1
        let early = metro.stops[last].arrival.addingTimeInterval(-90)
        let updated = journey.arrived(legIndex: 1, stopIndex: last, at: early)
        XCTAssertEqual(updated.legs[1].arrival, early)
        XCTAssertEqual(updated.legs[2].departure, journey.legs[2].departure.addingTimeInterval(-90), "la correspondance à pied commence plus tôt")
        XCTAssertEqual(updated.legs[4].departure, journey.legs[4].departure, "le RER garde son horaire")
        XCTAssertTrue(updated.legs[1].stops.allSatisfy { $0.departure <= early || $0.id == metro.stops[last].id })
        let progress = TripTracker.progress(for: updated, at: early.addingTimeInterval(5))
        XCTAssertNotEqual(progress.phase, .riding, "descendu : place à la correspondance")
    }

    func testLateDepartureShiftsTheRestOfTheRide() {
        let metro = journey.legs[1]
        let late = metro.stops[2].departure.addingTimeInterval(45)
        let updated = journey.departed(legIndex: 1, stopIndex: 2, at: late)
        XCTAssertEqual(updated.legs[1].stops[2].departure, late)
        XCTAssertEqual(updated.legs[1].stops[3].arrival, metro.stops[3].arrival.addingTimeInterval(45))
        XCTAssertEqual(updated.legs[1].stops[1].arrival, metro.stops[1].arrival)
        XCTAssertEqual(updated.legs[1].arrival, metro.arrival.addingTimeInterval(45))
    }
}

final class RealtimeMatchingTests: XCTestCase {
    private let rer = LineInfo(id: "line:IDFM:C01727", code: "C", mode: .rer, modeName: "RER", colorHex: "F3D311", textColorHex: "000000",
                               direction: "Musée d'Orsay (Paris)", headsign: "GOTA")

    private func leg(vehicle: String? = nil, trip: String? = nil) -> Leg {
        let base = Date(timeIntervalSince1970: 50_000)
        let stops = [
            StopTime(id: "a", name: "Bibliothèque François Mitterrand", coordinate: nil, arrival: base, departure: base, baseDeparture: base, baseArrival: base),
            StopTime(id: "b", name: "Saint-Michel Notre-Dame", coordinate: nil, arrival: base + 480, departure: base + 500, baseDeparture: base + 500, baseArrival: base + 480),
        ]
        return Leg(id: "rer", kind: .transit, departure: base, arrival: base + 480, from: nil, to: nil, line: rer, stops: stops,
                   vehicleJourneyID: vehicle, tripName: trip)
    }

    private func passage(_ time: Double, base: Double, to direction: String, headsign: String? = nil, vehicle: String? = nil, trip: String? = nil) -> Departure {
        var line = rer
        line.direction = direction
        line.headsign = headsign
        return Departure(time: Date(timeIntervalSince1970: time), baseTime: Date(timeIntervalSince1970: base), direction: line.shortDirection,
                         line: line, stopPointID: nil, isRealtime: true, vehicleJourneyID: vehicle, tripName: trip)
    }

    /// Le bug de Saint-Michel : notre RER est arrivé, la liste ne contient plus que le train d'en face
    /// (même horaire théorique à 1 min près, 15 min de retard) et le suivant dans notre sens.
    func testNeverTakesTheTrainFromTheOtherDirection() {
        let ours = leg()
        let passages = [
            passage(50_480 + 900, base: 50_540, to: "Versailles Château Rive Gauche", headsign: "VICK"),
            passage(50_480 + 900, base: 50_480 + 900, to: "Musée d'Orsay (Paris)", headsign: "GOTA"),
        ]
        XCTAssertNil(Realtime.passage(of: ours, at: 1, in: passages))
        XCTAssertNil(Realtime.delta(of: ours, at: 1, in: passages))
        XCTAssertTrue(Realtime.hasPassed(ours, stopIndex: 1, in: passages, now: Date(timeIntervalSince1970: 50_450)))
        XCTAssertFalse(Realtime.hasPassed(ours, stopIndex: 1, in: passages, now: Date(timeIntervalSince1970: 50_000)), "trop tôt pour être arrivé")
    }

    func testFindsOurTrainByVehicleJourneyThenByDirection() {
        let ours = leg(vehicle: "vehicle_journey:IDFM:TN:SNCF:abc")
        let passages = [
            passage(50_480 + 120, base: 50_480, to: "Musée d'Orsay", vehicle: "vehicle_journey:IDFM:TN:SNCF:other"),
            passage(50_480 + 200, base: 50_460, to: "Musée d'Orsay", vehicle: "vehicle_journey:IDFM:TN:SNCF:abc:RealTime:991"),
        ]
        XCTAssertEqual(Realtime.delta(of: ours, at: 1, in: passages), 200, "la même rame, même modifiée en temps réel")

        let unidentified = leg()
        let sameWay = [passage(50_480 + 60, base: 50_470, to: "Musée d'Orsay (Paris)")]
        XCTAssertEqual(Realtime.delta(of: unidentified, at: 1, in: sameWay), 60)

        let byNumber = leg(trip: "118432")
        let numbered = [passage(50_480 + 30, base: 50_480 - 60, to: "Musée d'Orsay", trip: "118431"),
                        passage(50_480 + 300, base: 50_480, to: "Musée d'Orsay", trip: "118432")]
        XCTAssertEqual(Realtime.delta(of: byNumber, at: 1, in: numbered), 300)
    }
}

final class SensingHelpersTests: XCTestCase {
    func testRunProfileAcceleratesCruisesAndBrakes() {
        let start = RunProfile.state(elapsed: 5, duration: 90, length: 900, acceleration: 1)
        XCTAssertEqual(start.speed, 5, accuracy: 0.01)
        let middle = RunProfile.state(elapsed: 45, duration: 90, length: 900, acceleration: 1)
        XCTAssertEqual(middle.distance, 450, accuracy: 1)
        XCTAssertGreaterThan(middle.speed, 10)
        let end = RunProfile.state(elapsed: 90, duration: 90, length: 900, acceleration: 1)
        XCTAssertEqual(end.distance, 900, accuracy: 0.5)
        XCTAssertEqual(end.speed, 0, accuracy: 0.01)
        // Trop court pour une croisière : accélération puis freinage.
        let short = RunProfile.state(elapsed: 30, duration: 60, length: 1500, acceleration: 0.5)
        XCTAssertEqual(short.distance, 750, accuracy: 1)
    }

    func testUndergroundOnlyWhereItReallyIs() {
        let bibliotheque = Coordinate(latitude: 48.8297, longitude: 2.3767)
        let ivry = Coordinate(latitude: 48.8130, longitude: 2.3920)
        let choisy = Coordinate(latitude: 48.7633, longitude: 2.4097)
        XCTAssertTrue(Underground.isLikely(mode: .rer, at: bibliotheque))
        XCTAssertFalse(Underground.isLikely(mode: .rer, at: ivry))
        XCTAssertFalse(Underground.isLikely(mode: .rer, at: choisy))
        XCTAssertTrue(Underground.isLikely(mode: .rer, at: Coordinate(latitude: 48.8920, longitude: 2.2380)), "La Défense")
        XCTAssertTrue(Underground.isLikely(mode: .metro, at: nil))
        XCTAssertFalse(Underground.isLikely(mode: .bus, at: bibliotheque))
        XCTAssertFalse(Underground.isLikely(mode: .tram, at: bibliotheque))
    }

    func testAlightingByWalkingAndByGPS() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let metro = journey.legs[1]
        let last = metro.stops.count - 1
        let arrival = metro.stops[last].arrival
        XCTAssertTrue(Alighting.byWalking(leg: metro, dockedStop: last, motion: .stopped, now: arrival.addingTimeInterval(-200)))
        XCTAssertTrue(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .stopped, now: arrival.addingTimeInterval(-60)))
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .moving, walkingFor: 5, now: arrival.addingTimeInterval(-120)), "on marche dans la rame qui roule")
        XCTAssertTrue(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .moving, walkingFor: 15, now: arrival.addingTimeInterval(-20)),
                      "levé avant l'arrêt : la marche à l'heure d'arrivée suffit")
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: last - 2, motion: .stopped, now: arrival))
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .stopped, now: arrival.addingTimeInterval(-400)))

        let quay = try XCTUnwrap(metro.alightingStop?.coordinate)
        XCTAssertTrue(Alighting.byGPS(leg: metro, next: journey.legs[2], position: quay, speed: 0.5, now: arrival.addingTimeInterval(-60)))
        XCTAssertFalse(Alighting.byGPS(leg: metro, next: journey.legs[2], position: quay, speed: 12, now: arrival))
        let first = try XCTUnwrap(metro.boardingStop?.coordinate)
        XCTAssertFalse(Alighting.byGPS(leg: metro, next: journey.legs[2], position: first, speed: 0, now: arrival))
    }

    func testImpreciseGPSIsSnappedOnTheLine() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let rer = journey.legs[4]
        let now = rer.stops[0].departure.addingTimeInterval(60)
        let onTrack = try XCTUnwrap(PolylineMath.point(on: rer.path, fraction: 0.3))
        let off = Coordinate(latitude: onTrack.latitude + 0.0008, longitude: onTrack.longitude)  // ~90 m à côté
        let precise = TripTracker.progress(for: journey, at: now, userLocation: off, userAccuracy: 15)
        XCTAssertEqual(precise.position, off)
        XCTAssertFalse(precise.positionIsEstimated)
        let coarse = TripTracker.progress(for: journey, at: now, userLocation: off, userAccuracy: 120)
        XCTAssertFalse(coarse.positionIsEstimated)
        XCTAssertLessThan(PolylineMath.distance(from: try XCTUnwrap(coarse.position), to: rer.path), 2, "recalé sur la voie")
        XCTAssertNotNil(TripTracker.progress(for: journey, at: now).speed)
    }
}
