import XCTest
@testable import LigneCore

/// Le baromètre voit les portes s'ouvrir et se fermer (M-Loc) ; l'iPhone en main n'y change rien.
final class DoorPressureTests: XCTestCase {
    private var noise: UInt64 = 7
    private func jitter(_ amplitude: Double) -> Double {
        noise = noise &* 6364136223846793005 &+ 1442695040888963407
        return (Double(noise >> 11) / Double(1 << 53) - 0.5) * 2 * amplitude
    }

    /// Une pression échantillonnée à 1 Hz : `profile(t)` en hPa, plus 0,01 hPa de bruit.
    private func feed(_ detector: DoorPressureDetector, from start: Date, seconds: Int, profile: (Double) -> Double) -> [DoorPressureDetector.Event] {
        var events: [DoorPressureDetector.Event] = []
        for s in 0..<seconds {
            detector.add(pressure: profile(Double(s)) + jitter(0.01), at: start.addingTimeInterval(Double(s)))
            events += detector.drainEvents()
        }
        return events
    }

    func testDoorsOpenAndCloseAtAStation() throws {
        let detector = DoorPressureDetector()
        let start = Date(timeIntervalSince1970: 10_000)
        // Rame à quai à 40 s ; portes ouvertes de 42 à 67 s (−0,35 hPa), puis départ.
        let events = feed(detector, from: start, seconds: 100) { t in
            var p = 1012.0
            if t >= 42 && t < 67 { p -= 0.35 }
            if t >= 70 { p += 0.015 * (t - 70) }  // la rame repart dans une pente (4 %)
            return p
        }
        let cycle = try XCTUnwrap(events.compactMap { e -> (Date, Date)? in
            if case .cycle(let open, let close) = e { return (open, close) }
            return nil
        }.first)
        XCTAssertEqual(cycle.0.timeIntervalSince(start), 42, accuracy: 2)
        XCTAssertEqual(cycle.1.timeIntervalSince(start), 67, accuracy: 2)
    }

    /// Rame qui roule (pente), rame qui croise (onde brève), iPhone levé de 40 cm : pas de portes.
    func testNoDoorsWhileRunningOrHandlingThePhone() {
        let detector = DoorPressureDetector()
        let start = Date(timeIntervalSince1970: 20_000)
        let events = feed(detector, from: start, seconds: 180) { t in
            var p = 1010.0 - 0.03 * t                         // en marche, la pression change sans cesse
            if t >= 60 && t < 62 { p += 0.6 }                 // onde d'une rame qui croise
            if t >= 100 && t < 140 { p += 0.05 }              // iPhone levé à hauteur des yeux (≈ 40 cm)
            return p
        }
        XCTAssertTrue(events.isEmpty, "\(events)")
    }

    func testAStairwayIsNotADoor() {
        let detector = DoorPressureDetector()
        let start = Date(timeIntervalSince1970: 30_000)
        // 4 m d'escalier en 12 s (+0,48 hPa), puis le quai.
        let events = feed(detector, from: start, seconds: 80) { t in
            1008 + 0.04 * min(12, max(0, t - 30))
        }
        XCTAssertTrue(events.isEmpty, "\(events)")
    }

    func testDockedStationFromTheSchedule() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let stops = journey.legs[1].stops
        XCTAssertEqual(journey.stopIndex(dockedAt: stops[3].arrival.addingTimeInterval(15), legIndex: 1), 3)
        // Entre deux stations, à mi-chemin : on ne devine pas.
        let middle = stops[3].departure.addingTimeInterval(stops[4].arrival.timeIntervalSince(stops[3].departure) / 2)
        XCTAssertNil(journey.stopIndex(dockedAt: middle, legIndex: 1))

        // Portes ouvertes à la station 3, 40 s plus tard que prévu : arrivée et départ recalés.
        let open = stops[3].arrival.addingTimeInterval(43)
        let close = open.addingTimeInterval(20)
        let retimed = journey.doorCycle(legIndex: 1, stopIndex: 3, open: open, close: close)
        XCTAssertEqual(retimed.legs[1].stops[3].arrival, open.addingTimeInterval(-3))
        XCTAssertEqual(retimed.legs[1].stops[3].departure, close.addingTimeInterval(3))
        XCTAssertGreaterThan(retimed.legs[1].stops[4].arrival, stops[4].arrival)
    }
}
