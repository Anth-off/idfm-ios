import XCTest
@testable import LigneCore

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
        XCTAssertLessThan(try XCTUnwrap(progress.position).distance(to: try XCTUnwrap(stops[1].coordinate)), 60, "à quai à la bonne station")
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
        XCTAssertEqual(hold, .notBefore(legIndex: 1, stopIndex: 1, at: late.addingTimeInterval(10)))
        let held = journey.applying(hold)
        XCTAssertEqual(TripTracker.progress(for: held, at: late).nextStop?.id, stops[1].id, "pas encore arrivée")
        XCTAssertNil(observer.tick(now: late.addingTimeInterval(3), journey: held, legIndex: 1, riding: true, phase: .moving),
                     "pas de nouveau recalage avant la fin du pas de 10 s")
        // Au-delà de la limite, on laisse filer (un arrêt a pu nous échapper).
        XCTAssertNil(observer.tick(now: late.addingTimeInterval(600), journey: held, legIndex: 1, riding: true, phase: .moving))

        // À quai plus longtemps que prévu : elle ne repart pas tant que ça ne roule pas.
        var docked = RideObserver()
        _ = docked.handle(event(.moving, stops[0].departure), journey: journey, legIndex: 1, riding: true)
        _ = docked.handle(event(.stopped, stops[1].arrival), journey: journey, legIndex: 1, riding: true)
        let now = stops[1].departure.addingTimeInterval(30)
        XCTAssertEqual(docked.tick(now: now, journey: journey, legIndex: 1, riding: true, phase: .stopped),
                       .departed(legIndex: 1, stopIndex: 1, at: now.addingTimeInterval(10)))
    }

    func testBoardingIsConfirmedAfterTwentySecondsOfRiding() {
        var observer = RideObserver()
        let leave = metro.departure.addingTimeInterval(-50)   // rame plus tôt que prévu
        XCTAssertNil(observer.handle(event(.moving, leave), journey: journey, legIndex: 1, riding: false))
        XCTAssertNil(observer.tick(now: leave.addingTimeInterval(10), journey: journey, legIndex: 1, riding: false, phase: .moving))
        XCTAssertNil(observer.tick(now: leave.addingTimeInterval(21), journey: journey, legIndex: 1, riding: false, phase: .moving))
        XCTAssertEqual(observer.tick(now: leave.addingTimeInterval(26), journey: journey, legIndex: 1, riding: false, phase: .moving),
                       .departed(legIndex: 1, stopIndex: 0, at: leave))
        let boarded = journey.departed(legIndex: 1, stopIndex: 0, at: leave)
        XCTAssertEqual(TripTracker.progress(for: boarded, at: leave.addingTimeInterval(26)).phase, .riding)

        // Au terminus, le RER attend : des secousses 2 min avant l'heure ne sont pas un départ.
        var terminus = RideObserver()
        let rer = journey.legs[4]
        let jolts = rer.departure.addingTimeInterval(-120)
        XCTAssertNil(terminus.handle(event(.moving, jolts), journey: journey, legIndex: 4, riding: false))
        XCTAssertNil(terminus.tick(now: jolts.addingTimeInterval(40), journey: journey, legIndex: 4, riding: false, phase: .moving))

        // Un escalator : quelques secondes de vibrations puis plus rien.
        var escalator = RideObserver()
        _ = escalator.handle(event(.moving, leave), journey: journey, legIndex: 1, riding: false)
        _ = escalator.handle(event(.stopped, leave.addingTimeInterval(15)), journey: journey, legIndex: 1, riding: false)
        XCTAssertNil(escalator.tick(now: leave.addingTimeInterval(30), journey: journey, legIndex: 1, riding: false, phase: .stopped))
    }
}

final class ReplanThrottleTests: XCTestCase {
    func testSameRouteIsRecognised() throws {
        let journeys = try DemoService.decodeJourneys(Fixture.data("journeys"))
        XCTAssertTrue(journeys[0].isSameRoute(as: journeys[0].shifted(by: 60)))
        XCTAssertFalse(journeys[0].isSameRoute(as: journeys[0].shifted(by: 600)))
        XCTAssertFalse(journeys[0].isSameRoute(as: journeys[1]))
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

    /// Le cas de Saint-Michel : l'app croit encore au métro alors qu'on est déjà dans le RER.
    func testManualBoardingOfTheNextLineEndsThePreviousOne() {
        let metro = journey.legs[1]
        let now = metro.stops[2].departure.addingTimeInterval(20)   // l'app voit encore le métro à mi-chemin
        let updated = journey.boardedManually(legIndex: 4, at: now)
        XCTAssertLessThanOrEqual(updated.legs[1].arrival, now)
        XCTAssertEqual(updated.legs[4].departure, now, "RER pris plus tôt que prévu : parti maintenant")
        let progress = TripTracker.progress(for: updated, at: now.addingTimeInterval(5))
        XCTAssertEqual(progress.phase, .riding)
        XCTAssertEqual(progress.legIndex, 4)

        // Sur le quai, juste à l'heure : on garde l'horaire.
        let onTime = journey.legs[4].departure.addingTimeInterval(-30)
        let kept = journey.boardedManually(legIndex: 4, at: onTime)
        XCTAssertEqual(kept.legs[4].departure, journey.legs[4].departure)

        let alighted = journey.alightedManually(legIndex: 1, at: now)
        XCTAssertEqual(alighted.legs[1].arrival, now)
        XCTAssertNotEqual(TripTracker.progress(for: alighted, at: now.addingTimeInterval(1)).phase, .riding)
    }

    /// Recalé par le GPS sur un train plus tardif : la section d'avant ne redevient pas « en cours ».
    func testLaterTrainDetectedByGPSDoesNotReopenThePreviousLeg() {
        let rer = journey.legs[4]
        let now = rer.departure.addingTimeInterval(900)
        let updated = journey.boarding(legIndex: 4, shiftedBy: 900)
        XCTAssertLessThanOrEqual(updated.legs[1].arrival, updated.legs[4].departure)
        XCTAssertEqual(TripTracker.progress(for: updated, at: now.addingTimeInterval(30)).legIndex, 4)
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

final class PlatformTests2: XCTestCase {
    /// Le tracé commence au quai de départ : le quai s'étend quand même des deux côtés de la gare.
    func testPlatformIsCenteredOnTheStationAlongTheTrack() throws {
        let station = Coordinate(latitude: 48.9180, longitude: 2.3620)
        let path = (0...20).map { Coordinate(latitude: 48.9180 + 0.0004 * Double($0), longitude: 2.3620 + 0.0006 * Double($0)) }
        let platform = PolylineMath.platform(around: station, on: path, length: 225)
        let length = PolylineMath.cumulative(platform).last ?? 0
        XCTAssertEqual(length, 225, accuracy: 3)
        let first = try XCTUnwrap(platform.first), last = try XCTUnwrap(platform.last)
        XCTAssertEqual(first.distance(to: station), 112.5, accuracy: 3, "moitié derrière la gare")
        XCTAssertEqual(last.distance(to: station), 112.5, accuracy: 3, "moitié devant")
        XCTAssertGreaterThan(path[1].bearing(to: path[0]), 0)
        XCTAssertLessThan(abs(first.bearing(to: last) - path[0].bearing(to: path[1])), 1, "dans l'axe de la voie")
    }

    /// Le point PRIM d'une gare RER est au milieu du bâtiment, à 60 m des voies : le tracé n'y fait plus de crochet.
    func testStationsAreSnappedOnTheTrack() {
        let track = (0...60).map { Coordinate(latitude: 48.90, longitude: 2.30 + 0.0005 * Double($0)) }
        let stationA = Coordinate(latitude: 48.9005, longitude: 2.3051)   // ~55 m au nord de la voie
        let stationB = Coordinate(latitude: 48.8995, longitude: 2.3201)
        let cleaned = PathCleaner.clean(path: track, stops: [stationA, stationB])
        XCTAssertTrue(cleaned.allSatisfy { abs($0.latitude - 48.90) < 0.00002 }, "toujours sur la voie")
        XCTAssertLessThan(PathCleaner.snap(stationA, onto: track).distance(to: Coordinate(latitude: 48.90, longitude: 2.3051)), 2)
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
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .moving, walkingFor: 12, now: arrival.addingTimeInterval(-20)),
                       "levé avant l'arrêt, vers les portes : la rame roule encore")
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .unknown, walkingFor: 6, now: arrival),
                       "plus de mesure pendant qu'on marche : quelques pas ne disent pas qu'on est descendu")
        XCTAssertTrue(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .unknown, walkingFor: 22, now: arrival.addingTimeInterval(-20)),
                      "une vraie marche à l'heure d'arrivée : descendu")
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: last - 2, motion: .stopped, now: arrival))
        XCTAssertFalse(Alighting.byWalking(leg: metro, dockedStop: nil, motion: .stopped, now: arrival.addingTimeInterval(-400)))

        let quay = try XCTUnwrap(metro.alightingStop?.coordinate)
        XCTAssertTrue(Alighting.byGPS(leg: metro, next: journey.legs[2], position: quay, speed: 0.5, now: arrival.addingTimeInterval(-60)))
        XCTAssertFalse(Alighting.byGPS(leg: metro, next: journey.legs[2], position: quay, speed: 12, now: arrival))
        let first = try XCTUnwrap(metro.boardingStop?.coordinate)
        XCTAssertFalse(Alighting.byGPS(leg: metro, next: journey.legs[2], position: first, speed: 0, now: arrival))
    }

    func testDirectionFollowsThePath() throws {
        let path = [Coordinate(latitude: 48.85, longitude: 2.30), Coordinate(latitude: 48.85, longitude: 2.31),
                    Coordinate(latitude: 48.86, longitude: 2.31)]
        let east = try XCTUnwrap(PolylineMath.direction(at: Coordinate(latitude: 48.8501, longitude: 2.305), on: path))
        XCTAssertEqual(east.from.bearing(to: east.to), 90, accuracy: 2, "vers l'est sur le premier tronçon")
        let north = try XCTUnwrap(PolylineMath.direction(at: Coordinate(latitude: 48.859, longitude: 2.3101), on: path))
        XCTAssertEqual(north.from.bearing(to: north.to), 0, accuracy: 2, "vers le nord sur le second")
        let end = try XCTUnwrap(PolylineMath.direction(at: Coordinate(latitude: 48.87, longitude: 2.31), on: path))
        XCTAssertEqual(end.from.distance(to: end.to), 40, accuracy: 1, "en bout de tracé, le sens vient d'avant")
        XCTAssertNil(PolylineMath.direction(at: path[0], on: [path[0]]))
    }

    func testImpreciseGPSIsSnappedOnTheLine() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let rer = journey.legs[4]
        let now = rer.stops[0].departure.addingTimeInterval(60)
        let onTrack = try XCTUnwrap(PolylineMath.point(on: rer.path, fraction: 0.3))
        let off = Coordinate(latitude: onTrack.latitude + 0.0008, longitude: onTrack.longitude)  // ~90 m à côté
        let precise = TripTracker.progress(for: journey, at: now, userLocation: off, userAccuracy: 15)
        XCTAssertLessThan(PolylineMath.distance(from: try XCTUnwrap(precise.position), to: rer.path), 2,
                          "la rame est dessinée sur la voie, même avec un GPS précis")
        XCTAssertFalse(precise.positionIsEstimated)
        let coarse = TripTracker.progress(for: journey, at: now, userLocation: off, userAccuracy: 120)
        XCTAssertFalse(coarse.positionIsEstimated)
        XCTAssertLessThan(PolylineMath.distance(from: try XCTUnwrap(coarse.position), to: rer.path), 2, "recalé sur la voie")
        XCTAssertNotNil(TripTracker.progress(for: journey, at: now).speed)
    }
}

