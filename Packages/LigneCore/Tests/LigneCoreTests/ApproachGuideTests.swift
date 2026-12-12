import Foundation
import XCTest
@testable import LigneCore

/// La carte du haut en marchant vers la première ligne, ou en attendant l'heure de partir : quand partir, où aller, en
/// combien de minutes, quelle ligne à quelle heure, avec quelle marge. Plus de « 0 min · Départ dans » à 300 m de
/// l'arrêt, qu'on lisait comme un bus déjà parti.
final class ApproachGuideTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 300_000)

    private func line(_ mode: TransitMode, _ code: String) -> LineInfo {
        LineInfo(id: "line:\(code)", code: code, mode: mode, modeName: "Ligne", colorHex: "A0006E", textColorHex: "FFFFFF",
                 direction: "Terminus Nord (Ville)")
    }

    /// 5 min à pied jusqu'à l'arrêt, 1 min d'attente prévue, la ligne, puis la marche jusqu'à l'arrivée.
    private func journey(_ mode: TransitMode = .bus, code: String = "27", startsWithWalk: Bool = true) -> Journey {
        let stops = [
            StopTime(id: "s1", name: "Place du Marché (Ville)", coordinate: Coordinate(latitude: 48.90, longitude: 2.30),
                     arrival: t0 + 360, departure: t0 + 360),
            StopTime(id: "s2", name: "Terminus Nord", coordinate: Coordinate(latitude: 48.95, longitude: 2.35),
                     arrival: t0 + 1500, departure: t0 + 1500),
        ]
        var legs = [
            Leg(id: "walk", kind: .walk, departure: t0, arrival: t0 + 300, from: nil, to: nil),
            Leg(id: "wait", kind: .wait, departure: t0 + 300, arrival: t0 + 360, from: nil, to: nil),
            Leg(id: "ride", kind: .transit, departure: t0 + 360, arrival: t0 + 1500, from: nil, to: nil, line: line(mode, code), stops: stops),
            Leg(id: "end", kind: .walk, departure: t0 + 1500, arrival: t0 + 1600, from: nil, to: nil),
        ]
        if !startsWithWalk { legs.removeFirst(2) }
        return Journey(id: "j", departure: startsWithWalk ? t0 : t0 + 360, arrival: t0 + 1600, transfers: 0,
                       walkingDuration: 400, fareCents: nil, status: nil, legs: legs)
    }

    private func guide(at now: Date, distance: Double? = nil, atQuay: Bool = false, trip: Journey? = nil) -> TransferGuide? {
        let progress = TripTracker.progress(for: trip ?? journey(), at: now)
        return TransferGuide.make(progress: progress, distanceToQuay: distance, atQuay: atQuay, platform: nil, now: now)
    }

    private var busTime: String { LigneFormat.time(t0 + 360) }

    /// Avant l'heure de partir : « Partez dans 5 min », l'arrêt à rejoindre, la marche et l'heure du bus.
    func testBeforeLeavingSaysWhenToLeave() throws {
        let now = t0 - 300
        XCTAssertEqual(TripTracker.progress(for: journey(), at: now).phase, .notStarted)
        let g = try XCTUnwrap(guide(at: now))
        XCTAssertEqual(g.caption, "Partez dans")
        XCTAssertEqual(g.minutes, 5)
        XCTAssertTrue(g.isCountdown)
        XCTAssertEqual(g.headline, "Place du Marché", "l'arrêt à rejoindre, sans la commune")
        XCTAssertEqual(g.departure, "5 min à pied · Bus 27 à \(busTime)")
        XCTAssertEqual(g.urgency, .relaxed)
    }

    /// À moins d'une minute de l'heure de partir : la marche, avec la marge sur le bus.
    func testTimeToGoSaysWalkAndMargin() throws {
        let g = try XCTUnwrap(guide(at: t0 - 45))
        XCTAssertEqual(g.caption, "À pied jusqu'à l'arrêt")
        XCTAssertFalse(g.isCountdown)
        XCTAssertEqual(g.minutes, 5, "la marche prévue")
        XCTAssertEqual(g.departure, "Bus 27 à \(busTime) · 2 min d'avance")
    }

    /// Le cas du 12/12 : en route, à 310 m de l'arrêt, le bus dans 5 min. La marche vient du GPS, et ça se joue à la
    /// minute.
    func testWalkingWithGPSSaysHurry() throws {
        let now = t0 + 60
        XCTAssertEqual(TripTracker.progress(for: journey(), at: now).phase, .walking)
        let g = try XCTUnwrap(guide(at: now, distance: 310))
        XCTAssertEqual(g.minutes, 5, "310 m : un peu moins de 5 min à pied")
        XCTAssertEqual(g.headline, "Place du Marché")
        XCTAssertEqual(g.urgency, .hurry)
        XCTAssertEqual(g.departure, "Bus 27 à \(busTime) · pressez le pas")
        XCTAssertEqual(g.line.code, "27")
    }

    func testTooFarSaysYouMayMissIt() throws {
        let g = try XCTUnwrap(guide(at: t0 + 200, distance: 400))
        XCTAssertEqual(g.urgency, .compromised)
        XCTAssertEqual(g.departure, "Bus 27 à \(busTime) · vous risquez de le manquer")
    }

    /// Plus loin de l'arrêt que prévu : le GPS avance l'heure de partir.
    func testGPSFartherThanPlannedAdvancesTheCountdown() throws {
        let g = try XCTUnwrap(guide(at: t0 - 300, distance: 600))
        XCTAssertTrue(g.isCountdown)
        XCTAssertEqual(g.minutes, 1, "600 m demandent près de 10 min : il reste à peine plus d'une minute avant de partir")
        XCTAssertEqual(g.departure, "10 min à pied · Bus 27 à \(busTime)")
        XCTAssertFalse(try XCTUnwrap(guide(at: t0 - 300, distance: 700)).isCountdown, "700 m : il fallait déjà partir")
    }

    /// Déjà à l'arrêt : pas de guide, la carte d'attente dit quand passe le bus.
    func testAtTheStopNoGuide() {
        XCTAssertNil(guide(at: t0 - 300, distance: 5, atQuay: true))
        XCTAssertNil(guide(at: t0 + 60, distance: 5, atQuay: true))
    }

    /// L'horaire dit « à l'arrêt » (attente prévue) mais le GPS voit encore loin : toujours l'arrêt à rejoindre, comme
    /// pendant la marche, et pas le nom de la ligne comme en correspondance.
    func testScheduledWaitAtTheFirstStopKeepsTheStopName() throws {
        let now = t0 + 320
        let progress = TripTracker.progress(for: journey(), at: now)
        XCTAssertEqual(progress.phase, .waiting)
        XCTAssertFalse(progress.afterTransit)
        let g = try XCTUnwrap(guide(at: now, distance: 150))
        XCTAssertEqual(g.headline, "Place du Marché")
        XCTAssertEqual(g.caption, "À pied jusqu'à l'arrêt")
    }

    /// RER et métro : la gare ou la station, et la ligne nommée dans l'heure de passage.
    func testRailAndMetroWording() throws {
        let rer = try XCTUnwrap(guide(at: t0 + 60, distance: 200, trip: journey(.rer, code: "B")))
        XCTAssertEqual(rer.caption, "À pied jusqu'à la gare")
        XCTAssertTrue(rer.departure.hasPrefix("RER B à "), rer.departure)
        let metro = try XCTUnwrap(guide(at: t0 + 60, distance: 200, trip: journey(.metro, code: "4")))
        XCTAssertEqual(metro.caption, "À pied jusqu'à la station")
        XCTAssertTrue(metro.departure.hasPrefix("Métro 4 à "), metro.departure)
    }

    /// Un trajet qui commence par la ligne : sans GPS, la carte « Départ dans » suffit ; avec le GPS loin de l'arrêt,
    /// on dit quand partir.
    func testTripStartingAtTheStop() throws {
        let trip = journey(startsWithWalk: false)
        XCTAssertNil(guide(at: t0, trip: trip))
        let g = try XCTUnwrap(guide(at: t0, distance: 300, trip: trip))
        XCTAssertTrue(g.isCountdown, "6 min avant le bus, à moins de 5 min à pied")
        XCTAssertEqual(g.minutes, 1)
    }

    /// La marche finale, vers l'arrivée : pas de ligne à prendre, pas de guide.
    func testFinalWalkHasNoGuide() {
        XCTAssertNil(guide(at: t0 + 1550, distance: 100))
    }

    /// La Live Activity (et la barre réduite) disent la même chose que la carte du haut, sans le GPS.
    func testLiveActivityTexts() {
        let trip = journey()
        let before = TripTexts.make(progress: TripTracker.progress(for: trip, at: t0 - 300), journey: trip, now: t0 - 300)
        XCTAssertEqual(before.caption, "Partez dans")
        XCTAssertEqual(before.bigValue, "5")
        XCTAssertEqual(before.headline, "Place du Marché")
        XCTAssertEqual(before.next, "5 min à pied · Bus 27 à \(busTime)")
        XCTAssertEqual(before.line?.code, "27")

        let walking = TripTexts.make(progress: TripTracker.progress(for: trip, at: t0 + 60), journey: trip, now: t0 + 60)
        XCTAssertEqual(walking.caption, "À pied jusqu'à l'arrêt")
        XCTAssertEqual(walking.bigValue, "4", "il reste 4 min de marche prévue")
        XCTAssertEqual(walking.next, "Bus 27 à \(busTime) · 1 min d'avance", "la minute d'attente prévue à l'arrêt")

        let last = TripTexts.make(progress: TripTracker.progress(for: trip, at: t0 + 1550), journey: trip, now: t0 + 1550)
        XCTAssertEqual(last.caption, "Marchez jusqu'à", "vers l'arrivée : la carte habituelle")
    }
}
