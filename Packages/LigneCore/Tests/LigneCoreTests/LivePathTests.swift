import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// Le tracé exact envoyé par le serveur : le véhicule suit la route ou la voie, virage compris, et s'arrête vraiment
/// à chaque arrêt.
final class LivePathTests: XCTestCase {
    private let kt = 1_796_112_000
    /// 146 m vers l'est (2,320 → 2,322), puis 111 m vers le nord (48,850 → 48,851) : un virage à angle droit.
    private let corner = [232000, 4885000, 200, 0, 0, 100]
    /// 146 m tout droit vers l'est.
    private let straight = [232000, 4885000, 200, 0]

    private func makePath(_ geometry: [Int], _ keys: [Double]) throws -> LivePath {
        try XCTUnwrap(LivePath(geometry: geometry, keys: keys, keyTime: kt))
    }

    private func at(_ seconds: Double) -> TimeInterval {
        TimeInterval(kt) + seconds
    }

    func testFollowsTheCornerInsteadOfCuttingIt() throws {
        let path = try makePath(corner, [0, 0, 60, 1])
        let before = try XCTUnwrap(path.position(at: at(30)))
        XCTAssertEqual(before.latitude, 48.85, accuracy: 1e-9, "encore sur la partie vers l'est")
        XCTAssertEqual(try XCTUnwrap(path.heading(at: at(30))), 90, accuracy: 0.5)
        // 50 s : 215 m parcourus sur 258, après le virage. En ligne droite entre les deux bouts, il serait à 2,32167.
        let after = try XCTUnwrap(path.position(at: at(50)))
        XCTAssertEqual(after.longitude, 2.322, accuracy: 1e-9, "sur la partie vers le nord : il n'a pas coupé le virage")
        XCTAssertEqual(after.latitude, 48.85061, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(path.heading(at: at(50))), 0, accuracy: 0.5)
    }

    func testHoldsInsteadOfGoingBackWhenTheDelayGrows() throws {
        // La réponse précédente le montrait aux trois quarts du tracé à 60 s ; la nouvelle l'y fait arriver à 80 s
        // (son retard a grandi) : il y attend 20 s, puis la suit.
        let earlier = try makePath(straight, [0, 0, 80, 1])
        let shown = try XCTUnwrap(earlier.position(at: at(60)))
        let fresh = try makePath(straight, [0, 0, 106.667, 1])
        let held = try XCTUnwrap(fresh.holding(shown, at: at(60)))
        let total = 146.0
        XCTAssertEqual(try XCTUnwrap(held.distance(at: at(60))), total * 0.75, accuracy: 1.5, "là où il était montré")
        XCTAssertEqual(try XCTUnwrap(held.distance(at: at(75))), total * 0.75, accuracy: 1.5, "il y attend")
        XCTAssertGreaterThan(try XCTUnwrap(held.distance(at: at(95))), total * 0.8, "puis repart")
        var last = 0.0
        for second in stride(from: 60.0, through: 110, by: 2) {
            let distance = try XCTUnwrap(held.distance(at: at(second)))
            XCTAssertGreaterThanOrEqual(distance, last - 1e-6, "jamais en arrière (\(second) s)")
            last = distance
        }
        // Déjà devant, ou loin du tracé : rien ne change.
        XCTAssertNil(fresh.holding(try XCTUnwrap(fresh.position(at: at(10))), at: at(60)), "derrière la nouvelle position")
        XCTAssertNil(fresh.holding(Coordinate(latitude: 48.86, longitude: 2.321), at: at(60)), "loin du tracé")
        // Une attente de plus de 2 min 30 : une vraie correction, il recule.
        let late = try makePath(straight, [0, 0, 400, 1])
        XCTAssertNil(late.holding(shown, at: at(60)))
    }

    func testHeadingOfThePathNearAPosition() throws {
        let path = try makePath(corner, [0, 0, 60, 1])
        XCTAssertEqual(try XCTUnwrap(path.heading(near: Coordinate(latitude: 48.85002, longitude: 2.3210))), 90, accuracy: 0.5,
                       "sur la partie vers l'est")
        XCTAssertEqual(try XCTUnwrap(path.heading(near: Coordinate(latitude: 48.8506, longitude: 2.32202))), 0, accuracy: 0.5,
                       "sur la partie vers le nord")
        XCTAssertNil(path.heading(near: Coordinate(latitude: 48.86, longitude: 2.321)), "loin du tracé")
    }

