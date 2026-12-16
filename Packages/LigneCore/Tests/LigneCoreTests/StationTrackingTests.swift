import XCTest
@testable import LigneCore

/// Le bouton « Je suis à », la poussée tenue et les vitesses GPS bruitées, vus par le détecteur de mouvement.
final class TrainMotionButtonTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 2_000_000)

    /// iPhone en main à l'arrivée (station manquée), puis « Je suis à » : le départ suivant compte, il n'est plus marqué
    /// « après coupure ».
    func testButtonAfterAGapLetsTheNextDepartureCount() {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        ride.run(detector, seconds: 30)
        ride.feed(detector, seconds: 10, vibration: 1.5, rotation: 3)
        XCTAssertEqual(detector.phase, .unknown)
        ride.feed(detector, seconds: 3, vibration: 0.2)
        detector.assume(.stopped, since: ride.time)
        ride.feed(detector, seconds: 20, vibration: 0.2)
        _ = detector.drainEvents()
        ride.depart(detector, seconds: 4)
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving])
        XCTAssertNil(events.first?.gapStart, "le bouton dit où est la rame : la coupure d'avant ne compte plus")
    }

    /// « Je suis à » touché iPhone en main : la rame part avant qu'on l'ait reposé, aucun creux de la poussée n'est vu.
    /// La poussée tenue est le départ, vu une fois passé le délai de garde.
    func testSustainedPushAfterTheButtonIsTheDeparture() throws {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        // Poussée au-dessus du creux (0,18), sous le seuil de départ (0,35) : ni creux, ni départ.
        ride.feed(detector, seconds: 6, vibration: 0.05) { _ in 0.25 }
        let departure = ride.time
        ride.feed(detector, seconds: 8, vibration: 0.3) { t in min(1.0, 0.25 + t * 0.5) }
        XCTAssertTrue(detector.drainEvents().isEmpty, "pas avant 15 s après le bouton")
        ride.feed(detector, seconds: 3, vibration: 0.3) { _ in 1.0 }
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving])
        XCTAssertEqual(try XCTUnwrap(events.first).at.timeIntervalSince(departure), 0, accuracy: 3, "daté du début de la poussée")
    }

    /// Le bouton touché à l'arrêt : la poussée qui s'éteint après l'arrêt, au-dessus du seuil quelques secondes, n'est
    /// pas un départ.
    func testAfterglowAfterTheButtonIsNotADeparture() {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        ride.feed(detector, seconds: 40, vibration: 0.05) { t in 0.5 * exp(-t / 6) }
        XCTAssertTrue(detector.drainEvents().isEmpty)
        XCTAssertEqual(detector.phase, .stopped)
    }

    /// Dans une station couverte, iOS donne à une rame immobile 2,4 m/s à ± 2,1 m/s : ce n'est pas un départ. La même
    /// vitesse, précise, en est un.
    func testNoisyGPSSpeedIsNotADeparture() {
        for (accuracy, expected) in [(2.1, [TrainMotionEvent.Kind]()), (0.3, [.moving])] {
            let detector = TrainMotionDetector(settings: .metro)
            var ride = RideSimulator(time: start)
            detector.assume(.stopped, since: start)
            for _ in 0..<10 {
                detector.add(gpsSpeed: 2.4, frozen: false, at: ride.time, speedAccuracy: accuracy)
                ride.feed(detector, seconds: 1, vibration: 0.2)
            }
            XCTAssertEqual(detector.drainEvents().map(\.kind), expected, "précision \(accuracy) m/s")
        }
    }
}

/// Les stations comptées par les capteurs : arrêts trop courts, arrêts en pleine voie, rame lente, montée.
final class StationCountingTests: XCTestCase {
    var journey: Journey!
    var metro: Leg { journey.legs[1] }

    override func setUpWithError() throws {
        journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
    }

    private func event(_ kind: TrainMotionEvent.Kind, _ date: Date) -> TrainMotionEvent {
        TrainMotionEvent(kind: kind, at: date)
    }

    private func handle(_ observer: inout RideObserver, _ kind: TrainMotionEvent.Kind, _ date: Date) -> RideObserver.Update? {
        observer.handle(event(kind, date), journey: journey, legIndex: 1, riding: true)
    }

