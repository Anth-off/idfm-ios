import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// Réponse du serveur (GET /v1/vehicles) : trajectoire en cent-millièmes de degré, écarts d'un point au suivant.
private let sample = """
{"at":1796112000,"step":10,"truncated":false,
 "lines":{"C01371":{"code":"1","mode":"metro","color":"FFBE00","text":"000000"}},
 "vehicles":[{"id":"RATP:1","line":"C01371","dest":"Château de Vincennes","next":"Concorde","nextAt":1796112060,"delay":null,
   "t0":1796112000,"p":[232000,4885000,100,0,100,0,0,0]}]}
"""

final class LiveVehiclesTests: XCTestCase {
    private func decoded() throws -> LiveVehicles {
        try JSONDecoder().decode(LiveVehicles.self, from: Data(sample.utf8))
    }

    func testTrackIsDecodedFromDeltas() throws {
        let response = try decoded()
        let vehicle = try XCTUnwrap(response.vehicles.first)
        let track = vehicle.track()
        XCTAssertEqual(track.count, 4)
        XCTAssertEqual(track[0].longitude, 2.32, accuracy: 1e-9)
        XCTAssertEqual(track[0].latitude, 48.85, accuracy: 1e-9)
        XCTAssertEqual(track[2].longitude, 2.322, accuracy: 1e-9)
        XCTAssertEqual(response.lines["C01371"]?.transitMode, .metro)
        XCTAssertEqual(response.lines["C01371"]?.info.colorHex, "FFBE00")
    }

    func testPositionAndHeadingFollowTheTrack() throws {
        let response = try decoded()
        let track = LiveTrack(vehicle: response.vehicles[0], step: response.step)
        let start = Date(timeIntervalSince1970: 1_796_112_000)
        let middle = try XCTUnwrap(track.position(at: start.addingTimeInterval(5)))
        XCTAssertEqual(middle.longitude, 2.3205, accuracy: 1e-6, "à mi-chemin entre deux points")
        let heading = try XCTUnwrap(track.heading(at: start))
        XCTAssertEqual(heading, 90, accuracy: 0.5, "vers l'est")
        XCTAssertEqual(try XCTUnwrap(track.position(at: start.addingTimeInterval(60))).longitude, 2.322, accuracy: 1e-9,
                       "au bout de la trajectoire, il y reste")
        XCTAssertNil(track.position(at: start.addingTimeInterval(400)), "trajectoire périmée")
        XCTAssertEqual(try XCTUnwrap(track.position(at: start.addingTimeInterval(-30))).longitude, 2.32, accuracy: 1e-9)
    }