final class VoiceScriptTests: XCTestCase {
    func testSpokenSentences() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let metro = journey.legs[1]
        XCTAssertTrue(VoiceScript.time(metro.departure).contains(" h ") || VoiceScript.time(metro.departure).hasSuffix("heures"))
        XCTAssertEqual(VoiceScript.minutes(30), "moins d'une minute")
        XCTAssertEqual(VoiceScript.minutes(65), "1 minute")
        XCTAssertEqual(VoiceScript.minutes(300), "5 minutes")
        XCTAssertEqual(VoiceScript.line(try XCTUnwrap(metro.line)), "le métro 9")
        XCTAssertEqual(VoiceScript.line(try XCTUnwrap(journey.legs[4].line)), "le RER A")

        let start = VoiceScript.start(journey: journey, now: journey.departure)
        XCTAssertTrue(start.hasPrefix("C'est parti pour 14 Place Carpeaux."))
        XCTAssertTrue(start.contains("Prenez le métro 9 à Oberkampf"))

        let riding = TripTracker.progress(for: journey, at: metro.stops[2].departure.addingTimeInterval(20))
        XCTAssertEqual(VoiceScript.step(progress: riding, journey: journey, boarding: nil, now: metro.stops[2].departure),
                       "Vous êtes dans le métro 9. Descendez à Havre-Caumartin, dans 5 arrêts.")
        let last = try XCTUnwrap(metro.alightingStop)
        XCTAssertEqual(VoiceScript.docked(at: last, remaining: 0, isAlighting: true), "Havre-Caumartin. Descendez ici.")
        XCTAssertNil(VoiceScript.docked(at: metro.stops[1], remaining: 6, isAlighting: false), "pas de bavardage loin de la descente")
        XCTAssertEqual(VoiceScript.trainArriving(journey.legs[4]), "Le RER A arrive. Montez.")
        XCTAssertTrue(VoiceScript.arrivalChanged(journey, by: 300).hasPrefix("Retard de 5 minutes."))
        XCTAssertEqual(VoiceScript.spoken("RER B perturbé · travaux"), "RER B perturbé , travaux")
    }

    /// Les phrases préparées en ligne au départ (voix naturelles) : celles qui seront dites, sans heure qui bouge.
    func testPredictablePhrases() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let metro = journey.legs[1]
        let last = try XCTUnwrap(metro.alightingStop)
        let n = metro.stops.count
        let phrases = VoiceScript.predictable(for: journey)
        XCTAssertEqual(phrases.first, "Le métro 9 arrive. Montez.", "la première section d'abord")
        XCTAssertTrue(phrases.contains("Vous êtes dans le métro 9. Descendez à Havre-Caumartin, dans \(n - 1) arrêts."))
        XCTAssertTrue(phrases.contains(VoiceScript.docked(at: metro.stops[n - 2], remaining: 1, isAlighting: false) ?? "-"))
        XCTAssertTrue(phrases.contains(VoiceScript.docked(at: metro.stops[n - 4], remaining: 3, isAlighting: false) ?? "-"))
        XCTAssertTrue(phrases.contains("Prochain arrêt : Havre-Caumartin. Préparez-vous à descendre."))
        XCTAssertTrue(phrases.contains("Havre-Caumartin. Descendez ici."))
        XCTAssertTrue(phrases.contains("Le RER A arrive. Montez."))
        XCTAssertEqual(phrases.last, VoiceScript.arrived(journey))
        XCTAssertEqual(Set(phrases).count, phrases.count, "chaque phrase une seule fois")
        XCTAssertFalse(phrases.contains { $0.contains(" h ") || $0.contains("minute") }, "rien qui dépende de l'heure")

        // En français fun, la variante préparée est celle qui sera dite pendant le trajet.
        let seed = L10n.spokenSeed
        defer { L10n.use(language: "fr"); L10n.spokenSeed = seed }
        L10n.use(language: L10n.funIdentifier)
        L10n.spokenSeed = 42
        let fun = VoiceScript.predictable(for: journey)
        XCTAssertTrue(fun.contains(VoiceScript.nextIsAlighting(last)))
        XCTAssertTrue(fun.contains(VoiceScript.docked(at: last, remaining: 0, isAlighting: true) ?? "-"))
        XCTAssertTrue(fun.contains(VoiceScript.arrived(journey)))
    }
}

final class JourneyRecapTests: XCTestCase {
    func testRecap() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        XCTAssertEqual(LigneFormat.distance(84), "80 m")
        XCTAssertEqual(LigneFormat.distance(1234), "1,2 km")
        XCTAssertEqual(LigneFormat.distance(12_600), "13 km")
        XCTAssertEqual(LigneFormat.delay(185), "+3 min")
        XCTAssertEqual(LigneFormat.delay(-120), "−2 min")
        XCTAssertNil(LigneFormat.delay(20))

        let metro = journey.legs[1]
        XCTAssertEqual(metro.stopCount, 7)
        XCTAssertEqual(metro.intermediateStops.count, 6)
        XCTAssertGreaterThan(metro.distance, 2000)
        XCTAssertGreaterThan(journey.transitDistance, journey.walkingDistance)
        XCTAssertGreaterThanOrEqual(journey.waitingDuration, 0)

        let riding = TripTracker.progress(for: journey, at: metro.stops[2].departure.addingTimeInterval(20))
        XCTAssertEqual(riding.status(ofLeg: 0), .done)
        XCTAssertEqual(riding.status(ofLeg: 1), .current)
        XCTAssertEqual(riding.status(ofLeg: 4), .upcoming)
        let late = journey.delayed(by: 240, fromLeg: 1, stop: 3)
        XCTAssertEqual(late.legs[1].arrivalDelay, metro.arrivalDelay + 240, accuracy: 0.5)
    }
}

final class RouteStepsTests: XCTestCase {
    func testStepsReadLikeSentences() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let steps = RouteSteps.make(journey)
        // Départ à la station même : pas de marche au début.
        XCTAssertEqual(steps.map(\.kind), [.ride, .change, .ride, .walk, .arrive])
        XCTAssertEqual(steps[0].title, "Prenez le métro 9 direction Pont de Sèvres")
        XCTAssertTrue(steps[0].details[0].hasPrefix("Montez à Oberkampf · "))
        XCTAssertTrue(steps[0].details[1].hasPrefix("Descendez à Havre-Caumartin · "))
        XCTAssertTrue(steps[0].details[2].hasPrefix("7 arrêts · "))
        XCTAssertEqual(steps[1].title, "Changez à Havre-Caumartin")
        XCTAssertTrue(steps[1].details[0].contains("à pied vers le RER A à Auber"), steps[1].details[0])
        XCTAssertEqual(steps[2].title, "Prenez le RER A direction Saint-Germain-en-Laye")
        XCTAssertTrue(steps[2].details.contains { $0.contains("mission ZEMA") })
        XCTAssertTrue(steps[3].title.hasPrefix("Marchez jusqu'à "))
        XCTAssertEqual(steps.last?.title, "Arrivée à 14 Place Carpeaux")
        XCTAssertEqual(RouteSteps.oneLine(journey), "Métro 9 jusqu'à Havre-Caumartin, puis RER A jusqu'à La Défense")
    }
}