    /// Arrêt de 6 s au signal, juste avant la station : ce n'est pas elle (une rame reste plus longtemps à quai). On
    /// revient à ce qu'on savait, et son arrivée attend.
    func testShortStopBeforeTheStationIsNotTheStation() throws {
        var observer = RideObserver()
        let stops = metro.stops
        let left = stops[0].departure
        _ = handle(&observer, .moving, left)
        let run = stops[1].arrival.timeIntervalSince(left)
        XCTAssertGreaterThan(run, 40)
        let signal = left.addingTimeInterval(run * 0.8)
        XCTAssertEqual(handle(&observer, .stopped, signal), .docked(legIndex: 1, stopIndex: 1, at: signal))
        let restart = signal.addingTimeInterval(6)
        XCTAssertEqual(handle(&observer, .moving, restart), .notBefore(legIndex: 1, stopIndex: 1, at: restart.addingTimeInterval(10)))
        XCTAssertEqual(observer.station, 0)
        XCTAssertEqual(observer.departedAt, left)
        XCTAssertNil(observer.dockedStop(in: metro))

        // La vraie arrivée, 25 s plus loin, puis le départ.
        let docked = restart.addingTimeInterval(25)
        XCTAssertEqual(handle(&observer, .stopped, docked), .docked(legIndex: 1, stopIndex: 1, at: docked))
        let next = docked.addingTimeInterval(20)
        XCTAssertEqual(handle(&observer, .moving, next), .departed(legIndex: 1, stopIndex: 1, at: next))

        // À quai d'après le voyageur (« Je suis à ») : un départ 3 s plus tard compte.
        var confirmed = RideObserver()
        confirmed.sync(legID: metro.id, stopIndex: 1, departedAt: nil, dockedAt: signal)
        let early = signal.addingTimeInterval(3)
        XCTAssertEqual(handle(&confirmed, .moving, early), .departed(legIndex: 1, stopIndex: 1, at: early))
    }

    /// RER : long arrêt au signal juste avant la gare (assez pour passer pour elle), puis la rame entre à quai. Repartie
    /// quelques secondes et déjà arrêtée, elle n'avait pas quitté la gare : elle y reste à quai, son départ reste à
    /// venir. Au métro (stations proches), un arrêt juste après le départ est dans le tunnel : la rame reste partie.
    func testRERStopRightAfterAFeltDepartureIsStillThatStation() throws {
        journey.legs[1].line?.mode = .rer
        let stops = metro.stops
        XCTAssertGreaterThanOrEqual(stops.count, 3)
        let left = stops[0].departure
        let run = stops[1].arrival.timeIntervalSince(left)
        let signal = left.addingTimeInterval(run * 0.8)
        let crawl = signal.addingTimeInterval(30)
        let docked = crawl.addingTimeInterval(6)
        XCTAssertGreaterThan(abs(docked.timeIntervalSince(stops[2].arrival)), 20, "pas l'heure de la gare suivante")

        var observer = RideObserver()
        _ = handle(&observer, .moving, left)
        XCTAssertEqual(handle(&observer, .stopped, signal), .docked(legIndex: 1, stopIndex: 1, at: signal))
        XCTAssertEqual(handle(&observer, .moving, crawl), .departed(legIndex: 1, stopIndex: 1, at: crawl))
        XCTAssertEqual(handle(&observer, .stopped, docked), .docked(legIndex: 1, stopIndex: 1, at: docked))
        XCTAssertEqual(observer.dockedStop(in: metro)?.id, stops[1].id)
        let next = docked.addingTimeInterval(40)
        XCTAssertEqual(handle(&observer, .moving, next), .departed(legIndex: 1, stopIndex: 1, at: next))

        journey.legs[1].line?.mode = .metro
        var tunnel = RideObserver()
        _ = handle(&tunnel, .moving, left)
        XCTAssertEqual(handle(&tunnel, .stopped, signal), .docked(legIndex: 1, stopIndex: 1, at: signal))
        XCTAssertEqual(handle(&tunnel, .moving, crawl), .departed(legIndex: 1, stopIndex: 1, at: crawl))
        XCTAssertNil(handle(&tunnel, .stopped, docked))
        XCTAssertNil(tunnel.dockedStop(in: metro))
    }