    func testStopsAtTheStationThenLeaves() throws {
        // Arrivée à mi-chemin à 30 s, 15 s à quai, départ à 45 s, au bout à 75 s.
        let path = try makePath(straight, [0, 0, 30, 0.5, 45, 0.5, 75, 1])
        let half = try XCTUnwrap(path.distance(at: at(30)))
        XCTAssertEqual(try XCTUnwrap(path.distance(at: at(35))), half, accuracy: 1e-9, "à quai")
        XCTAssertEqual(try XCTUnwrap(path.distance(at: at(44))), half, accuracy: 1e-9, "toujours à quai")
        XCTAssertEqual(try XCTUnwrap(path.position(at: at(40))).longitude, 2.321, accuracy: 1e-6, "au milieu, à l'arrêt")
        // Il freine jusqu'à l'arrêt, puis repart en accélérant.
        func speed(_ t: Double) throws -> Double {
            let after: Double = try XCTUnwrap(path.distance(at: at(t + 0.5)))
            let before: Double = try XCTUnwrap(path.distance(at: at(t - 0.5)))
            return after - before
        }
        XCTAssertLessThan(try speed(29.4), try speed(15) / 5, "presque arrêté juste avant le quai")
        XCTAssertLessThan(try speed(45.6), try speed(60) / 5, "repart doucement")
        XCTAssertTrue(path.moves(after: at(40)), "à quai, il va repartir")
        XCTAssertFalse(path.moves(after: at(80)), "au terminus")
        XCTAssertEqual(try XCTUnwrap(path.heading(at: at(40))), 90, accuracy: 0.5, "à quai, orienté le long de la voie")
    }

    func testNeverGoesBackwards() throws {
        // Le serveur arrondit : une fraction qui recule d'un rien ne fait pas reculer le véhicule.
        let path = try makePath(corner, [0, 0, 10, 0.3, 20, 0.29, 30, 0.6, 40, 0.6, 60, 1])
        var previous = -Double.infinity
        var t = -5.0
        while t <= 150 {
            let distance = try XCTUnwrap(path.distance(at: at(t)))
            XCTAssertGreaterThanOrEqual(distance, previous - 1e-9, "à \(t) s")
            previous = distance
            t += 0.25
        }
    }

    func testStaleTwoMinutesAfterTheLastKey() throws {
        let path = try makePath(straight, [0, 0, 60, 1])
        XCTAssertEqual(try XCTUnwrap(path.position(at: at(-10))).longitude, 2.32, accuracy: 1e-9, "avant : au départ")
        XCTAssertEqual(try XCTUnwrap(path.position(at: at(179))).longitude, 2.322, accuracy: 1e-9, "après : au bout")
        XCTAssertNil(path.position(at: at(181)), "trajectoire périmée")
        XCTAssertNil(path.heading(at: at(181)))
        XCTAssertNil(LivePath(geometry: [232000, 4885000], keys: [0, 0, 60, 1], keyTime: kt), "un seul point")
        XCTAssertNil(LivePath(geometry: straight, keys: [0, 0], keyTime: kt), "un seul instant")
    }

    func testTrackUsesTheExactPathWhenTheServerSendsIt() throws {
        let json = """
        {"at":1796112000,"step":10,"lines":{"C1":{"code":"68","mode":"bus","color":"","text":""}},
         "vehicles":[
           {"id":"a","line":"C1","t0":1796112000,"p":[232000,4885000,100,0,100,0,0,100],
            "g":[232000,4885000,200,0,0,100],"k":[0,0,60,1],"kt":1796112000},
           {"id":"b","line":"C1","t0":1796112000,"p":[232000,4885000,100,0,100,0,0,100]}]}
        """
        let response = try JSONDecoder().decode(LiveVehicles.self, from: Data(json.utf8))
        let exact = LiveTrack(vehicle: response.vehicles[0], step: response.step)
        let older = LiveTrack(vehicle: response.vehicles[1], step: response.step)
        XCTAssertNotNil(exact.path)
        XCTAssertNil(older.path, "serveur plus ancien : les points toutes les 10 s")
        let date = Date(timeIntervalSince1970: at(50))
        XCTAssertEqual(try XCTUnwrap(exact.position(at: date)).longitude, 2.322, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(exact.smoothPosition(at: date)).latitude,
                       try XCTUnwrap(exact.position(at: date)).latitude, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(exact.heading(at: date)), 0, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(exact.smoothHeading(at: date)), 0, accuracy: 0.5)
        XCTAssertNil(exact.heading(at: Date(timeIntervalSince1970: at(100))), "au bout : plus de flèche")
        XCTAssertNotNil(exact.smoothHeading(at: Date(timeIntervalSince1970: at(100))), "mais toujours orienté")
        XCTAssertNotNil(older.position(at: date))
    }
}