final class LineNameTests: XCTestCase {
    func testShuttleNamesAreShort() {
        let val = LineInfo(id: nil, code: "CDG VAL", mode: .other, modeName: "Orlyval, CDG VAL", colorHex: "6EC4E8", textColorHex: "FFFFFF", direction: "Terminal 1")
        XCTAssertEqual(val.displayName, "CDG VAL")
        let funiculaire = LineInfo(id: nil, code: "FUN", mode: .other, modeName: "Funiculaire", colorHex: "000000", textColorHex: "FFFFFF", direction: "")
        XCTAssertEqual(funiculaire.displayName, "Funiculaire FUN")
        XCTAssertEqual(TransitMode.rer.arrivedLabel, "Vous êtes à la gare")
        XCTAssertEqual(TransitMode.other.arrivedLabel, "Vous êtes à la station")
        XCTAssertEqual(TransitMode.bus.arrivedLabel, "Vous êtes à l'arrêt")
    }
}

final class RoadStateTests: XCTestCase {
    /// Bus vers le nord-est ; le voyageur part vers le sud-ouest dans le bus d'en face.
    func testRightBusWrongWayAndAtStop() {
        let base = Date(timeIntervalSince1970: 100_000)
        let stops = (0..<6).map { k in
            StopTime(id: "s\(k)", name: "Arrêt \(k)", coordinate: Coordinate(latitude: 48.95 + 0.004 * Double(k), longitude: 2.50 + 0.004 * Double(k)),
                     arrival: base + Double(k) * 90, departure: base + Double(k) * 90 + 20)
        }
        let line = LineInfo(id: nil, code: "27", mode: .bus, modeName: "Bus", colorHex: "662483", textColorHex: "FFFFFF", direction: "Zone Nord")
        let leg = Leg(id: "bus", kind: .transit, departure: base + 20, arrival: base + 470, from: nil, to: nil, line: line, stops: stops)

        XCTAssertEqual(OnBoard.roadState(leg: leg, position: stops[0].coordinate!, speed: 0, course: nil, walking: false), .atStop)
        // Au feu rouge, 1,2 km plus loin sur la ligne, près de l'arrêt 2, après avoir roulé.
        let ahead = Coordinate(latitude: 48.9581, longitude: 2.5079)
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: ahead, speed: 0, course: nil, walking: false, rodeRecently: true), .aboard(nearStop: 2))
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: ahead, speed: 9, course: 45, walking: false), .aboard(nearStop: 2), "en roulant")
        // Au même endroit, debout sans avoir roulé : on attend le bus à un autre arrêt de la ligne, on n'est pas dedans.
        XCTAssertNil(OnBoard.roadState(leg: leg, position: ahead, speed: 0, course: nil, walking: false))
        XCTAssertNil(OnBoard.roadState(leg: leg, position: ahead, speed: nil, course: nil, walking: false))
        // À 150 m du point de l'arrêt de montée (l'autre côté du carrefour), immobile : pas à bord non plus.
        let acrossJunction = Coordinate(latitude: 48.9512, longitude: 2.5012)
        XCTAssertGreaterThan(acrossJunction.distance(to: stops[0].coordinate!), TransitMode.bus.atStopTolerance + 60)
        XCTAssertNil(OnBoard.roadState(leg: leg, position: acrossJunction, speed: 0.3, course: nil, walking: false))
        // Dans l'autre sens : vers le sud-ouest, de plus en plus loin.
        let behind = Coordinate(latitude: 48.935, longitude: 2.485)
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: behind, speed: 9, course: 225, walking: false), .wrongWay)
        XCTAssertNotEqual(OnBoard.roadState(leg: leg, position: behind, speed: 9, course: nil, walking: false), .wrongWay, "sans cap, pas d'alerte")
        XCTAssertNil(OnBoard.roadState(leg: leg, position: behind, speed: 1.3, course: 225, walking: true), "à pied, on ne conclut rien")
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: behind, speed: 0, course: nil, walking: false), .elsewhere)
        // En bus, un tracé imprécis ne fait plus croire au bus raté.
        XCTAssertFalse(Missed.departure(of: leg, now: base + 200, position: ahead, speed: 0))
    }

    /// Car express sur l'autoroute : à 99 km/h entre la gare routière et la gare autoroutière, à des
    /// kilomètres de tout arrêt, dans le bon sens. L'app le comparait au premier arrêt après la montée, déjà loin
    /// derrière, et criait au mauvais sens.
    func testExpressCoachBetweenFarStopsIsNotGoingTheWrongWay() {
        let base = Date(timeIntervalSince1970: 200_000)
        func stop(_ k: Int, _ name: String, _ lat: Double, _ lon: Double, _ minutes: Double) -> StopTime {
            StopTime(id: "s\(k)", name: name, coordinate: Coordinate(latitude: lat, longitude: lon),
                     arrival: base + minutes * 60, departure: base + minutes * 60)
        }
        let stops = [
            stop(0, "Gare Routière", 48.5296, 2.9168, 0),
            stop(1, "Zone d'Activités", 48.5420, 2.9300, 4),
            stop(2, "Gare Autoroutière", 48.6190, 3.0350, 25),
            stop(3, "Gare de Valfleury - Bellerive", 48.7253, 3.1593, 40),
        ]
        let line = LineInfo(id: nil, code: "12", mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Gare de Valfleury - Bellerive")
        let leg = Leg(id: "12", kind: .transit, departure: base, arrival: base + 2400, from: nil, to: nil, line: line, stops: stops)

        // Sur l'autoroute, 4 km après la zone d'activités, cap au nord-est.
        let highway = Coordinate(latitude: 48.5650, longitude: 2.9700)
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: highway, speed: 27.5, course: 40, walking: false), .aboard(nearStop: nil))
        // L'autoroute s'écarte de la ligne droite entre deux arrêts : pas d'alerte non plus, on va vers le terminus.
        let detour = Coordinate(latitude: 48.5500, longitude: 3.0250)
        XCTAssertNotEqual(OnBoard.roadState(leg: leg, position: detour, speed: 27.5, course: 20, walking: false), .wrongWay)
        // Mais parti dans l'autre sens depuis la gare routière, vers le sud-ouest : toujours l'alerte.
        let southWest = Coordinate(latitude: 48.5000, longitude: 2.8800)
        XCTAssertEqual(OnBoard.roadState(leg: leg, position: southWest, speed: 22, course: 220, walking: false), .wrongWay)
    }
}

final class RailDirectionTests: XCTestCase {
    /// En RER, le sens se juge le long de la voie, même quand elle s'éloigne d'abord de la gare suivante.
    func testDirectionAlongTheTrack() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let rer = journey.legs[4]
        let cum = PolylineMath.cumulative(rer.path)
        let along = (cum.last ?? 0) * 0.4
        let here = try XCTUnwrap(PolylineMath.point(on: rer.path, cumulative: cum, at: along))
        let a = try XCTUnwrap(PolylineMath.point(on: rer.path, cumulative: cum, at: along - 40))
        let b = try XCTUnwrap(PolylineMath.point(on: rer.path, cumulative: cum, at: along + 40))
        let forward = a.bearing(to: b)
        XCTAssertEqual(OnBoard.headingAgainst(leg: rer, position: here, course: forward, speed: 20), false)
        XCTAssertEqual(OnBoard.headingAgainst(leg: rer, position: here, course: (forward + 180).truncatingRemainder(dividingBy: 360), speed: 20), true)
        XCTAssertNil(OnBoard.headingAgainst(leg: rer, position: here, course: forward, speed: 2), "trop lent pour juger")
    }
}

final class AuditTests: XCTestCase {
    /// Bon GPS sur la voie : « N arrêts » suit la rame réelle, pas l'horaire en retard sur elle.
    func testStopsRemainingFollowAccurateGPS() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let metro = journey.legs[1]
        let now = metro.stops[1].departure.addingTimeInterval(10)    // l'horaire : entre 1 et 2
        let atThird = try XCTUnwrap(metro.stops[3].coordinate)
        let byTime = TripTracker.progress(for: journey, at: now)
        XCTAssertEqual(byTime.stopsRemaining, metro.stops.count - 2)
        let byGPS = TripTracker.progress(for: journey, at: now, userLocation: atThird, userAccuracy: 10)
        XCTAssertEqual(byGPS.stopsRemaining, metro.stops.count - 1 - 3)
        XCTAssertEqual(byGPS.nextStop?.id, metro.stops[4].id)
        let coarse = TripTracker.progress(for: journey, at: now, userLocation: atThird, userAccuracy: 120)
        XCTAssertEqual(coarse.stopsRemaining, byTime.stopsRemaining, "GPS imprécis : on garde l'horaire")
    }

    /// Le temps réel avance la rame à partir d'un arrêt : les horaires restent dans l'ordre.
    func testEarlierRealtimeKeepsStopsInOrder() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let earlier = journey.delayed(by: -300, fromLeg: 1, stop: 3)
        let stops = earlier.legs[1].stops
        for (a, b) in zip(stops, stops.dropFirst()) {
            XCTAssertLessThanOrEqual(a.departure, b.arrival)
        }
    }

    /// Recalcul depuis la rame : si le nouvel itinéraire continue dans la même rame, une seule section.
    func testSplicingTheSameTrainGivesOneLeg() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let rer = journey.legs[4]
        let next = rer.stops[2]
        var continued = rer
        continued.stops = Array(rer.stops[2...])
        continued.departure = next.departure
        continued.id = "suite"
        let tail = Array(journey.legs[5...])
        let proposal = Journey(id: "p", departure: next.departure, arrival: journey.arrival, transfers: 0, walkingDuration: 0,
                               fareCents: nil, status: nil, legs: [continued] + tail)
        let spliced = journey.splicing(ride: rer, upToStop: 2, then: proposal)
        XCTAssertEqual(spliced.transitLegs.count, 1, "pas « RER A puis RER A »")
        XCTAssertEqual(spliced.transitLegs[0].stops.map(\.id), rer.stops.map(\.id))
        XCTAssertEqual(spliced.transitLegs[0].arrival, rer.arrival)
    }
}