    /// Arrêt en pleine voie, station inconnue (mesures reprises en route) : le départ qui suit n'est pas celui d'une
    /// station. Pareil après un arrêt écarté par le GPS.
    func testDepartureAfterAStopBetweenStationsIsNotAStationDeparture() {
        let stops = metro.stops
        let run = stops[1].arrival.timeIntervalSince(stops[0].departure)
        // Plus de 20 s après le départ (avant : peut-être encore la première station, partie en retard), moins de 65 %
        // du trajet.
        let stop = stops[0].departure.addingTimeInterval(max(22, run * 0.4))
        XCTAssertLessThan(stop.timeIntervalSince(stops[0].departure) / run, RideObserver.inBetweenRatio)
        let restart = stop.addingTimeInterval(8)
        // Sans l'arrêt senti, ce départ passerait pour celui de la première station.
        var fresh = RideObserver()
        XCTAssertEqual(handle(&fresh, .moving, restart), .departed(legIndex: 1, stopIndex: 0, at: restart))

        var observer = RideObserver()
        XCTAssertNil(handle(&observer, .stopped, stop))
        XCTAssertNil(handle(&observer, .moving, restart))

        var ignored = RideObserver()
        ignored.noteIgnoredStop(in: metro)
        XCTAssertNil(handle(&ignored, .moving, restart))
        // L'arrêt suivant, à la station, compte.
        let docked = stops[1].arrival.addingTimeInterval(-1)
        XCTAssertEqual(handle(&ignored, .stopped, docked), .docked(legIndex: 1, stopIndex: 1, at: docked))
    }

    /// La rame roule plus lentement que prévu entre deux stations, en accélérant et freinant : son arrivée attend, au
    /// plus 1,5 fois le temps prévu. Sans poussée mesurée 15 s durant (calme, ou iPhone en main), un arrêt a pu échapper
    /// aux capteurs : la retenue s'arrête à la limite habituelle. Un geste bref ne l'arrête pas.
    func testArrivalWaitsWhileTheTrainKeepsPushing() throws {
        let stops = metro.stops
        let arrival = stops[1].arrival
        func lastHeld(pushing: (TimeInterval) -> Bool?) -> TimeInterval? {
            var observer = RideObserver()
            _ = handle(&observer, .moving, stops[0].departure)
            var held: TimeInterval?
            for s in -10...400 {
                let t = TimeInterval(s)
                let update = observer.tick(now: arrival.addingTimeInterval(t), journey: journey, legIndex: 1, riding: true,
                                           phase: .moving, pushing: pushing(t))
                if case .notBefore? = update { held = t }
            }
            return held
        }
        let run = max(30, arrival.timeIntervalSince(stops[0].departure))
        let limit = max(45, run * 0.6) - 2
        let cap = max(120, run * 1.5) - 2

        let pushing = try XCTUnwrap(lastHeld { t in Int(t + 100) % 10 < 3 })
        XCTAssertGreaterThan(pushing, limit + 20)
        XCTAssertLessThan(pushing, cap)

        let calm = try XCTUnwrap(lastHeld { _ in false })
        XCTAssertEqual(calm, limit, accuracy: 1.5)

        let glance = try XCTUnwrap(lastHeld { t in t > 20 && t < 23 ? nil : Int(t + 100) % 10 < 3 })
        XCTAssertGreaterThan(glance, limit + 20)

        let handled = try XCTUnwrap(lastHeld { t in t > 20 && t < 40 ? nil : Int(t + 100) % 10 < 3 })
        XCTAssertEqual(handled, limit, accuracy: 1.5)

        // Rien de mesuré du tout (appel sans poussée) : jamais d'attente au-delà de la limite.
        let unmeasured = try XCTUnwrap(lastHeld { _ in nil })
        XCTAssertEqual(unmeasured, limit, accuracy: 1.5)
    }

