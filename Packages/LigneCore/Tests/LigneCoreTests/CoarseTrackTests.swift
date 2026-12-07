import XCTest
@testable import LigneCore

/// RER C du 07/12 : PRIM ne donne qu'une ligne droite d'une gare desservie à la suivante (Bibliothèque François-Mitterrand
/// → Juvisy, 15,5 km), alors que la voie longe la Seine jusqu'à 2,8 km plus à l'est. Le GPS, à ± 10 m et 130 km/h,
/// était ignoré : la rame restait affichée des kilomètres en arrière, « Sans GPS ».
final class CoarseTrackTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_765_000_000)
    let bfm = Coordinate(latitude: 48.82888, longitude: 2.37776)
    let juvisy = Coordinate(latitude: 48.68971, longitude: 2.38334)
    let bretigny = Coordinate(latitude: 48.60665, longitude: 2.30196)
    /// La rame à Choisy-le-Roi, à 2,1 km de la ligne droite Bibliothèque → Juvisy.
    let choisy = Coordinate(latitude: 48.7647, longitude: 2.4093)
    /// À 12 km à l'est : une autre ligne.
    let elsewhere = Coordinate(latitude: 48.76, longitude: 2.55)

    var rer: Leg {
        let stops = [
            StopTime(id: "bfm", name: "Bibliothèque François Mitterrand", coordinate: bfm, arrival: base, departure: base),
            StopTime(id: "juvisy", name: "Juvisy", coordinate: juvisy, arrival: base + 600, departure: base + 630),
            StopTime(id: "bretigny", name: "Brétigny", coordinate: bretigny, arrival: base + 1200, departure: base + 1200),
        ]
        let line = LineInfo(id: "line:IDFM:C01727", code: "C", mode: .rer, modeName: "RER", colorHex: "FFCE00",
                            textColorHex: "000000", direction: "Dourdan")
        return Leg(id: "rer-c", kind: .transit, departure: base, arrival: base + 1200, from: nil, to: nil, line: line, stops: stops)
    }

    var journey: Journey {
        Journey(id: "j", departure: base, arrival: base + 1200, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [rer])
    }

    func testFitWidensOnlyAlongLongStraightSegments() throws {
        let track = [bfm, juvisy, bretigny]
        let cum = PolylineMath.cumulative(track)
        let fit = try XCTUnwrap(PolylineMath.fit(choisy, onto: track, cumulative: cum))
        XCTAssertTrue(fit.coarse)
        XCTAssertEqual(fit.offset, 2120, accuracy: 60)
        XCTAssertEqual(fit.segmentLength, 15_480, accuracy: 100)
        XCTAssertEqual(fit.allowance(150), fit.segmentLength * 0.25, accuracy: 1)
        XCTAssertTrue(fit.fits(150))
        XCTAssertFalse(try XCTUnwrap(PolylineMath.fit(elsewhere, onto: track, cumulative: cum)).fits(150))
        // Sur un sommet, le plus long des deux segments compte.
        XCTAssertEqual(PolylineMath.segmentLength(at: cum[1], cumulative: cum), max(cum[1], cum[2] - cum[1]), accuracy: 1)

        // Un vrai tracé (un point tous les 400 m) ne s'élargit pas.
        let fine = (0...10).map { Coordinate(latitude: 48.80 - 0.0036 * Double($0), longitude: 2.38) }
        let aside = Coordinate(latitude: 48.782, longitude: 2.386)
        let fineFit = try XCTUnwrap(PolylineMath.fit(aside, onto: fine, cumulative: PolylineMath.cumulative(fine)))
        XCTAssertFalse(fineFit.coarse)
        XCTAssertEqual(fineFit.allowance(150), 150)
        XCTAssertFalse(fineFit.fits(150))
    }

    func testRidingTrustsAccurateGPSAlongAStraightChord() throws {
        // L'horaire croit la rame déjà repartie de Juvisy ; elle n'est qu'à Choisy.
        let now = base + 700
        let p = TripTracker.progress(for: journey, at: now, userLocation: choisy, userAccuracy: 10)
        XCTAssertEqual(p.phase, .riding)
        XCTAssertFalse(p.positionIsEstimated, "GPS précis : c'est le tracé qui est faux, pas lui")
        XCTAssertEqual(p.position, choisy)
        XCTAssertEqual(p.nextStop?.name, "Juvisy")
        XCTAssertEqual(p.stopsRemaining, 2)

        let estimate = TripTracker.progress(for: journey, at: now)
        XCTAssertTrue(estimate.positionIsEstimated)
        XCTAssertEqual(estimate.nextStop?.name, "Brétigny")
        XCTAssertEqual(estimate.stopsRemaining, 1)

        let far = TripTracker.progress(for: journey, at: now, userLocation: elsewhere, userAccuracy: 10)
        XCTAssertTrue(far.positionIsEstimated, "à 12 km de la ligne : on garde l'horaire")
        XCTAssertEqual(far.nextStop?.name, "Brétigny")

        let vague = TripTracker.progress(for: journey, at: now, userLocation: choisy, userAccuracy: 90)
        XCTAssertTrue(vague.positionIsEstimated, "GPS imprécis loin du tracé : on garde l'horaire")
    }

    func testTrainStoppedBesideAStraightChordIsNotMissed() {
        XCTAssertFalse(Missed.departure(of: rer, now: base + 200, position: choisy, speed: 0), "arrêtée en ligne, loin de la droite")
        XCTAssertTrue(Missed.departure(of: rer, now: base + 200, position: bfm, speed: 0), "restée sur le quai")
        XCTAssertTrue(Missed.departure(of: rer, now: base + 200, position: elsewhere, speed: 0), "ailleurs")
    }

    func testOnBoardAlongAStraightChordNeedsTrainSpeed() throws {
        let now = base + 300
        let match = try XCTUnwrap(OnBoard.detect(in: journey, at: choisy, course: 172, speed: 35, now: now))
        XCTAssertEqual(match.legIndex, 0)
        XCTAssertEqual(match.delta, 21, accuracy: 15)
        XCTAssertNil(OnBoard.detect(in: journey, at: choisy, course: 172, speed: 6, now: now), "à 20 km/h loin de la voie : une voiture")
        XCTAssertNil(OnBoard.detect(in: journey, at: choisy, course: 352, speed: 35, now: now), "en sens inverse")
        XCTAssertNil(OnBoard.detect(in: journey, at: elsewhere, course: 172, speed: 35, now: now), "loin de la ligne")
    }

    func testNoWrongWayAlertFromAStraightChord() throws {
        let track = [bfm, juvisy, bretigny]
        let cum = PolylineMath.cumulative(track)
        let onChord = try XCTUnwrap(PolylineMath.point(on: track, cumulative: cum, at: cum[1] / 2))
        XCTAssertNil(OnBoard.headingAgainst(leg: rer, position: onChord, course: 0, speed: 30), "la vraie voie tourne ailleurs")
    }
}