/// Métro, tram, navettes : on monte dans la rame qui vient. Le trajet suit cette rame-là, pas celle
/// de l'itinéraire (le bug de la ligne 4 : l'app avait une rame, 2 minutes, de retard sur la vraie).
final class FrequentServiceTests: XCTestCase {
    private let metro = LineInfo(id: "line:IDFM:C01374", code: "4", mode: .metro, modeName: "Métro", colorHex: "BE418D", textColorHex: "FFFFFF",
                                 direction: "Bagneux - Lucie Aubrac (Bagneux)")
    private let t0 = Date(timeIntervalSince1970: 80_000)

    private func passage(_ offset: TimeInterval, to direction: String = "Bagneux - Lucie Aubrac (Bagneux)") -> Departure {
        var line = metro
        line.direction = direction
        return Departure(time: t0 + offset, baseTime: nil, direction: line.shortDirection, line: line,
                         stopPointID: nil, isRealtime: true)
    }

    func testFrequentModes() {
        XCTAssertTrue(TransitMode.metro.isFrequent)
        XCTAssertTrue(TransitMode.tram.isFrequent)
        XCTAssertTrue(TransitMode.cable.isFrequent)
        XCTAssertTrue(TransitMode.other.isFrequent, "CDGVAL, Orlyval")
        XCTAssertFalse(TransitMode.rer.isFrequent)
        XCTAssertFalse(TransitMode.train.isFrequent)
        XCTAssertFalse(TransitMode.bus.isFrequent)
        XCTAssertEqual(RideObserver.earlyBoarding(.metro), 180)
        XCTAssertEqual(RideObserver.earlyBoarding(.rer), 45)
    }

    /// En route : l'arrivée annoncée la plus proche de notre estimation, dans notre sens.
    func testNearestPassageFollowsOurTrain() {
        let arrivals = [passage(-150), passage(5, to: "Porte de Clignancourt (Paris)"), passage(40), passage(190)]
        let match = Realtime.nearestPassage(to: t0, line: metro, in: arrivals)
        XCTAssertEqual(match?.time, t0 + 40, "pas la rame d'en face, même plus proche")
    }

    /// Notre rame est arrivée (elle n'est plus annoncée) : la suivante, une rame plus loin, n'est pas la nôtre.
    func testNearestPassageNeverJumpsToTheNextTrain() {
        let arrivals = [passage(150), passage(300), passage(450)]
        XCTAssertNil(Realtime.nearestPassage(to: t0, line: metro, in: arrivals))
        // Même à 90 s, si les rames passent toutes les 2 min 30 : trop près de l'écart entre deux rames.
        XCTAssertNil(Realtime.nearestPassage(to: t0, line: metro, in: [passage(90), passage(240)]))
        // Une seule rame annoncée : jamais plus de 2 min 30 d'écart.
        XCTAssertEqual(Realtime.nearestPassage(to: t0, line: metro, in: [passage(100)])?.time, t0 + 100)
        XCTAssertNil(Realtime.nearestPassage(to: t0, line: metro, in: [passage(200)]))
    }

    /// La même rame annoncée deux fois (à quelques secondes) n'est pas une voisine.
    func testDuplicateAnnouncementIsNotANeighbour() {
        let arrivals = [passage(30), passage(38), passage(200)]
        XCTAssertEqual(Realtime.nearestPassage(to: t0, line: metro, in: arrivals)?.time, t0 + 30)
    }

    /// Sur le quai : la rame qui entre en station (ou y est encore), pas la suivante ; dans notre sens.
    func testFirstCatchableTrain() {
        let departures = [passage(-40), passage(5, to: "Porte de Clignancourt (Paris)"), passage(10), passage(160)]
        XCTAssertEqual(Realtime.firstCatchable(after: t0 - 20, line: metro, in: departures)?.time, t0 + 10)
        XCTAssertEqual(Realtime.firstCatchable(after: t0 + 40, line: metro, in: departures)?.time, t0 + 160,
                       "encore en chemin : la rame d'après")
        XCTAssertNil(Realtime.firstCatchable(after: t0 + 600, line: metro, in: departures))
    }

    /// On peut monter une fois la marche (ou la ligne d'avant) finie, jamais avant maintenant.
    func testReadyTimeFollowsThePreviousLeg() {
        let walk = Leg(id: "walk", kind: .walk, departure: t0, arrival: t0 + 300, from: nil, to: nil)
        let wait = Leg(id: "wait", kind: .wait, departure: t0 + 300, arrival: t0 + 420, from: nil, to: nil)
        let ride = Leg(id: "m4", kind: .transit, departure: t0 + 420, arrival: t0 + 1200, from: nil, to: nil, line: metro)
        let journey = Journey(id: "j", departure: t0, arrival: t0 + 1200, transfers: 0, walkingDuration: 300,
                              fareCents: nil, status: nil, legs: [walk, wait, ride])
        XCTAssertEqual(journey.readyTime(forLeg: 2, now: t0), t0 + 300, "fin de la marche, pas de l'attente prévue")
        XCTAssertEqual(journey.readyTime(forLeg: 2, now: t0 + 360), t0 + 360)
        XCTAssertEqual(journey.readyTime(forLeg: 0, now: t0), t0)
    }

    func testWalkingTime() {
        let quay = Coordinate(latitude: 48.8530, longitude: 2.3470)
        let here = Coordinate(latitude: 48.8575, longitude: 2.3470)
        let distance = here.distance(to: quay)
        XCTAssertEqual(Missed.walkingTime(from: here, to: quay, tolerance: 70), (distance - 70) * 1.3 / 1.25, accuracy: 0.01)
        XCTAssertEqual(Missed.walkingTime(from: quay, to: quay, tolerance: 70), 0)
        XCTAssertTrue(Missed.walkingRisk(from: here, to: quay, tolerance: 70, departure: t0 + 300, now: t0))
        XCTAssertFalse(Missed.walkingRisk(from: here, to: quay, tolerance: 70, departure: t0 + 600, now: t0))
    }
}

final class BoardingRetimeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 90_000)

    private func journey() -> Journey {
        let line = LineInfo(id: "line:IDFM:C01374", code: "4", mode: .metro, modeName: "Métro", colorHex: "BE418D", textColorHex: "FFFFFF",
                            direction: "Bagneux - Lucie Aubrac")
        let stops = [
            StopTime(id: "a", name: "Châtelet", coordinate: Coordinate(latitude: 48.8590, longitude: 2.3470), arrival: t0 + 420, departure: t0 + 420),
            StopTime(id: "b", name: "Cité", coordinate: Coordinate(latitude: 48.8553, longitude: 2.3470), arrival: t0 + 500, departure: t0 + 520),
            StopTime(id: "c", name: "Odéon", coordinate: Coordinate(latitude: 48.8520, longitude: 2.3389), arrival: t0 + 640, departure: t0 + 660),
        ]
        let walk = Leg(id: "walk", kind: .walk, departure: t0, arrival: t0 + 300, from: nil, to: nil)
        let wait = Leg(id: "wait", kind: .wait, departure: t0 + 300, arrival: t0 + 420, from: nil, to: nil)
        let ride = Leg(id: "m4", kind: .transit, departure: t0 + 420, arrival: t0 + 640, from: nil, to: nil, line: line, stops: stops)
        return Journey(id: "j", departure: t0, arrival: t0 + 640, transfers: 0, walkingDuration: 300, fareCents: nil, status: nil,
                       legs: [walk, wait, ride])
    }

    /// Au métro, la rame d'avant entre en station : on la prend, l'attente prévue au quai s'arrête là.
    func testEarlierTrainShortensTheWait() {
        let earlier = journey().boardingRetimed(legIndex: 2, departingAt: t0 + 330)
        XCTAssertEqual(earlier.legs[2].departure, t0 + 330)
        XCTAssertEqual(earlier.legs[2].stops[2].arrival, t0 + 550)
        XCTAssertLessThanOrEqual(earlier.legs[1].arrival, t0 + 330, "l'attente ne dure pas après le départ")
        XCTAssertEqual(earlier.arrival, t0 + 550)
        let progress = TripTracker.progress(for: earlier, at: t0 + 340)
        XCTAssertEqual(progress.phase, .riding, "la rame est partie avec nous")
    }

    func testLaterTrainKeepsTheWaitAndDelaysTheArrival() {
        let later = journey().boardingRetimed(legIndex: 2, departingAt: t0 + 570)
        XCTAssertEqual(later.legs[2].departure, t0 + 570)
        XCTAssertEqual(later.arrival, t0 + 790)
        XCTAssertEqual(later.legs[1].arrival, t0 + 420)
        XCTAssertEqual(TripTracker.progress(for: later, at: t0 + 500).phase, .waiting)
    }

    /// Préchargement de la carte : le long du métro (souterrain), pas de la marche.
    func testMapPrefetchFollowsUndergroundLines() {
        let points = MapPrefetch.points(for: journey(), spacing: 200)
        XCTAssertGreaterThanOrEqual(points.count, 3)
        XCTAssertEqual(MapPrefetch.points(for: journey(), spacing: 50, limit: 5).count, 5)
        var bus = journey()
        bus.legs[2].line?.mode = .bus
        XCTAssertTrue(MapPrefetch.points(for: bus).isEmpty, "en surface, le réseau suffit")
    }
}