    /// Le départ du quai de montée, confirmé alors que l'horaire fait déjà rouler la rame (fin de la retenue au quai) :
    /// c'est l'heure vue qui compte.
    func testBoardingSeenAfterTheScheduleRollsKeepsItsTime() {
        var observer = RideObserver()
        let leave = metro.departure.addingTimeInterval(12)
        XCTAssertNil(observer.handle(event(.moving, leave), journey: journey, legIndex: 1, riding: false))
        XCTAssertEqual(observer.tick(now: leave.addingTimeInterval(26), journey: journey, legIndex: 1, riding: true, phase: .moving),
                       .departed(legIndex: 1, stopIndex: 0, at: leave))
    }
}

/// Un arrêt senti par les capteurs peu après que le GPS a vu la rame lancée. Ligne droite synthétique.
final class SensorStopCheckTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 400_000)

    private func at(_ y: Double) -> Coordinate {
        Coordinate(latitude: 48.60 + y / 111_195, longitude: 2.00)
    }

    private func leg(_ mode: TransitMode) -> Leg {
        let line = LineInfo(id: "line:x", code: "X", mode: mode, modeName: "Ligne", colorHex: "000000", textColorHex: "FFFFFF",
                            direction: "Gare C")
        let stops = [
            StopTime(id: "a", name: "Gare A", coordinate: at(0), arrival: t0, departure: t0),
            StopTime(id: "b", name: "Gare B", coordinate: at(1500), arrival: t0 + 120, departure: t0 + 150),
            StopTime(id: "c", name: "Gare C", coordinate: at(3000), arrival: t0 + 270, departure: t0 + 270),
        ]
        let path = stride(from: 0.0, through: 3000, by: 100).map(at)
        return Leg(id: "l", kind: .transit, departure: t0, arrival: t0 + 270, from: nil, to: nil, line: line, stops: stops, path: path)
    }

    func testAStopFeltAfterTheGPSSawTheTrainRunningNeedsAStationInReach() {
        let rer = leg(.rer)
        let fix = t0 + 60
        func allows(_ y: Double, speed: Double, after delay: TimeInterval) -> Bool {
            SensorStopCheck.gpsAllowsStop(leg: rer, position: at(y), accuracy: 10, speed: speed, fixAt: fix,
                                          stopAt: fix.addingTimeInterval(delay))
        }
        XCTAssertFalse(allows(500, speed: 22, after: 5), "80 km/h, 1 km avant la gare : 5 s plus tard, ce n'est pas elle")
        XCTAssertTrue(allows(500, speed: 22, after: 40), "40 s plus tard, elle a pu y arriver")
        XCTAssertTrue(allows(1300, speed: 15, after: 10), "à 200 m de la gare, l'arrêt 10 s plus tard, c'est elle")
        XCTAssertTrue(allows(500, speed: 2, after: 5), "lente : le GPS ne dit rien contre l'arrêt")
        XCTAssertFalse(allows(1300, speed: 15, after: -10), "l'arrêt aurait commencé avant que le GPS la voie rouler")
        XCTAssertTrue(allows(500, speed: 22, after: 150), "mesure trop vieille")
    }
}

/// Sur le quai sans GPS : les capteurs écoutaient-ils quand la rame devait partir ?
final class PlatformListeningTests: XCTestCase {
    private let departure = Date(timeIntervalSince1970: 500_000)

    private func listen(_ platform: inout PlatformListening, from: TimeInterval, to: TimeInterval) {
        for k in 0...Int(((to - from) * 5).rounded()) {
            platform.note(listening: true, at: departure.addingTimeInterval(from + Double(k) / 5))
        }
    }