/// Portes vues au baromètre : on ne les croit pas quand elles contredisent un repère sûr ou une rame qui roule.
final class DoorCycleDoubtTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_765_000_000)

    /// Ligne 5 (07/12) : « Je suis à Bréguet-Sabin » (7), puis des portes « vues » à Richard-Lenoir (6).
    func testDoorsBehindASureAnchorAreIgnored() {
        let anchor = RideAnchor(legID: "m5", stop: 7, at: t)
        XCTAssertEqual(DoorCycleDoubt.check(open: t - 90, close: t + 17, stop: 6, legID: "m5", anchor: anchor, motion: [], gpsMovingAt: nil),
                       .behindAnchor(stop: 7))
        XCTAssertNil(DoorCycleDoubt.check(open: t + 70, close: t + 90, stop: 8, legID: "m5", anchor: anchor, motion: [], gpsMovingAt: nil),
                     "station suivante")
        XCTAssertNil(DoorCycleDoubt.check(open: t - 90, close: t + 17, stop: 6, legID: "rer", anchor: anchor, motion: [], gpsMovingAt: nil),
                     "repère d'une autre section")
    }

    /// « Je suis à Bastille », puis des portes « ouvertes » 47 s plus tard : la sortie du tunnel vers Quai de la Rapée.
    func testLateDoorsAtTheAnchorStationAreIgnored() {
        let anchor = RideAnchor(legID: "m5", stop: 8, at: t)
        XCTAssertEqual(DoorCycleDoubt.check(open: t + 47, close: t + 87, stop: 8, legID: "m5", anchor: anchor, motion: [], gpsMovingAt: nil),
                       .lateAtAnchor)
        XCTAssertNil(DoorCycleDoubt.check(open: t + 4, close: t + 30, stop: 8, legID: "m5", anchor: anchor, motion: [], gpsMovingAt: nil),
                     "ouvertes à l'arrivée")
    }

    func testDoorsWhileTheTrainMovesAreIgnored() {
        let open = t, close = t + 40
        func check(_ motion: [TrainMotionEvent], gps: Date? = nil) -> DoorCycleDoubt? {
            DoorCycleDoubt.check(open: open, close: close, stop: 3, legID: "m5", anchor: nil, motion: motion, gpsMovingAt: gps)
        }
        XCTAssertEqual(check([TrainMotionEvent(kind: .moving, at: t + 20)]), .sensorsMoving)
        XCTAssertEqual(check([TrainMotionEvent(kind: .stopped, at: t + 15)]), .sensorsMoving)
        XCTAssertNil(check([TrainMotionEvent(kind: .stopped, at: t + 15, gapStart: t - 60)]), "après une coupure, l'arrêt n'est pas daté")
        XCTAssertNil(check([TrainMotionEvent(kind: .stopped, at: t - 3), TrainMotionEvent(kind: .moving, at: close + 4)]),
                     "arrêt avant l'ouverture, départ après la fermeture")
        XCTAssertEqual(check([], gps: t + 10), .gpsMoving)
        XCTAssertNil(check([], gps: t - 30))
    }

    func testAnchorNeverMovesBackwards() {
        let anchor = RideAnchor(legID: "m5", stop: 5, at: t)
        XCTAssertEqual(anchor.noting(stop: 4, legID: "m5", at: t + 60), anchor, "jamais en arrière")
        XCTAssertEqual(anchor.noting(stop: 5, legID: "m5", at: t + 20).at, t, "à la même station, l'heure d'arrivée")
        XCTAssertEqual(anchor.noting(stop: 5, legID: "m5", at: t - 5).at, t - 5)
        XCTAssertEqual(anchor.noting(stop: 6, legID: "m5", at: t + 90), RideAnchor(legID: "m5", stop: 6, at: t + 90))
        XCTAssertEqual(anchor.noting(stop: 1, legID: "rer", at: t + 90), RideAnchor(legID: "rer", stop: 1, at: t + 90), "autre section")
    }
}