/// Grands gestes ou marche (photo, sortir l'iPhone de la poche) : les capteurs s'interrompent. Après, ni « à quai »
/// figé, ni rame ramenée en arrière (le bug « sous terre, rien ne marche »).
final class SensorGapTests: XCTestCase {
    var journey: Journey!
    var metro: Leg { journey.legs[1] }

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    func testLongHandlingForgetsTheTrainState() throws {
        let detector = TrainMotionDetector()
        var ride = RideSimulator(time: Date(timeIntervalSince1970: 0))
        detector.assume(.stopped, since: ride.time)
        ride.feed(detector, seconds: 15, vibration: 0.1)                          // à quai
        let handlingStart = ride.time
        ride.feed(detector, seconds: 30, vibration: 1.5, rotation: 3)             // 30 s de grands gestes
        XCTAssertEqual(detector.phase, .unknown, "la rame a pu partir entre-temps")
        ride.depart(detector, push: 0.8)                                          // reposé : la rame accélère
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving])
        XCTAssertEqual(try XCTUnwrap(events.first?.gapStart).timeIntervalSince(handlingStart), 0, accuracy: 1)
        ride.run(detector, seconds: 30)
        _ = ride.arrive(detector, quay: 8)                                        // puis s'arrête
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.stopped])

        // Un coup d'œil (1,5 s) ne fait rien oublier.
        ride.feed(detector, seconds: 1.5, vibration: 1.5, rotation: 3)
        ride.feed(detector, seconds: 6, vibration: 0.1)
        XCTAssertEqual(detector.phase, .stopped)
        XCTAssertTrue(detector.drainEvents().isEmpty)
    }

    func testAfterHandlingTheTrainIsNotPulledBack() throws {
        var observer = RideObserver()
        let stops = metro.stops
        XCTAssertGreaterThanOrEqual(stops.count, 5)
        var update = observer.handle(TrainMotionEvent(kind: .moving, at: stops[0].departure), journey: journey, legIndex: 1, riding: true)
        journey = journey.applying(try XCTUnwrap(update))
        update = observer.handle(TrainMotionEvent(kind: .stopped, at: stops[1].arrival), journey: journey, legIndex: 1, riding: true)
        journey = journey.applying(try XCTUnwrap(update))
        XCTAssertEqual(observer.dockedStop(in: journey.legs[1])?.id, stops[1].id)

        // En main de la station 1 à la station 3 ; reposé en marche : pas « reparti de la station 1 » maintenant.
        let gapStart = journey.legs[1].stops[1].arrival.addingTimeInterval(5)
        let resumed = journey.legs[1].stops[3].departure.addingTimeInterval(20)
        XCTAssertNil(observer.handle(TrainMotionEvent(kind: .moving, at: resumed, gapStart: gapStart), journey: journey, legIndex: 1, riding: true))
        XCTAssertNil(observer.dockedStop(in: journey.legs[1]), "plus « à quai » à la station 1")

        // L'arrêt suivant se compte d'après l'horaire : la station 4.
        let docked = journey.legs[1].stops[4].arrival.addingTimeInterval(10)
        update = observer.handle(TrainMotionEvent(kind: .stopped, at: docked), journey: journey, legIndex: 1, riding: true)
        XCTAssertEqual(update, .docked(legIndex: 1, stopIndex: 4, at: docked))
    }

    /// Arrêtée pendant l'interruption, à l'heure prévue : l'horaire n'est pas décalé d'un cran.
    func testStopSeenAfterHandlingKeepsTheScheduledArrival() {
        var observer = RideObserver()
        let stops = metro.stops
        let gapStart = stops[1].departure.addingTimeInterval(10)
        let resumed = stops[2].arrival.addingTimeInterval(3)
        let update = observer.handle(TrainMotionEvent(kind: .stopped, at: resumed, gapStart: gapStart), journey: journey, legIndex: 1, riding: true)
        XCTAssertEqual(update, .docked(legIndex: 1, stopIndex: 2, at: stops[2].arrival))
    }

    /// Sur le quai, iPhone en main ; la rame part à l'heure pendant ce temps : départ à l'heure prévue.
    func testBoardingDuringHandlingKeepsTheScheduledDeparture() {
        var observer = RideObserver()
        let departure = metro.departure
        let resumed = departure.addingTimeInterval(50)
        XCTAssertNil(observer.handle(TrainMotionEvent(kind: .moving, at: resumed, gapStart: departure.addingTimeInterval(-40)),
                                     journey: journey, legIndex: 1, riding: false))
        let update = observer.tick(now: resumed.addingTimeInterval(26), journey: journey, legIndex: 1, riding: false, phase: .moving)
        XCTAssertEqual(update, .departed(legIndex: 1, stopIndex: 0, at: departure))
    }
}

/// Sous terre, les positions Wi-Fi ou antennes des stations : la rame est là, même iPhone en main.
final class StationFixTests: XCTestCase {
    var journey: Journey!
    var metro: Leg { journey.legs[1] }

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    private func near(_ k: Int, east meters: Double = 30) throws -> Coordinate {
        let c = try XCTUnwrap(metro.stops[k].coordinate)
        return Coordinate(latitude: c.latitude, longitude: c.longitude + meters / 73_000)
    }

    func testANewStationReanchorsTheTrain() throws {
        var tracker = StationFixTracker()
        let stops = metro.stops
        // Sur le quai de départ : position collée à la gare, ignorée.
        let t0 = stops[0].departure
        XCTAssertNil(tracker.observe(fix: try near(0), accuracy: 40, at: t0, journey: journey, legIndex: 1, now: t0))
        XCTAssertNil(tracker.observe(fix: try near(0, east: 35), accuracy: 40, at: t0 + 30, journey: journey, legIndex: 1, now: t0 + 30))

        // La rame a 70 s de retard : la position saute sur la station 1.
        let t1 = stops[1].arrival.addingTimeInterval(70)
        let update = tracker.observe(fix: try near(1), accuracy: 45, at: t1, journey: journey, legIndex: 1, now: t1 + 1)
        XCTAssertEqual(update, .docked(legIndex: 1, stopIndex: 1, at: t1))
        XCTAssertEqual(tracker.station, 1)

        // La position reste collée à la station 1 pendant que la rame roule : rien.
        XCTAssertNil(tracker.observe(fix: try near(1, east: 40), accuracy: 45, at: t1 + 60, journey: journey, legIndex: 1, now: t1 + 60))
        // Retour en arrière : jamais.
        XCTAssertNil(tracker.observe(fix: try near(0), accuracy: 40, at: t1 + 70, journey: journey, legIndex: 1, now: t1 + 70))
    }

    func testOnTimeStationChangesNothingAndBigJumpsNeedConfirmation() throws {
        var tracker = StationFixTracker()
        let stops = metro.stops
        _ = tracker.observe(fix: try near(0), accuracy: 40, at: stops[0].departure, journey: journey, legIndex: 1, now: stops[0].departure)
        // À l'heure à la station 1 : reconnue, mais rien à recaler.
        let t1 = stops[1].arrival.addingTimeInterval(10)
        XCTAssertNil(tracker.observe(fix: try near(1), accuracy: 40, at: t1, journey: journey, legIndex: 1, now: t1))
        XCTAssertEqual(tracker.station, 1)

        // Station 4 vue près de 4 min plus tôt que prévu : on attend une deuxième position.
        let t4 = t1.addingTimeInterval(15)
        XCTAssertGreaterThan(stops[4].arrival.timeIntervalSince(t4), 150)
        XCTAssertNil(tracker.observe(fix: try near(4), accuracy: 40, at: t4, journey: journey, legIndex: 1, now: t4))
        let update = tracker.observe(fix: try near(4, east: 10), accuracy: 40, at: t4 + 8, journey: journey, legIndex: 1, now: t4 + 8)
        XCTAssertEqual(update, .docked(legIndex: 1, stopIndex: 4, at: t4 + 8))
    }