    func testStayedOnThePlatformWhenTheSensorsFeltNoDeparture() {
        var platform = PlatformListening()
        listen(&platform, from: -60, to: 10)
        XCTAssertFalse(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(10)), "pas encore 15 s")
        listen(&platform, from: 10.2, to: 16)
        XCTAssertTrue(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(16)))
        // iPhone repris en main depuis : le verdict tient 30 s.
        platform.note(listening: false, at: departure.addingTimeInterval(40))
        XCTAssertTrue(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(40)))
        XCTAssertFalse(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(60)))
        // Une rame sentie partir : on est dedans.
        listen(&platform, from: 60, to: 70)
        platform.noteDeparture(at: departure.addingTimeInterval(65))
        XCTAssertFalse(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(70)))
    }

    func testNoVerdictWithoutListeningAtTheDeparture() {
        var platform = PlatformListening()
        // iPhone en main au moment du départ.
        listen(&platform, from: -60, to: -2)
        listen(&platform, from: 8, to: 40)
        XCTAssertFalse(platform.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(40)))
        // Une coupure de 2 s ne compte pas.
        var brief = PlatformListening()
        listen(&brief, from: -10, to: 4)
        listen(&brief, from: 6, to: 20)
        XCTAssertTrue(brief.stayedOnPlatform(departure: departure, now: departure.addingTimeInterval(20)))
    }
}

