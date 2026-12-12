import XCTest
@testable import LigneCore

/// Longue attente à la gare routière : un autre bus, d'un arrêt voisin, arrive plus tôt au même endroit.
final class EarlierOptionTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 400_000)

    private func bus(_ id: String, code: String, from: String, to: String, departure: Double, arrival: Double) -> Leg {
        let line = LineInfo(id: "line:\(code)", code: code, mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: to)
        let stops = [
            StopTime(id: "\(id)-a", name: from, coordinate: Coordinate(latitude: 48.90, longitude: 2.50), arrival: base + departure, departure: base + departure),
            StopTime(id: "\(id)-b", name: to, coordinate: Coordinate(latitude: 48.92, longitude: 2.52), arrival: base + arrival, departure: base + arrival),
        ]
        return Leg(id: id, kind: .transit, departure: base + departure, arrival: base + arrival, from: nil, to: nil, line: line, stops: stops)
    }

    private func journey(_ legs: [Leg]) -> Journey {
        Journey(id: legs.map(\.id).joined(), departure: legs.first!.departure, arrival: legs.last!.arrival, transfers: 0,
                walkingDuration: 0, fareCents: nil, status: nil, legs: legs)
    }

    /// Le bus 64 dans 20 min (attente longue) ; le 27 part dans 8 min d'un arrêt voisin et arrive 11 min plus tôt.
    func testProposesTheEarlierBusToTheSamePlace() throws {
        let walk = Leg(id: "w", kind: .walk, departure: base, arrival: base + 120, from: nil, to: nil)
        let current = journey([walk, bus("b64", code: "64", from: "Gare Routière", to: "Centre Commercial", departure: 20 * 60, arrival: 29 * 60)])
        let wait = try XCTUnwrap(EarlierOption.nextWait(in: current, now: base, riding: nil))
        XCTAssertEqual(wait.legIndex, 1)
        XCTAssertGreaterThanOrEqual(wait.wait, EarlierOption.longWait)

        let other = journey([bus("b27", code: "27", from: "Gare Routière Nord", to: "Centre Commercial", departure: 8 * 60, arrival: 18 * 60)])
        let same = journey([bus("b64bis", code: "64", from: "Gare Routière", to: "Centre Commercial", departure: 20 * 60, arrival: 29 * 60)])
        let slightlyBetter = journey([bus("b12", code: "12", from: "Place du Marché", to: "Centre Commercial", departure: 15 * 60, arrival: 27 * 60)])
        let best = try XCTUnwrap(EarlierOption.pick([same, slightlyBetter, other], current: current, from: base))
        XCTAssertEqual(best.transitLegs.first?.line?.code, "27")
        XCTAssertEqual(EarlierOption.reason(for: best, current: current),
                       "Plus tôt : \(best.transitLegs[0].line!.displayName) à \(LigneFormat.time(base + 480)) depuis Gare Routière Nord, arrivée à \(LigneFormat.time(base + 1080)) au lieu de \(LigneFormat.time(base + 1740))")
        // Rien qui fasse gagner 3 min : on ne dérange pas.
        XCTAssertNil(EarlierOption.pick([same, slightlyBetter], current: current, from: base))
        // Un bus déjà parti ne compte pas.
        let gone = journey([bus("b9", code: "9", from: "Gare Routière", to: "Centre Commercial", departure: -120, arrival: 9 * 60)])
        XCTAssertNil(EarlierOption.pick([gone], current: current, from: base))
    }

    /// Dans la rame d'avant : l'attente se compte depuis la fin de la correspondance, pas depuis maintenant.
    func testWaitAfterTheCurrentRide() throws {
        let ride = bus("nav", code: "N", from: "Zone Nord", to: "Gare Routière", departure: 0, arrival: 4 * 60)
        let transfer = Leg(id: "t", kind: .transfer, departure: base + 240, arrival: base + 480, from: nil, to: nil)
        let next = bus("b64", code: "64", from: "Gare Routière", to: "Centre Commercial", departure: 24 * 60, arrival: 33 * 60)
        let current = journey([ride, transfer, next])
        let wait = try XCTUnwrap(EarlierOption.nextWait(in: current, now: base + 60, riding: 0))
        XCTAssertEqual(wait.legIndex, 2)
        XCTAssertEqual(wait.wait, 16 * 60, accuracy: 1)
        // Correspondance serrée : pas d'attente longue.
        let tight = journey([ride, transfer, bus("b64", code: "64", from: "Gare Routière", to: "Centre Commercial", departure: 10 * 60, arrival: 19 * 60)])
        XCTAssertLessThan(try XCTUnwrap(EarlierOption.nextWait(in: tight, now: base + 60, riding: 0)).wait, EarlierOption.longWait)
    }
}