    func testImpreciseOrAmbiguousFixesAreIgnored() throws {
        XCTAssertNil(StationFixTracker.station(near: try near(2), accuracy: 900, in: metro), "antenne à ± 900 m")
        XCTAssertEqual(StationFixTracker.station(near: try near(2), accuracy: 50, in: metro), 2)
        let a = try XCTUnwrap(metro.stops[1].coordinate), b = try XCTUnwrap(metro.stops[2].coordinate)
        let between = Coordinate(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
        XCTAssertNil(StationFixTracker.station(near: between, accuracy: 50, in: metro), "entre deux stations")
    }
}

/// Guidage lancé à 14:38 pour un métro prévu à 15:02:50 (calé sur le RER qui suit) : l'app avait pris la rame de
/// 14:38:55 et vous croyait en route alors que vous marchiez dans les couloirs.
final class EarlyStartTests: XCTestCase {
    private let line = LineInfo(id: "line:IDFM:C01375", code: "5", mode: .metro, modeName: "Métro", colorHex: "FF7E2E", textColorHex: "000000",
                                direction: "Bobigny - Pablo Picasso")

    private func at(_ h: Int, _ m: Int, _ s: Int = 0) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 3; c.hour = h; c.minute = m; c.second = s
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = NavitiaDate.timeZone
        return cal.date(from: c)!
    }

    private func passage(_ date: Date) -> Departure {
        Departure(time: date, baseTime: nil, direction: line.shortDirection, line: line, stopPointID: nil, isRealtime: true)
    }

    func testEarlyStartKeepsThePlannedTrain() {
        let planned = at(15, 2, 50)
        let now = at(14, 38, 40)
        let soon = [at(14, 38, 55), at(14, 42), at(14, 46), at(14, 50)].map(passage)
        XCTAssertNil(Realtime.catchableTrain(planned: planned, readyAt: now, line: line, in: soon), "pas la rame de 14:38:55")
        let later = (soon + [at(15, 1), at(15, 4)].map(passage))
        XCTAssertEqual(Realtime.catchableTrain(planned: planned, readyAt: now, line: line, in: later)?.time, at(15, 1),
                       "une vraie rame proche de l'heure prévue")
    }

    func testLateOrOnTimeTakesTheNextTrain() {
        let planned = at(15, 2, 50)
        let passages = [at(15, 1), at(15, 4), at(15, 7)].map(passage)
        XCTAssertEqual(Realtime.catchableTrain(planned: planned, readyAt: at(15, 2, 30), line: line, in: passages)?.time, at(15, 4))
        XCTAssertEqual(Realtime.catchableTrain(planned: planned, readyAt: at(15, 5), line: line, in: passages)?.time, at(15, 7), "en retard : la suivante")
    }
}

/// Situations tirées d'un journal de trajet (métro puis RER), rejouées sur un trajet type.
final class JournalFixTests: XCTestCase {
    var journey: Journey!

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    /// Saint-Marcel : départ de Campo-Formio vu 25 s en retard (iPhone en main), arrêt 10 s plus tard
    /// pile à l'heure prévue de la station suivante : c'est elle, pas un arrêt en pleine voie.
    func testLateDepartureDoesNotHideTheNextStation() {
        var observer = RideObserver()
        let metro = journey.legs[1]
        let stops = metro.stops
        let late = stops[2].arrival.addingTimeInterval(-10)
        observer.sync(legID: metro.id, stopIndex: 1, departedAt: late)
        let at = stops[2].arrival.addingTimeInterval(-3)
        XCTAssertEqual(observer.handle(TrainMotionEvent(kind: .stopped, at: at), journey: journey, legIndex: 1, riding: true),
                       .docked(legIndex: 1, stopIndex: 2, at: at))
        // Mais 10 s après un départ, loin de l'heure prévue d'une station : un arrêt au signal.
        var other = RideObserver()
        let early = stops[1].departure
        other.sync(legID: metro.id, stopIndex: 1, departedAt: early)
        XCTAssertNil(other.handle(TrainMotionEvent(kind: .stopped, at: early.addingTimeInterval(10)), journey: journey, legIndex: 1, riding: true))
    }

    /// RER entre deux gares parisiennes : 2 min 40 prévues, 1 min 38 en vrai. À 55 % du temps prévu,
    /// un RER est à la station ; un métro, lui, est encore arrêté en pleine voie.
    func testPaddedRERScheduleStillCountsTheStation() throws {
        let index = try XCTUnwrap(journey.legs.firstIndex { $0.line?.mode == .rer })
        let rer = journey.legs[index]
        XCTAssertGreaterThanOrEqual(rer.stops.count, 2)
        let run = rer.stops[1].arrival.timeIntervalSince(rer.stops[0].departure)
        let at = rer.stops[0].departure.addingTimeInterval(run * 0.55)
        var observer = RideObserver()
        observer.sync(legID: rer.id, stopIndex: 0, departedAt: rer.stops[0].departure)
        XCTAssertEqual(observer.handle(TrainMotionEvent(kind: .stopped, at: at), journey: journey, legIndex: index, riding: true),
                       .docked(legIndex: index, stopIndex: 1, at: at))
        XCTAssertEqual(RideObserver.inBetweenRatio(.metro), 0.65)
        XCTAssertEqual(RideObserver.inBetweenRatio(.rer), 0.5)
    }

    /// Un geste (1,5 s) au moment où la rame part : le départ reste daté à son vrai début.
    func testGlanceDuringDepartureKeepsTheDepartureTime() throws {
        let detector = TrainMotionDetector()
        var ride = RideSimulator(time: Date(timeIntervalSince1970: 0))
        detector.assume(.stopped, since: ride.time)
        ride.feed(detector, seconds: 15, vibration: 0.1)
        let departure = ride.time
        ride.feed(detector, seconds: 0.5, vibration: 0.4) { t in 2 * t }
        ride.feed(detector, seconds: 1.5, vibration: 1.5, rotation: 3) { _ in 1 }
        ride.feed(detector, seconds: 12, vibration: 0.4) { _ in 1 }
        let moving = try XCTUnwrap(detector.drainEvents().first { $0.kind == .moving })
        XCTAssertNil(moving.gapStart, "coup d'œil : pas une coupure")
        XCTAssertEqual(moving.at.timeIntervalSince(departure), 0, accuracy: 3, "départ daté avant le coup d'œil")
    }
}

extension JournalFixTests {
    /// Métro aérien : la rame roule à 11 m/s à 200 m de la station ; l'horaire la voyait
    /// arrivée 4 s plus tôt. Elle ne peut pas y être avant une vingtaine de secondes.
    func testGPSSeesTheTrainStillRunningBeforeTheStop() throws {
        let metro = journey.legs[1]
        let last = metro.stops.count - 1
        let stop = try XCTUnwrap(metro.stops[last].coordinate)
        let previous = try XCTUnwrap(metro.stops[last - 1].coordinate)
        // Un point de la ligne à ~200 m avant l'arrêt de descente (entre les deux dernières stations).
        let track = metro.path.count >= 2 ? metro.path : metro.stops.compactMap(\.coordinate)
        let cum = PolylineMath.cumulative(track)
        let stopAlong = PolylineMath.project(stop, onto: track, cumulative: cum)
        let before = try XCTUnwrap(PolylineMath.point(on: track, cumulative: cum, at: stopAlong - 200))
        XCTAssertLessThan(before.distance(to: previous) + before.distance(to: stop), previous.distance(to: stop) + 150)
        let now = metro.arrival.addingTimeInterval(4)
        let eta = try XCTUnwrap(Alighting.earliestArrival(leg: metro, position: before, accuracy: 14, speed: 11, now: now))
        XCTAssertEqual(eta.timeIntervalSince(now), (200.0 - 0.4 * 90) / 11 + 11.0 / 2, accuracy: 2, "au plus tôt : voiture de queue")

        XCTAssertNil(Alighting.earliestArrival(leg: metro, position: stop, accuracy: 14, speed: 4, now: now), "à quai")
        XCTAssertNil(Alighting.earliestArrival(leg: metro, position: before, accuracy: 14, speed: 1, now: now), "à pied")
        XCTAssertNil(Alighting.earliestArrival(leg: metro, position: before, accuracy: 300, speed: 11, now: now), "GPS imprécis")
    }

    /// Bus arrêté à l'arrêt d'avant, à 450 m de celui où descendre, alors que l'horaire le voyait arrivé.
    /// Même à l'arrêt, il n'y sera pas avant d'avoir roulé jusque-là.
    func testGPSSeesTheVehicleStoppedWellBeforeTheStop() throws {
        let metro = journey.legs[1]
        let last = metro.stops.count - 1
        let stop = try XCTUnwrap(metro.stops[last].coordinate)
        let track = metro.path.count >= 2 ? metro.path : metro.stops.compactMap(\.coordinate)
        let cum = PolylineMath.cumulative(track)
        let stopAlong = PolylineMath.project(stop, onto: track, cumulative: cum)
        let before = try XCTUnwrap(PolylineMath.point(on: track, cumulative: cum, at: stopAlong - 450))
        let now = metro.arrival.addingTimeInterval(4)
        let eta = try XCTUnwrap(Alighting.stillBefore(leg: metro, position: before, accuracy: 8, now: now))
        XCTAssertEqual(eta.timeIntervalSince(now), 450.0 / 22, accuracy: 3, "au plus tôt, à la vitesse maximale")

        let near = try XCTUnwrap(PolylineMath.point(on: track, cumulative: cum, at: stopAlong - 60))
        XCTAssertNil(Alighting.stillBefore(leg: metro, position: near, accuracy: 8, now: now), "presque à quai")
        XCTAssertNil(Alighting.stillBefore(leg: metro, position: before, accuracy: 120, now: now), "GPS imprécis")
        let aside = Coordinate(latitude: before.latitude + 0.004, longitude: before.longitude)
        XCTAssertNil(Alighting.stillBefore(leg: metro, position: aside, accuracy: 8, now: now), "loin de la ligne")
    }
}