    /// L'heure des données (dernière réponse de PRIM au serveur) : au-delà de 4 minutes, la carte dit son retard.
    func testLateDataAreFlagged() throws {
        XCTAssertNil(try decoded().lateMinutes, "serveur sans heure des données : rien à dire")
        XCTAssertNil(try decoded().follow, "serveur plus ancien : on ne sait pas s'il peut suivre un véhicule")
        let follow = try JSONDecoder().decode(LiveVehicles.self, from: Data(#"{"at":1000,"step":10,"vehicles":[],"follow":true}"#.utf8))
        XCTAssertEqual(follow.follow, true, "suivi sur l'écran verrouillé possible")
        let fresh = try JSONDecoder().decode(LiveVehicles.self, from: Data(#"{"at":1000,"updated":910,"step":10,"vehicles":[]}"#.utf8))
        XCTAssertEqual(fresh.updated, 910)
        XCTAssertNil(fresh.lateMinutes, "90 s : la cadence normale")
        let late = try JSONDecoder().decode(LiveVehicles.self, from: Data(#"{"at":1000,"updated":580,"step":10,"vehicles":[]}"#.utf8))
        XCTAssertEqual(late.lateMinutes, 7)
    }

    func testBusesOnlyWhenZoomedIn() {
        let all: Set<String> = ["metro", "rer", "tram", "bus"]
        XCTAssertFalse(LiveMapPolicy.modes(selected: all, longitudeSpan: 0.2).contains("bus"))
        XCTAssertTrue(LiveMapPolicy.modes(selected: all, longitudeSpan: 0.05).contains("bus"))
        XCTAssertTrue(LiveMapPolicy.modes(selected: ["rer"], longitudeSpan: 0.2).contains("train"), "RER et trains ensemble")
    }

    func testOneBadVehicleDoesNotBreakTheMap() throws {
        let json = """
        {"at":1,"step":10,"lines":{"C1":{"code":"H","mode":"train","color":""}},
         "vehicles":[{"id":"a","line":"C1","t0":1,"p":[1,2]},{"id":"b"},{"id":"c","line":"C1","dest":"Persan","t0":1,"p":[1,2],"delay":null,
           "observed":{"at":1,"shift":180}}]}
        """
        let response = try JSONDecoder().decode(LiveVehicles.self, from: Data(json.utf8))
        XCTAssertEqual(response.vehicles.map(\.id), ["a", "c"], "le véhicule sans trajectoire est ignoré")
        XCTAssertEqual(response.vehicles[0].dest, "")
        XCTAssertNil(response.vehicles[0].observed, "position estimée")
        XCTAssertEqual(response.vehicles[1].observed?.shift, 180, "position réelle, 3 min de retard")
        XCTAssertFalse(response.truncated)
        let line = try XCTUnwrap(response.lines["C1"])
        XCTAssertEqual(line.color, "8A93A3", "ligne sans couleur : gris")
        XCTAssertEqual(line.text, "FFFFFF")
        XCTAssertEqual(line.info.displayName, "Train H")
    }

    func testDetailSkipsUnnamedStops() throws {
        let json = """
        {"id":"J1","line":{"id":"C01742","code":"A","mode":"rer","color":"E2231A","text":"FFFFFF"},"dest":"Marne-la-Vallée",
         "delay":120,"calls":[{"name":"Châtelet","at":10,"delay":120},{"name":"","at":20},{"name":"Gare de Lyon","at":30,"delay":null}]}
        """
        let detail = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.calls.map(\.name), ["Châtelet", "Gare de Lyon"])
        XCTAssertEqual(detail.delay, 120)
        XCTAssertNil(detail.calls[1].delay)
    }

    func testZoneHasAMarginAndStaysWithinTheServerLimits() {
        let near = LiveMapPolicy.box(latitude: 48.86, longitude: 2.35, latitudeSpan: 0.02, longitudeSpan: 0.03)
        XCTAssertEqual(near.east - near.west, 0.039, accuracy: 1e-9, "15 % de marge de chaque côté")
        XCTAssertEqual((near.east + near.west) / 2, 2.35, accuracy: 1e-9)
        XCTAssertTrue(near.contains(LiveMapPolicy.box(latitude: 48.86, longitude: 2.35, latitudeSpan: 0.02, longitudeSpan: 0.03, margin: 0)))
        let far = LiveMapPolicy.box(latitude: 48.8, longitude: 2.4, latitudeSpan: 3, longitudeSpan: 4)
        XCTAssertLessThanOrEqual(far.east - far.west, 1.4 + 1e-9)
        XCTAssertLessThanOrEqual(far.north - far.south, 0.95 + 1e-9)
        XCTAssertFalse(near.contains(far))
        XCTAssertEqual(LiveMapPolicy.limit(for: ["metro", "bus"]), 1200)
        XCTAssertEqual(LiveMapPolicy.limit(for: ["metro"]), 1000, "Paris entier sans bus : 600 à 800 véhicules")
        XCTAssertEqual(LiveMapPolicy.tickInterval(badges: true, reduced: false), 1)
        XCTAssertEqual(LiveMapPolicy.tickInterval(badges: false, reduced: false), 3)
        XCTAssertEqual(LiveMapPolicy.tickInterval(badges: false, reduced: true), 6)
    }

    func testClientSendsTheZoneAndTheAppToken() async throws {
        var seen: URLRequest?
        StubURLProtocol.handler = { request in
            seen = request
            return (200, Data(sample.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = VehicleClient(baseURL: URL(string: "https://serveur.example")!, token: "jeton", session: URLSession(configuration: config))
        let response = try await client.vehicles(west: 2.25, south: 48.81, east: 2.42, north: 48.91, modes: ["rer", "metro"])
        XCTAssertEqual(response.vehicles.count, 1)
        let url = try XCTUnwrap(seen?.url?.absoluteString)
        XCTAssertTrue(url.hasPrefix("https://serveur.example/v1/vehicles?"), url)
        XCTAssertTrue(url.contains("bbox=2.2500,48.8100,2.4200,48.9100"), url)
        XCTAssertTrue(url.contains("modes=metro,rer"), url)
        XCTAssertTrue(url.contains("horizon=120"), "trajectoire de 2 minutes : \(url)")
        XCTAssertEqual(seen?.value(forHTTPHeaderField: "X-Ligne-Token"), "jeton")
    }
}