/// « À quai » sans clignoter : vitesse GPS dans le bruit, mesures sans vitesse, départ senti. Ligne synthétique.
final class DockHoldTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 600_000)

    private func at(_ y: Double) -> Coordinate {
        Coordinate(latitude: 48.70 + y / 111_195, longitude: 2.10)
    }

    private func journey() -> Journey {
        let line = LineInfo(id: "line:y", code: "Y", mode: .metro, modeName: "Métro", colorHex: "000000", textColorHex: "FFFFFF",
                            direction: "Terminus")
        let stops = [
            StopTime(id: "a", name: "Station A", coordinate: at(0), arrival: t0, departure: t0),
            StopTime(id: "b", name: "Station B", coordinate: at(800), arrival: t0 + 90, departure: t0 + 110),
            StopTime(id: "c", name: "Terminus", coordinate: at(1600), arrival: t0 + 200, departure: t0 + 200),
        ]
        let path = stride(from: 0.0, through: 1600, by: 100).map(at)
        let leg = Leg(id: "m", kind: .transit, departure: t0, arrival: t0 + 200, from: nil, to: nil, line: line, stops: stops, path: path)
        return Journey(id: "j", departure: t0, arrival: t0 + 200, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
    }

    func testNoisySpeedInACoveredStationIsDocked() {
        let trip = journey()
        let station = trip.legs[0].stops[1]
        let progress = TripTracker.progress(for: trip, at: station.arrival)
        XCTAssertEqual(TripTracker.stopState(for: progress, now: station.arrival, position: station.coordinate, speed: 1.7,
                                             speedAccuracy: 1.8), .docked(station))
        XCTAssertNotEqual(TripTracker.stopState(for: progress, now: station.arrival, position: station.coordinate, speed: 1.7),
                          .docked(station))
        XCTAssertTrue(GPSSpeed.isClearlyMoving(3.2, accuracy: 2.5))
        XCTAssertTrue(GPSSpeed.isClearlyMoving(2.0, accuracy: 0.5))
        XCTAssertFalse(GPSSpeed.isClearlyMoving(2.0, accuracy: 1.8))
        XCTAssertFalse(GPSSpeed.isStill(4, accuracy: 6))
        XCTAssertNotEqual(TripTracker.stopState(for: progress, now: station.arrival, position: station.coordinate,
                                               speed: 4, speedAccuracy: 6), .docked(station))
    }

    func testLongPlatformRequiresConcordantEvidence() {
        let now = t0 + 90
        func match(_ mode: TransitMode = .rer, offset: Double = 155, speed: Double = 0.1,
                   accuracy: Double = 8, stopped: TimeInterval = 10, age: TimeInterval = 0,
                   drifting: Bool = false, ambiguous: Bool = false) -> Int? {
            var trip = journey()
            trip.legs[0].line?.mode = mode
            if ambiguous { trip.legs[0].stops[2].coordinate = at(1100) }
            let position = at(800 + offset)
            let progress = TripTracker.progress(for: trip, at: now, userLocation: position, userAccuracy: accuracy)
            let fixes = (0...6).map { i -> Stillness.Fix in
                let drift = drifting ? Double(i - 6) * 8 : 0
                let stamp = now.addingTimeInterval(-age - Double(6 - i))
                return Stillness.Fix(coordinate: at(800 + offset + drift), accuracy: accuracy, at: stamp)
            }
            return TripTracker.longPlatformStop(in: progress, now: now, fixes: fixes, speed: speed, stoppedSince: now - stopped)
        }
        XCTAssertEqual(match(), 1)
        XCTAssertEqual(match(.train, offset: -150), 1)
        XCTAssertNil(match(.bus))
        XCTAssertNil(match(.metro))
        XCTAssertNil(match(offset: 190))
        XCTAssertNil(match(speed: 1.2))
        XCTAssertNil(match(accuracy: 40))
        XCTAssertNil(match(stopped: 2))
        XCTAssertNil(match(age: 5))
        XCTAssertNil(match(drifting: true))
        XCTAssertNil(match(ambiguous: true))
        XCTAssertNil(match(offset: -650))
        XCTAssertNil(match(offset: 650))
    }

    func testDockedStaysUntilTheTrainLeaves() {
        let leg = journey().legs[0]
        let station = leg.stops[1]
        let arrived = station.arrival
        var hold = DockHold()
        func apply(_ state: StopState, _ dt: TimeInterval, speed: Double? = nil, speedAccuracy: Double? = nil,
                   sensors: TrainMotionPhase = .unknown, since: Date? = nil) -> StopState {
            hold.apply(state, leg: leg, now: arrived.addingTimeInterval(dt), position: station.coordinate, accuracy: 20,
                       speed: speed, speedAccuracy: speedAccuracy, sensors: sensors, sensorsSince: since)
        }
        XCTAssertEqual(apply(.docked(station), 0, speed: 0.2, speedAccuracy: 0.5), .docked(station))
        XCTAssertEqual(apply(.arriving(station), 2, sensors: .stopped, since: arrived), .docked(station), "mesure sans vitesse")
        XCTAssertEqual(apply(.moving, 4, speed: 1.6, speedAccuracy: 1.9), .docked(station), "vitesse dans le bruit")
        // Les capteurs la sentent partir ; une vitesse bruitée ne la remet pas à quai.
        let left = arrived.addingTimeInterval(20)
        XCTAssertEqual(apply(.arriving(station), 22, sensors: .moving, since: left), .arriving(station))
        XCTAssertEqual(apply(.docked(station), 24, speed: 1.0, speedAccuracy: 1.7, sensors: .moving, since: left), .departing(station))
        XCTAssertEqual(apply(.departing(station), 27, speed: 4, speedAccuracy: 1, sensors: .moving, since: left), .departing(station))
    }

    func testDockedEndsOnAClearSpeedTheDistanceOrTime() {
        let leg = journey().legs[0]
        let station = leg.stops[1]
        let arrived = station.arrival
        func held(_ state: StopState, after dt: TimeInterval, position: Coordinate?, speed: Double?, speedAccuracy: Double?,
                  sensors: TrainMotionPhase = .unknown) -> StopState {
            var hold = DockHold()
            _ = hold.apply(.docked(station), leg: leg, now: arrived, position: station.coordinate, accuracy: 10, speed: 0,
                           speedAccuracy: 0.3, sensors: .stopped, sensorsSince: arrived)
            return hold.apply(state, leg: leg, now: arrived.addingTimeInterval(dt), position: position, accuracy: 10, speed: speed,
                              speedAccuracy: speedAccuracy, sensors: sensors, sensorsSince: arrived)
        }
        XCTAssertEqual(held(.departing(station), after: 3, position: station.coordinate, speed: 3.5, speedAccuracy: 0.4),
                       .departing(station), "vitesse nette")
        XCTAssertEqual(held(.moving, after: 3, position: at(1000), speed: 1.0, speedAccuracy: 1.5), .moving, "sortie de la station")
        XCTAssertEqual(held(.moving, after: 200, position: station.coordinate, speed: 0.5, speedAccuracy: 1), .moving, "3 min au plus")
        XCTAssertEqual(held(.arriving(station), after: 3, position: nil, speed: nil, speedAccuracy: nil), .arriving(station),
                       "ni GPS ni capteurs")
        XCTAssertEqual(held(.arriving(station), after: 3, position: nil, speed: nil, speedAccuracy: nil, sensors: .stopped),
                       .docked(station), "les capteurs la sentent arrêtée")
    }
}