final class RealtimeShiftTests: XCTestCase {
    /// RER C (07/12, 18:18) : −87 s annoncées à la descente alors que la rame arrivait à Bibliothèque dans 50 s.
    func testEarlyArrivalDoesNotPullAnImminentStop() {
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        let stops = (0..<4).map { k in
            StopTime(id: "s\(k)", name: "Gare \(k)", coordinate: nil, arrival: base + Double(k) * 180, departure: base + Double(k) * 180 + 30)
        }
        let leg = Leg(id: "rer", kind: .transit, departure: base, arrival: base + 540, from: nil, to: nil, stops: stops)
        let now = base + 130
        XCTAssertEqual(leg.realtimeShiftStart(from: 1, delta: -87, now: now), 2, "l'arrêt tout proche garde son heure")
        XCTAssertEqual(leg.realtimeShiftStart(from: 1, delta: 120, now: now), 1, "un retard se reporte tout de suite")
        XCTAssertEqual(leg.realtimeShiftStart(from: 1, delta: -87, now: base - 200), 1, "arrêt encore loin : on décale")
        XCTAssertEqual(leg.realtimeShiftStart(from: 3, delta: -87, now: base + 500), 3, "le terminus reste décalé")

        let journey = Journey(id: "j", departure: base, arrival: base + 540, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
        let shifted = journey.delayed(by: -87, fromLeg: 0, stop: leg.realtimeShiftStart(from: 1, delta: -87, now: now))
        XCTAssertEqual(shifted.legs[0].stops[1].arrival, stops[1].arrival, "Bibliothèque n'arrive pas plus tôt")
        XCTAssertEqual(shifted.legs[0].stops[3].arrival, stops[3].arrival - 87)
    }
}