/// « Recalculer » dans le RER avant son terminus : la rame continue, on garde la sienne (pas celle d'1 h plus tard).
final class ReplanContinuationTests: XCTestCase {
    private let rerC = LineInfo(id: "line:IDFM:C01727", code: "C", mode: .rer, modeName: "RER", colorHex: "F3D311", textColorHex: "000000", direction: "Bois-Joli")
    private let bus = LineInfo(id: "bus:1", code: "17", mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Bois-Joli")
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func stop(_ id: String, _ name: String, _ arrival: TimeInterval, _ departure: TimeInterval) -> StopTime {
        StopTime(id: id, name: name, coordinate: nil, arrival: t0 + arrival, departure: t0 + departure)
    }

    private func journey(_ id: String, line: LineInfo, from: String, departure: TimeInterval, arrival: TimeInterval) -> Journey {
        let stops = [stop("sp:\(from)", from, departure, departure), stop("sp:boisjoli", "Bois-Joli", arrival, arrival)]
        let leg = Leg(id: "\(id)-leg", kind: .transit, departure: t0 + departure, arrival: t0 + arrival, from: nil, to: nil, line: line, stops: stops)
        return Journey(id: id, departure: t0 + departure, arrival: t0 + arrival, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
    }

    func testKeepsOurTrainEvenIfTheScheduleRanLate() throws {
        // Notre RER : à Bellefond à 0 s (horaire recalé), départ à 40 s ; IDFM le fait partir à 10 s.
        let ride = Leg(id: "ride", kind: .transit, departure: t0 - 600, arrival: t0 + 400, from: nil, to: nil, line: rerC,
                       stops: [stop("sp:bfm", "Montfleury", -600, -600), stop("sp:bellefond", "Bellefond", 0, 40), stop("sp:boisjoli", "Bois-Joli", 400, 400)])
        let ours = journey("ours", line: rerC, from: "Bellefond", departure: 10, arrival: 380)
        let nextHour = journey("next", line: rerC, from: "Bellefond", departure: 3600, arrival: 3980)
        let viaBus = journey("bus", line: bus, from: "Bellefond", departure: 120, arrival: 1500)
        let picked = try XCTUnwrap(Journey.bestContinuation([nextHour, viaBus, ours], ride: ride, nextStop: 1))
        XCTAssertEqual(picked.id, "ours")

        // Un autre itinéraire nettement plus rapide (plus de 3 min) l'emporte quand même.
        let faster = journey("faster", line: bus, from: "Bellefond", departure: 60, arrival: 100)
        XCTAssertEqual(Journey.bestContinuation([ours, faster], ride: ride, nextStop: 1)?.id, "faster")

        // Notre rame absente des résultats : le plus rapide de ceux qu'on peut encore prendre.
        XCTAssertEqual(Journey.bestContinuation([nextHour, viaBus], ride: ride, nextStop: 1)?.id, "bus")
    }
}

/// Bus à son terminus : arrêté au feu à 82 m du point de l'arrêt, puis au pas dans la
/// gare routière (1,4 à 2,5 m/s), arrêté pour de bon à 35 m (PRIM place l'arrêt plus loin). Positions synthétiques
/// sur une ligne droite, aux mêmes distances.
final class BusApproachTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 300_000)
    private let start = Coordinate(latitude: 48.70, longitude: 2.25)

    /// Un point à `meters` au nord du départ (sur la ligne).
    private func north(_ meters: Double) -> Coordinate {
        Coordinate(latitude: start.latitude + meters / 111_200, longitude: start.longitude)
    }

    private func leg(_ mode: TransitMode) -> Leg {
        let line = LineInfo(id: "line:x", code: "13", mode: mode, modeName: "Bus", colorHex: "00A88F", textColorHex: "FFFFFF", direction: "Gare")
        let stops = [
            StopTime(id: "a", name: "Départ", coordinate: start, arrival: t0, departure: t0),
            StopTime(id: "b", name: "Gare", coordinate: north(2_000), arrival: t0 + 300, departure: t0 + 300),
        ]
        return Leg(id: "bus", kind: .transit, departure: t0, arrival: t0 + 300, from: nil, to: nil, line: line, stops: stops,
                   path: stride(from: 0.0, through: 2_000, by: 100).map(north))
    }

    func testStoppedAtTheLightBeforeTheStopIsNotThere() throws {
        let bus = leg(.bus)
        let now = t0 + 305
        let atLight = north(2_000 - 82)
        XCTAssertFalse(Alighting.byGPS(leg: bus, next: nil, position: atLight, speed: 0.1, now: now))
        let eta = try XCTUnwrap(Alighting.stillBefore(leg: bus, position: atLight, accuracy: 5, now: now), "le bus n'y est pas encore")
        XCTAssertEqual(eta.timeIntervalSince(now), 10, accuracy: 0.5, "au moins 10 s, puis on regarde à nouveau")
    }

    func testCrawlingNearTheStopIsNotAlighted() {
        let bus = leg(.bus)
        XCTAssertFalse(Alighting.byGPS(leg: bus, next: nil, position: north(2_000 - 58), speed: 2.5, now: t0 + 305),
                       "au pas dans la gare routière : encore à bord")
        XCTAssertNil(Alighting.stillBefore(leg: bus, position: north(2_000 - 58), accuracy: 5, now: t0 + 305),
                     "presque à l'arrêt : plus de retenue")
    }

    func testStoppedAtTheStopIsAlighted() {
        let bus = leg(.bus)
        XCTAssertTrue(Alighting.byGPS(leg: bus, next: nil, position: north(2_000 - 35), speed: 0.1, now: t0 + 305))
        XCTAssertTrue(Alighting.byGPS(leg: bus, next: nil, position: north(2_000 - 35), speed: nil, now: t0 + 305),
                      "sans vitesse GPS, la position suffit comme avant")
    }

    /// Le temps réel annonce le bus 29 min plus tard alors que le GPS le voit à mi-chemin, à l'heure : annonce écartée.
    func testRealtimeContradictedByTheBusPositionIsIgnored() {
        let bus = leg(.bus)
        let now = t0 + 150
        let halfway = north(1_000)
        func plausible(_ seconds: TimeInterval) -> Bool {
            Realtime.isPlausibleOnTheRoad(arrival: now + seconds, leg: bus, position: halfway, accuracy: 6, now: now)
        }
        XCTAssertTrue(plausible(150), "à l'heure")
        XCTAssertTrue(plausible(150 + 200), "un peu de retard : vraisemblable")
        XCTAssertTrue(plausible(150 - 120))
        XCTAssertFalse(plausible(150 + 1_762), "+29 min sur un bus à l'heure")
        XCTAssertFalse(plausible(150 + 400), "+6 min 40 sur 2 min 30 de route : trop loin de la position")
        XCTAssertTrue(Realtime.isPlausibleOnTheRoad(arrival: now + 1_900, leg: bus, position: Coordinate(latitude: 48.80, longitude: 2.40),
                                                    accuracy: 6, now: now), "loin de la ligne : on ne juge pas")
        XCTAssertTrue(Realtime.isPlausibleOnTheRoad(arrival: now + 1_900, leg: bus, position: halfway, accuracy: 200, now: now),
                      "GPS imprécis : on ne juge pas")
        var rer = bus
        rer.line?.mode = .rer
        XCTAssertTrue(Realtime.isPlausibleOnTheRoad(arrival: now + 1_900, leg: rer, position: halfway, accuracy: 6, now: now),
                      "rail : son temps réel l'emporte")
    }

    /// Une rame ne roule pas au pas le long du quai : la règle ferrée ne change pas.
    func testRailKeepsTheSlowRule() {
        var rer = leg(.rer)
        rer.line?.mode = .rer
        XCTAssertTrue(Alighting.byGPS(leg: rer, next: nil, position: north(2_000 - 58), speed: 2.5, now: t0 + 305))
    }
}

/// À l'abri d'un arrêt de bus, sans vitesse GPS : immobile d'après les positions seules.
final class StillnessTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 400_000)
    private let stop = Coordinate(latitude: 48.6000, longitude: 2.0000)

    private func fixes(every step: TimeInterval = 2, for duration: TimeInterval, drift: Double) -> [Stillness.Fix] {
        stride(from: 0.0, through: duration, by: step).map { t in
            // Jusqu'à `drift` mètres d'écart (bruit du GPS), alternés de part et d'autre.
            let offset = (Int(t) % 4 == 0 ? 1.0 : -1.0) * drift / 111_200
            return Stillness.Fix(coordinate: Coordinate(latitude: stop.latitude + offset, longitude: stop.longitude), accuracy: 10, at: t0 + t)
        }
    }

    func testWaitingUnderTheShelterIsStill() {
        XCTAssertTrue(Stillness.isStill(fixes(for: 60, drift: 6), now: t0 + 60))
    }

    func testWalkingIsNotStill() {
        let walk = stride(from: 0.0, through: 60, by: 2).map { t in
            Stillness.Fix(coordinate: Coordinate(latitude: stop.latitude + 1.3 * t / 111_200, longitude: stop.longitude), accuracy: 8, at: t0 + t)
        }
        XCTAssertFalse(Stillness.isStill(walk, now: t0 + 60))
    }

    func testTooFewOrTooOldFixesSayNothing() {
        XCTAssertFalse(Stillness.isStill(fixes(for: 10, drift: 3), now: t0 + 10), "moins de 25 s de positions")
        XCTAssertFalse(Stillness.isStill(fixes(for: 60, drift: 3), now: t0 + 90), "plus de position depuis 30 s")
        let vague = fixes(for: 60, drift: 3).map { Stillness.Fix(coordinate: $0.coordinate, accuracy: 120, at: $0.at) }
        XCTAssertFalse(Stillness.isStill(vague, now: t0 + 60), "positions imprécises")
    }
}

