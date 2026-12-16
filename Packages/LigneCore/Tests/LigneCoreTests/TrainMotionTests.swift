import XCTest
@testable import LigneCore

/// Générateur pseudo-aléatoire reproductible pour simuler les capteurs.
struct Noise {
    var state: UInt64 = 42
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// Simule les capteurs à 50 Hz dans une rame : sa poussée (m/s², dans le sens de la marche), les secousses,
/// l'iPhone tenu en main qui bascule, les grands gestes (rotation rapide).
struct RideSimulator {
    var noise = Noise()
    var time: Date
    private var tilt = 0.0

    init(time: Date) {
        self.time = time
    }

    mutating func feed(_ detector: TrainMotionDetector, seconds: Double, vibration: Double = 0.05, tiltPerSecond: Double = 0,
                       rotation: Double = 0.05, push: (TimeInterval) -> Double = { _ in 0 }) {
        let samples = Int((seconds * 50).rounded())
        for i in 0..<samples {
            let p = push(Double(i) / 50)
            let a = (x: p + (noise.next() - 0.5) * 2 * vibration,
                     y: (noise.next() - 0.5) * 2 * vibration,
                     z: (noise.next() - 0.5) * 2 * vibration)
            tilt += tiltPerSecond * 0.02 * (Int(time.timeIntervalSince1970) % 4 < 2 ? 1 : -1)
            let radians = tilt * .pi / 180
            detector.add(acceleration: a, rotation: rotation, gravity: (0, -cos(radians), -sin(radians)),
                         roll: 0, pitch: 0, yaw: 0, at: time)
            time += 0.02
        }
    }

    /// … avec le baromètre : une mesure de pression (`hPa`, selon le temps écoulé) par seconde.
    mutating func feedWithPressure(_ detector: TrainMotionDetector, seconds: Int, vibration: Double,
                                   hPa: (TimeInterval) -> Double, push: (TimeInterval) -> Double = { _ in 0 }) {
        for k in 0..<seconds {
            detector.add(pressure: hPa(Double(k)), at: time)
            feed(detector, seconds: 1.0, vibration: vibration, push: { t in push(Double(k) + t) })
        }
    }

    /// Une rame qui roule : secousses, et des changements de vitesse (poussée qui oscille lentement ; en métro,
    /// plus de 0,1 m/s² neuf fois sur dix sur les enregistrements).
    mutating func run(_ detector: TrainMotionDetector, seconds: Double, vibration: Double = 0.6, swing: Double = 0.3) {
        feed(detector, seconds: seconds, vibration: vibration) { t in swing * sin(2 * .pi * t / 30) }
    }

    /// Départ : la rame pousse (`push` m/s²) pendant 12 s, puis roule.
    mutating func depart(_ detector: TrainMotionDetector, push: Double = 1.0, seconds: Double = 20, vibration: Double = 0.5) {
        feed(detector, seconds: seconds, vibration: vibration) { t in t < 1 ? push * t : (t < 12 ? push : max(0, push * (15 - t) / 3)) }
    }

