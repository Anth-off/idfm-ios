import XCTest
@testable import LigneCore

/// Plus de solutions : la ligne principale de la meilleure est écartée pour en voir d'autres, sans doublon à la fusion.
final class JourneyVarietyTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 500_000)

    private func leg(_ id: String, line: String, code: String, from: String, departure: Double, arrival: Double) -> Leg {
        let info = LineInfo(id: line, code: code, mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Zone Nord")
        let stops = [
            StopTime(id: "\(id)-a", name: from, coordinate: nil, arrival: base + departure, departure: base + departure),
            StopTime(id: "\(id)-b", name: "Zone Nord", coordinate: nil, arrival: base + arrival, departure: base + arrival),
        ]
        return Leg(id: id, kind: .transit, departure: base + departure, arrival: base + arrival, from: nil, to: nil, line: info, stops: stops)
    }

    private func journey(_ id: String, _ legs: [Leg]) -> Journey {
        Journey(id: id, departure: legs.first!.departure, arrival: legs.last!.arrival, transfers: legs.count - 1,
                walkingDuration: 0, fareCents: nil, status: nil, legs: legs)
    }

    func testLinesToAvoidAreTheLongestThenTheFirst() {
        let best = journey("0", [leg("a", line: "line:14", code: "14", from: "Place du Marché", departure: 0, arrival: 300),
                                 leg("b", line: "line:27", code: "27", from: "Mairie", departure: 360, arrival: 1800)])
        let later = journey("1", [leg("c", line: "line:9", code: "9", from: "Place du Marché", departure: 600, arrival: 2400)])
        XCTAssertEqual(JourneyVariety.linesToAvoid(in: [later, best], alreadyAvoided: []), ["line:27", "line:14"])
        XCTAssertEqual(JourneyVariety.linesToAvoid(in: [later, best], alreadyAvoided: ["line:27"]), ["line:14"])
        XCTAssertEqual(JourneyVariety.linesToAvoid(in: [], alreadyAvoided: []), [])
    }

    func testMergeKeepsOtherRoutesOnceWithUniqueIDs() {
        let bus27 = journey("0", [leg("a", line: "line:27", code: "27", from: "Gare Routière", departure: 0, arrival: 900)])
        let bus27Later = journey("1", [leg("b", line: "line:27", code: "27", from: "Gare Routière", departure: 1200, arrival: 2100)])
        // La même solution revenue dans la recherche sans une autre ligne : un doublon.
        let again = journey("0", [leg("c", line: "line:27", code: "27", from: "Gare Routière", departure: 20, arrival: 930)])
        // Une autre ligne, d'un arrêt voisin, numérotée « 0 » elle aussi par PRIM.
        let bus12 = journey("0", [leg("d", line: "line:12", code: "12", from: "Gare Routière Nord", departure: 300, arrival: 1300)])
        let merged = JourneyVariety.merge([[bus27, bus27Later], [again, bus12]])
        XCTAssertEqual(merged.map { $0.transitLegs[0].line!.code }, ["27", "27", "12"])
        XCTAssertEqual(Set(merged.map(\.id)).count, 3)
        XCTAssertEqual(JourneyVariety.merge([[bus27, bus27Later], [bus12]], limit: 2).count, 2)
    }
}