/// « Bus raté » seulement si le temps réel le prouve : un bus en retard sans suivi n'est plus dans les horaires.
final class BusLeftTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 500_000)
    private let line = LineInfo(id: "line:IDFM:C01234", code: "27", mode: .bus, modeName: "Bus", colorHex: "00A88F", textColorHex: "FFFFFF",
                                direction: "Gare")

    private func leg() -> Leg {
        let stops = [
            StopTime(id: "a", name: "Départ", coordinate: nil, arrival: t0, departure: t0, baseDeparture: t0, baseArrival: t0),
            StopTime(id: "b", name: "Arrêt 2", coordinate: nil, arrival: t0 + 60, departure: t0 + 60),
        ]
        return Leg(id: "bus", kind: .transit, departure: t0, arrival: t0 + 240, from: nil, to: nil, line: line, stops: stops)
    }

    private func passage(_ time: Date, base: Date?, realtime: Bool) -> Departure {
        Departure(time: time, baseTime: base, direction: "Gare", line: line, stopPointID: nil, isRealtime: realtime)
    }

    func testTimetableAloneProvesNothing() {
        let later = [passage(t0 + 1_800, base: t0 + 1_800, realtime: false)]
        XCTAssertFalse(Realtime.hasLeft(leg(), in: later, now: t0 + 60), "le suivant, théorique : notre bus est peut-être en retard")
        XCTAssertFalse(Realtime.hasLeft(leg(), in: [], now: t0 + 60))
    }

    func testRealtimeShowsItLeft() {
        XCTAssertTrue(Realtime.hasLeft(leg(), in: [passage(t0 + 10, base: t0, realtime: true)], now: t0 + 60), "parti à t0 + 10 s")
        XCTAssertFalse(Realtime.hasLeft(leg(), in: [passage(t0 + 90, base: t0, realtime: true)], now: t0 + 60), "en retard, encore à venir")
        XCTAssertTrue(Realtime.hasLeft(leg(), in: [passage(t0 + 1_800, base: t0 + 1_800, realtime: true)], now: t0 + 60),
                      "le suivant suivi en temps réel, le nôtre n'y est plus")
    }
}

/// Bus court (3 arrêts) suivi d'un autre bus : le passe validé dans le premier, loin de son arrêt de descente, n'est pas
/// la montée dans le second ; et le GPS qui roule encore sur sa ligne le rouvre.
final class StillAboardTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 300_000)

    /// Ligne vers l'est sur 2,4 km : Place du Marché → Mairie → Gare Routière, puis le bus 27 depuis la gare routière.
    private func journey() -> Journey {
        func stop(_ k: Int, _ name: String, _ lon: Double, _ minutes: Double) -> StopTime {
            StopTime(id: "a\(k)", name: name, coordinate: Coordinate(latitude: 48.90, longitude: lon),
                     arrival: base + minutes * 60, departure: base + minutes * 60)
        }
        let stops = [stop(0, "Place du Marché", 2.500, 0), stop(1, "Mairie", 2.516, 2), stop(2, "Gare Routière", 2.533, 5)]
        let path = stride(from: 2.500, through: 2.533, by: 0.001).map { Coordinate(latitude: 48.90, longitude: $0) }
        let first = LineInfo(id: nil, code: "14", mode: .bus, modeName: "Bus", colorHex: "E2001A", textColorHex: "FFFFFF", direction: "Gare Routière")
        let bus = Leg(id: "bus14", kind: .transit, departure: base, arrival: base + 300, from: nil, to: nil, line: first, stops: stops, path: path)
        let walk = Leg(id: "walk", kind: .transfer, departure: base + 300, arrival: base + 360, from: nil, to: nil)
        let second = LineInfo(id: nil, code: "27", mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Zone Nord")
        let nextStops = [
            StopTime(id: "b0", name: "Gare Routière", coordinate: Coordinate(latitude: 48.9004, longitude: 2.5334), arrival: base + 600, departure: base + 600),
            StopTime(id: "b1", name: "Zone Nord", coordinate: Coordinate(latitude: 48.92, longitude: 2.54), arrival: base + 900, departure: base + 900),
        ]
        let next = Leg(id: "bus27", kind: .transit, departure: base + 600, arrival: base + 900, from: nil, to: nil, line: second, stops: nextStops)
        return Journey(id: "j", departure: base, arrival: base + 900, transfers: 1, walkingDuration: 60, fareCents: nil, status: nil, legs: [bus, walk, next])
    }

    func testValidationOnBoardFarFromTheAlightingStopIsNotAnAlighting() throws {
        let j = journey()
        let bus = j.legs[0], next = j.legs[2]
        // Dans le bus, 2 km avant la gare routière, à l'arrêt (feu rouge) ou en roulant : pas une descente.
        let early = Coordinate(latitude: 48.90, longitude: 2.506)
        XCTAssertFalse(Alighting.validationLeavesRide(leg: bus, next: next, position: early, accuracy: 8, speed: 0, stopsRemaining: 2, now: base + 60))
        XCTAssertFalse(Alighting.validationLeavesRide(leg: bus, next: next, position: early, accuracy: 8, speed: 9, stopsRemaining: 2, now: base + 60))
        // À pied à l'arrêt du bus suivant, ou à l'arrêt de descente : c'est bien la suite.
        let atNext = Coordinate(latitude: 48.9005, longitude: 2.5333)
        XCTAssertTrue(Alighting.validationLeavesRide(leg: bus, next: next, position: atNext, accuracy: 8, speed: 0.8, stopsRemaining: 1, now: base + 320))
        // Sans GPS : seulement tout près de l'arrivée (le dernier arrêt à venir, ou moins de 2 min).
        XCTAssertFalse(Alighting.validationLeavesRide(leg: bus, next: next, position: nil, accuracy: nil, speed: nil, stopsRemaining: 2, now: base + 30))
        XCTAssertTrue(Alighting.validationLeavesRide(leg: bus, next: next, position: nil, accuracy: nil, speed: nil, stopsRemaining: 1, now: base + 200))
    }

    func testStillAboardOnTheLineBeforeTheAlightingStop() throws {
        let bus = journey().legs[0]
        let onTheWay = Coordinate(latitude: 48.9001, longitude: 2.510)
        let eta = try XCTUnwrap(OnBoard.stillAboard(leg: bus, position: onTheWay, accuracy: 6, course: 90, speed: 12, now: base + 400))
        // 1,7 km à 12 m/s : pas avant 2 min 20.
        XCTAssertGreaterThan(eta.timeIntervalSince(base + 400), 130)
        // À pied, sans cap, en sens inverse, loin de la ligne ou presque arrivé : rien à rouvrir.
        XCTAssertNil(OnBoard.stillAboard(leg: bus, position: onTheWay, accuracy: 6, course: 90, speed: 1.4, now: base + 400))
        XCTAssertNil(OnBoard.stillAboard(leg: bus, position: onTheWay, accuracy: 6, course: nil, speed: 12, now: base + 400))
        XCTAssertNil(OnBoard.stillAboard(leg: bus, position: onTheWay, accuracy: 6, course: 270, speed: 12, now: base + 400))
        XCTAssertNil(OnBoard.stillAboard(leg: bus, position: Coordinate(latitude: 48.905, longitude: 2.510), accuracy: 6, course: 90, speed: 12, now: base + 400))
        XCTAssertNil(OnBoard.stillAboard(leg: bus, position: Coordinate(latitude: 48.90, longitude: 2.5322), accuracy: 6, course: 90, speed: 6, now: base + 400))
    }

    /// Rouvert à l'arrivée au plus tôt, le bus redevient la section en cours (et la correspondance reste après).
    func testReopenedLegIsTheCurrentOneAgain() throws {
        let j = journey()
        let now = base + 400
        XCTAssertNotEqual(TripTracker.progress(for: j, at: now, userLocation: nil, userAccuracy: nil).phase, .riding)
        let onTheWay = Coordinate(latitude: 48.9001, longitude: 2.510)
        let eta = try XCTUnwrap(OnBoard.stillAboard(leg: j.legs[0], position: onTheWay, accuracy: 6, course: 90, speed: 12, now: now))
        let reopened = j.arrived(legIndex: 0, stopIndex: 2, at: eta)
        let p = TripTracker.progress(for: reopened, at: now, userLocation: onTheWay, userAccuracy: 6)
        XCTAssertEqual(p.phase, .riding)
        XCTAssertEqual(p.legIndex, 0)
        XCTAssertGreaterThanOrEqual(reopened.legs[1].departure, eta)
    }
}