    /// Freinage (en partie absorbé par la gravité d'iOS), puis l'arrêt : l'à-coup et la poussée qui s'éteint
    /// lentement, à l'opposé du freinage, comme sur les enregistrements.
    mutating func arrive(_ detector: TrainMotionDetector, braking: Double = 0.25, artefact: Double = 0.6, quay: Double = 30,
                         quayVibration: Double = 0.25) -> Date {
        feed(detector, seconds: 12, vibration: 0.4) { _ in -braking }
        let stop = time
        feed(detector, seconds: quay, vibration: quayVibration) { t in artefact * exp(-t / 8) }
        return stop
    }
}

final class TrainMotionDetectorTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_000_000)

    func testBatchAfterSuspensionDoesNotReturnToAnOldPlatform() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let fixes: [(at: Date, accuracy: Double)] = [
            (start + 30, 18), (start, 2), (start + 30, 9), (start + 31, -1)
        ]
        XCTAssertEqual(LocationBatch.latestIndex(in: fixes, after: nil), 2)
        XCTAssertEqual(LocationBatch.latestIndex(in: fixes, after: start), 2)
        XCTAssertNil(LocationBatch.latestIndex(in: fixes, after: start + 30))
        XCTAssertNil(LocationBatch.latestIndex(in: [], after: nil))
    }

    func testWorldFrameKeepsTheTrainPushHorizontal() {
        // iPhone à plat, tourné de 90° : la poussée sur son axe x part vers y dans le repère fixe.
        let w = MotionFrame.world((1, 0, 0), roll: 0, pitch: 0, yaw: .pi / 2)
        XCTAssertEqual(w.x, 0, accuracy: 1e-9)
        XCTAssertEqual(w.y, 1, accuracy: 1e-9)
        // Debout face à soi (tangage 90°) : la gravité de l'iPhone (0, −1, 0) pointe vers le bas du repère fixe.
        let g = MotionFrame.world((0, -1, 0), roll: 0, pitch: .pi / 2, yaw: 0.7)
        XCTAssertEqual(g.z, -1, accuracy: 1e-9)
    }

    func testDepartureIsSeenFromThePushWithinSeconds() throws {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        ride.feed(detector, seconds: 20, vibration: 0.3)                   // à quai, voyageurs autour
        XCTAssertTrue(detector.drainEvents().isEmpty)
        let departure = ride.time
        ride.depart(detector, seconds: 3)
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving], "vu dans les 3 s")
        XCTAssertEqual(try XCTUnwrap(events.first).at.timeIntervalSince(departure), 0, accuracy: 1.5)
    }

    func testStopIsSeenFromTheBrakingEndJoltAndItsAfterglowIsNotADeparture() throws {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        ride.run(detector, seconds: 60)
        XCTAssertTrue(detector.drainEvents().isEmpty)
        let stop = ride.arrive(detector, quay: 6)
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.stopped], "vu dans les 6 s")
        XCTAssertEqual(try XCTUnwrap(events.first).at.timeIntervalSince(stop), 0, accuracy: 1)

        // La poussée qui s'éteint après l'arrêt va dans le sens d'un départ : ce n'en est pas un.
        ride.feed(detector, seconds: 25, vibration: 0.3) { t in 0.6 * exp(-(t + 6) / 8) }
        XCTAssertTrue(detector.drainEvents().isEmpty)
        XCTAssertEqual(detector.phase, .stopped)
        ride.depart(detector, seconds: 4)
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.moving])
    }

    /// Le bug du RER C aller : 16 min « arrêté » en pleine marche, la rame roulant doucement sous le seuil de vibrations.
    func testSmoothRunningIsNeverAStop() {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        // Sous terre, sans GPS : vibrations faibles, la vitesse varie un peu.
        ride.run(detector, seconds: 300, vibration: 0.12, swing: 0.1)
        // À l'air libre : poussée nulle, mais le GPS voit 20 m/s.
        for _ in 0..<120 {
            detector.add(gpsSpeed: 20, frozen: false, at: ride.time)
            ride.feed(detector, seconds: 1, vibration: 0.1)
        }
        XCTAssertTrue(detector.drainEvents().isEmpty)
        XCTAssertEqual(detector.phase, .moving)
    }

    /// Une position figée (la même, vitesse nulle, sans cap) n'est pas une rame à l'arrêt.
    func testFrozenGPSIsNotAStopButAStillTrainIs() throws {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        for _ in 0..<30 {
            detector.add(gpsSpeed: 0, frozen: true, at: ride.time)
            ride.feed(detector, seconds: 1, vibration: 0.3) { t in 0.1 * sin(t * 3) }
        }
        XCTAssertTrue(detector.drainEvents().isEmpty)
        let still = ride.time
        for _ in 0..<8 {
            detector.add(gpsSpeed: 0, frozen: false, at: ride.time)
            ride.feed(detector, seconds: 1, vibration: 0.05)
        }
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.stopped])
        XCTAssertEqual(try XCTUnwrap(events.first).at.timeIntervalSince(still), 0, accuracy: 0.5)
    }

    /// Après le départ, une vitesse GPS de plus de 2 m/s interdit l'arrêt, même avec un à-coup qui y ressemble.
    func testGPSSpeedForbidsAStop() {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        ride.run(detector, seconds: 40, vibration: 0.3)
        for _ in 0..<20 {
            detector.add(gpsSpeed: 8, frozen: false, at: ride.time)
            ride.feed(detector, seconds: 1, vibration: 0.05) { _ in 0.5 }
        }
        XCTAssertTrue(detector.drainEvents().isEmpty)
    }

    /// iPhone tenu en main (il bascule sans cesse de quelques degrés) : les capteurs restent actifs.
    func testHandheldPhoneKeepsTheSensorsOn() {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        ride.feed(detector, seconds: 20, vibration: 0.3, tiltPerSecond: 6)
        XCTAssertFalse(detector.isUserActive)
        ride.depart(detector, seconds: 4)
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.moving])
    }

    /// Grands gestes ou marche plus de 6 s : la rame a pu partir entre-temps, on ne sait plus.
    func testWalkingOrBigGesturesForgetTheState() throws {
        let detector = TrainMotionDetector(settings: .metro)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        ride.feed(detector, seconds: 10, vibration: 0.2)
        let gesture = ride.time
        ride.feed(detector, seconds: 10, vibration: 1.5, rotation: 3)
        XCTAssertTrue(detector.isUserActive)
        XCTAssertEqual(detector.phase, .unknown)
        ride.feed(detector, seconds: 10, vibration: 0.2)
        ride.depart(detector, seconds: 4)
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving])
        XCTAssertEqual(try XCTUnwrap(events.first?.gapStart).timeIntervalSince(gesture), 0, accuracy: 0.6)

        // Le podomètre compte des pas : rien n'est déduit pendant ce temps.
        detector.userIsWalking(at: ride.time, for: 10)
        ride.feed(detector, seconds: 9, vibration: 0.6) { _ in 0.8 }
        XCTAssertTrue(detector.isUserActive)
        XCTAssertTrue(detector.drainEvents().isEmpty)
    }

    /// RER : des vibrations deux fois celles du quai, 4 s durant, avec une légère poussée sous le seuil de départ, disent
    /// le départ (rame qui démarre en douceur). Les vibrations seules, c'est l'iPhone pris en main, rame à quai.
    func testRERDepartureFromVibrationsWhenThePushIsGentle() {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.stopped, since: start)
        ride.feed(detector, seconds: 20, vibration: 0.08)
        ride.feed(detector, seconds: 5, vibration: 0.4) { _ in 0.12 }
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.moving])
        XCTAssertEqual(events.first?.cause, .vibration)

        let handheld = TrainMotionDetector(settings: .rer)
        var still = RideSimulator(time: start)
        handheld.assume(.stopped, since: start)
        still.feed(handheld, seconds: 20, vibration: 0.08)
        still.feed(handheld, seconds: 15, vibration: 0.4)
        XCTAssertTrue(handheld.drainEvents().isEmpty, "vibrations sans poussée : l'iPhone en main")
        XCTAssertEqual(handheld.phase, .stopped)
    }

    /// RER : arrêt tout en douceur, sans à-coup, la poussée d'après l'arrêt traînant au-dessus du seuil du long calme.
    /// Peu après le freinage, la pression ne bouge plus et les vibrations sont basses : c'est l'arrêt, vu en quelques
    /// secondes et daté de la fin du freinage.
    func testRERGentleStopIsSeenFromTheStillBarometer() throws {
        let detector = TrainMotionDetector(settings: .rer)
        var ride = RideSimulator(time: start)
        detector.assume(.moving, since: start)
        ride.feedWithPressure(detector, seconds: 30, vibration: 0.5, hPa: { 1000 + 0.02 * $0 }) { t in 0.1 * sin(2 * .pi * t / 30) }
        ride.feedWithPressure(detector, seconds: 12, vibration: 0.4, hPa: { 1000.6 + 0.01 * $0 }) { _ in -0.4 }
        let stop = ride.time
        ride.feedWithPressure(detector, seconds: 8, vibration: 0.12, hPa: { _ in 1000.72 }) { t in -0.1 * exp(-t / 30) }
        XCTAssertTrue(detector.drainEvents().isEmpty, "pas avant 9 s : pression immobile 4 s, puis 5 s de calme")
        ride.feedWithPressure(detector, seconds: 7, vibration: 0.12, hPa: { _ in 1000.72 }) { t in -0.1 * exp(-(t + 8) / 30) }
        let events = detector.drainEvents()
        XCTAssertEqual(events.map(\.kind), [.stopped])
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.cause, .pressure)
        XCTAssertEqual(event.at.timeIntervalSince(stop), 0, accuracy: 3)

        // Sans ce baromètre (métro : l'effet de piston fait bouger la pression), le même arrêt passe inaperçu.
        var metroLike = TrainMotionDetector.Settings.rer
        metroLike.flatPressureSpan = nil
        let without = TrainMotionDetector(settings: metroLike)
        var again = RideSimulator(time: start)
        without.assume(.moving, since: start)
        again.feedWithPressure(without, seconds: 30, vibration: 0.5, hPa: { 1000 + 0.02 * $0 }) { t in 0.1 * sin(2 * .pi * t / 30) }
        again.feedWithPressure(without, seconds: 12, vibration: 0.4, hPa: { 1000.6 + 0.01 * $0 }) { _ in -0.4 }
        again.feedWithPressure(without, seconds: 15, vibration: 0.12, hPa: { _ in 1000.72 }) { t in -0.1 * exp(-t / 30) }
        XCTAssertTrue(without.drainEvents().isEmpty)
    }

    /// … mais pas d'arrêt en pleine voie : une rame qui freine puis roule au pas (vibrations de marche), dont la pression
    /// bouge (tunnel, pente), ou qui file sans freinage récent sur une voie lisse, à pression immobile, roule.
    func testRERStillBarometerAloneIsNotAStop() {
        func ride(braking: Bool, rolling: Int = 0, vibration: Double, hPa: @escaping (TimeInterval) -> Double) -> [TrainMotionEvent] {
            let detector = TrainMotionDetector(settings: .rer)
            var ride = RideSimulator(time: start)
            detector.assume(.moving, since: start)
            ride.feedWithPressure(detector, seconds: 30, vibration: 0.5, hPa: { 1000 + 0.02 * $0 }) { t in 0.1 * sin(2 * .pi * t / 30) }
            if braking {
                ride.feedWithPressure(detector, seconds: 12, vibration: 0.4, hPa: { 1000.6 + 0.01 * $0 }) { _ in -0.4 }
            }
            // Puis `rolling` secondes de marche ordinaire (vibrations, pression qui bouge).
            ride.feedWithPressure(detector, seconds: rolling, vibration: 0.5, hPa: { 1000.72 + 0.02 * $0 }) { t in 0.1 * sin(2 * .pi * t / 30) }
            ride.feedWithPressure(detector, seconds: 60, vibration: vibration, hPa: hPa) { t in 0.1 * sin(2 * .pi * t / 20) }
            return detector.drainEvents()
        }
        XCTAssertEqual(ride(braking: true, vibration: 0.6, hPa: { _ in 1000.72 }), [], "au pas après le freinage")
        XCTAssertEqual(ride(braking: true, vibration: 0.15, hPa: { 1000.72 + 0.005 * $0 }), [], "pression qui bouge")
        XCTAssertEqual(ride(braking: false, vibration: 0.15, hPa: { _ in 1000.6 }), [], "pas de freinage")
        XCTAssertEqual(ride(braking: true, rolling: 40, vibration: 0.15, hPa: { _ in 1001.5 }), [], "freinage trop ancien")
    }

    func testFrozenFixIsTheSamePositionWithoutSpeedNorCourse() {
        let a = Coordinate(latitude: 48.5841234, longitude: 2.1234567)
        XCTAssertTrue(FrozenFix.isFrozen(previous: a, current: a, speed: 0, course: -1))
        XCTAssertFalse(FrozenFix.isFrozen(previous: a, current: a, speed: 0, course: 120), "cap connu : vraie mesure")
        XCTAssertFalse(FrozenFix.isFrozen(previous: a, current: Coordinate(latitude: 48.5841334, longitude: 2.1234567), speed: 0, course: -1))
        XCTAssertFalse(FrozenFix.isFrozen(previous: a, current: a, speed: 3, course: -1))
    }

    func testSettingsFollowTheMode() {
        XCTAssertEqual(TrainMotionDetector.Settings.forMode(.rer), .rer)
        XCTAssertEqual(TrainMotionDetector.Settings.forMode(.train), .rer)
        XCTAssertEqual(TrainMotionDetector.Settings.forMode(.metro), .metro)
        XCTAssertEqual(TrainMotionDetector.Settings.forMode(nil), .metro)
        XCTAssertEqual(TrainMotionDetector.Settings.rer.pushBlocks, 8, "4 s en RER")
        XCTAssertEqual(TrainMotionDetector.Settings.metro.pushBlocks, 4, "2 s en métro")
    }
}

