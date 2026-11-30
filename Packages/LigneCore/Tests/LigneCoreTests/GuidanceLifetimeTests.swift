import XCTest
@testable import LigneCore

/// La localisation ne reste jamais active au-delà du trajet réellement suivi.
final class GuidanceLifetimeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSensorsStartTwentyMinutesBeforeDeparture() {
        XCTAssertFalse(GuidanceLifetime.sensorsNeeded(now: now, departure: now.addingTimeInterval(25 * 60)))
        XCTAssertFalse(GuidanceLifetime.sensorsNeeded(now: now, departure: now.addingTimeInterval(3 * 3600)))
        XCTAssertTrue(GuidanceLifetime.sensorsNeeded(now: now, departure: now.addingTimeInterval(20 * 60)))
        XCTAssertTrue(GuidanceLifetime.sensorsNeeded(now: now, departure: now.addingTimeInterval(2 * 60)))
        XCTAssertTrue(GuidanceLifetime.sensorsNeeded(now: now, departure: now.addingTimeInterval(-600)), "départ passé")
    }

    func testThreeMissedTrainsInARowMeanTheTripIsNotFollowed() {
        let arrival = now.addingTimeInterval(1800)
        XCTAssertEqual(GuidanceLifetime.verdict(now: now, expectedArrival: arrival, isRiding: false, missedInARow: 2), .keep)
        XCTAssertEqual(GuidanceLifetime.verdict(now: now, expectedArrival: arrival, isRiding: false, missedInARow: 3), .notFollowed)
    }

    func testLongAfterTheExpectedArrival() {
        func at(_ minutes: Double, riding: Bool) -> GuidanceLifetime.Verdict {
            GuidanceLifetime.verdict(now: now.addingTimeInterval(minutes * 60), expectedArrival: now, isRiding: riding, missedInARow: 0)
        }
        XCTAssertEqual(at(59, riding: false), .keep)
        XCTAssertEqual(at(61, riding: false), .expired)
        XCTAssertEqual(at(61, riding: true), .keep, "RER très en retard : on suit toujours la rame")
        XCTAssertEqual(at(179, riding: true), .keep)
        XCTAssertEqual(at(181, riding: true), .expired)
    }
}