/// Les trajets enregistrés (RER C, métro 5, iPhone en main), rejoués : extraits anonymes produits par
/// `scripts/enregistrements.py capteurs` (grandeurs calculées par demi-seconde, vitesse GPS sans position, pression
/// relative, repères du voyageur ; ni gare, ni position, ni heure).
final class TrainMotionReplayTests: XCTestCase {
    struct Excerpt: Decodable {
        let mode: String
        let voiture: String?
        let etat: String
        let blocs: [[Double]]
        let pression: [[Double]]
        let gps: [[Double]]
        let pas: [Double]
        let verite: [Truth]
    }

    struct Truth: Decodable {
        let t: Double
        let state: String
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            t = try c.decode(Double.self)
            state = try c.decode(String.self)
        }
    }

    struct File: Decodable {
        let extraits: [Excerpt]
    }

    struct Score {
        var departures = 0, departuresSeen = 0, departuresWithin4s = 0
        var departureDelays: [Double] = []
        var stops = 0, stopsSeen = 0
        var stopDelays: [Double] = []
        var falseDepartures = 0, falseStops = 0
        /// Secondes « à l'arrêt » alors que la rame roulait (hors 6 s après chaque changement).
        var wronglyStopped = 0.0
        var unknownShare = 0.0

        var summary: String {
            func median(_ x: [Double]) -> String {
                guard !x.isEmpty else { return "–" }
                return String(format: "%.1f", x.sorted()[x.count / 2])
            }
            return "départs vus \(departuresSeen)/\(departures) (médiane \(median(departureDelays)) s, \(departuresWithin4s) en 4 s), "
                + "faux \(falseDepartures) · arrêts vus \(stopsSeen)/\(stops) (médiane \(median(stopDelays)) s), faux \(falseStops) · "
                + "arrêté à tort \(Int(wronglyStopped)) s"
        }
    }

    static let origin = Date(timeIntervalSince1970: 2_000_000)

    func load() throws -> [Excerpt] {
        try JSONDecoder().decode(File.self, from: Fixture.data("trajets-capteurs")).extraits
    }

    /// Rejoue un extrait ; rend les événements (avec l'heure où ils sont tombés) et l'état à chaque demi-seconde.
    func replay(_ e: Excerpt) -> (events: [(event: TrainMotionEvent, seen: Double)], states: [(t: Double, phase: TrainMotionPhase)]) {
        let detector = TrainMotionDetector(settings: .forMode(TransitMode(rawValue: e.mode)))
        if let phase = TrainMotionPhase(rawValue: e.etat), phase != .unknown { detector.assume(phase, since: Self.origin) }
        var ip = 0, ig = 0, isteps = 0
        var events: [(TrainMotionEvent, Double)] = []
        var states: [(Double, TrainMotionPhase)] = []
        for row in e.blocs {
            let t = row[0]
            while ip < e.pression.count, e.pression[ip][0] <= t {
                detector.add(pressure: e.pression[ip][1], at: Self.origin + e.pression[ip][0]); ip += 1
            }
            while ig < e.gps.count, e.gps[ig][0] <= t {
                detector.add(gpsSpeed: e.gps[ig][1], frozen: e.gps[ig][2] == 1, at: Self.origin + e.gps[ig][0]); ig += 1
            }
            while isteps < e.pas.count, e.pas[isteps] <= t {
                detector.userIsWalking(at: Self.origin + e.pas[isteps], for: 4); isteps += 1
            }
            detector.add(MotionBlock(time: Self.origin + t, vibration: row[1], peak: row[2], rotation: row[3], tilt: row[4],
                                     pushX: row[5], pushY: row[6]))
            events += detector.drainEvents().map { ($0, t) }
            states.append((t, detector.phase))
        }
        return (events, states)
    }

    func score(_ excerpts: [Excerpt]) -> Score {
        var s = Score()
        var unknown = 0, total = 0
        for e in excerpts {
            let (events, states) = replay(e)
            let end = e.blocs.last?[0] ?? 0
            let segments = e.verite.enumerated().map { i, v in (v.t, i + 1 < e.verite.count ? e.verite[i + 1].t : end, v.state) }
            var changes: [(t: Double, moving: Bool)] = []
            for i in segments.indices.dropFirst() where (segments[i].2 == "en-marche") != (segments[i - 1].2 == "en-marche") {
                changes.append((segments[i].0, segments[i].2 == "en-marche"))
            }
            let departures = changes.filter(\.moving).map(\.t)
            let stops = changes.filter { !$0.moving }.map(\.t)
            func at(_ e: (event: TrainMotionEvent, seen: Double)) -> Double { e.seen }
            for d in departures {
                s.departures += 1
                if let hit = events.first(where: { $0.event.kind == .moving && (-10...40).contains($0.seen - d) }) {
                    s.departuresSeen += 1
                    s.departureDelays.append(hit.seen - d)
                    if hit.seen - d <= 4 { s.departuresWithin4s += 1 }
                }
            }
            for d in stops {
                s.stops += 1
                if let hit = events.first(where: { $0.event.kind == .stopped && (-10...60).contains($0.seen - d) }) {
                    s.stopsSeen += 1
                    s.stopDelays.append(hit.seen - d)
                }
            }
            for e in events {
                if e.event.kind == .moving, !departures.contains(where: { (-10...40).contains(e.seen - $0) }) { s.falseDepartures += 1 }
                if e.event.kind == .stopped, !stops.contains(where: { (-10...60).contains(e.seen - $0) }) { s.falseStops += 1 }
            }
            for (t, phase) in states {
                guard let truth = segments.first(where: { $0.0 <= t && t < $0.1 })?.2,
                      !changes.contains(where: { t - $0.t >= 0 && t - $0.t < 6 }) else { continue }
                total += 1
                if phase == .unknown { unknown += 1 }
                if phase == .stopped && truth == "en-marche" { s.wronglyStopped += 0.5 }
            }
        }
        s.unknownShare = total > 0 ? Double(unknown) / Double(total) : 0
        return s
    }

    func testRecordedRERRides() throws {
        let rer = try load().filter { $0.mode == "rer" }
        XCTAssertGreaterThanOrEqual(rer.count, 20)
        let s = score(rer)
        print("RER rejoué : \(s.summary)")
        // L'app d'avant (build 93) : 7 départs vus sur 25 (37 s de retard), 23 min « arrêté » en pleine marche.
        XCTAssertGreaterThanOrEqual(Double(s.departuresWithin4s), Double(s.departures) * 0.85, "départs vus en 4 s au plus")
        XCTAssertGreaterThanOrEqual(Double(s.stopsSeen), Double(s.stops) * 0.85)
        XCTAssertLessThanOrEqual(s.wronglyStopped, 10, "plus d'« arrêté » en pleine marche")
        XCTAssertLessThanOrEqual(s.falseStops, 3)
        XCTAssertLessThanOrEqual(s.falseDepartures, 4)
        XCTAssertLessThan(s.unknownShare, 0.05, "iPhone en main : les capteurs ne se mettent plus en pause")
    }

    func testRecordedMetroRides() throws {
        let metro = try load().filter { $0.mode == "metro" }
        XCTAssertGreaterThanOrEqual(metro.count, 20)
        let s = score(metro)
        print("Métro rejoué : \(s.summary)")
        // L'app d'avant : 5 départs vus sur 27 (31 s de retard), capteurs en pause 84 % du temps (iPhone en main).
        XCTAssertGreaterThanOrEqual(Double(s.departuresSeen), Double(s.departures) * 0.7)
        XCTAssertGreaterThanOrEqual(Double(s.departuresWithin4s), Double(s.departures) * 0.4)
        XCTAssertGreaterThanOrEqual(Double(s.stopsSeen), Double(s.stops) * 0.5)
        XCTAssertLessThanOrEqual(s.falseDepartures, 6)
        XCTAssertLessThanOrEqual(s.falseStops, 6)
        XCTAssertLessThan(s.unknownShare, 0.05)
    }
}
