import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// La carte en relief : l'ambiance d'après le soleil, le modèle de chaque véhicule, sa taille et son mouvement adouci.
final class LiveMap3DTests: XCTestCase {
    private let paris = (latitude: 48.8566, longitude: 2.3522)

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    func testSunOverParis() {
        // 6 décembre : lever vers 8 h 28, coucher vers 16 h 54 (heure de Paris), soleil à 18° à midi solaire.
        let noon = SunPosition(date: date("2026-12-06T11:50:00Z"), latitude: paris.latitude, longitude: paris.longitude)
        XCTAssertEqual(noon.altitude, 18.2, accuracy: 1)
        // 21 juin à midi solaire : 64,6°.
        let summer = SunPosition(date: date("2026-06-21T11:52:00Z"), latitude: paris.latitude, longitude: paris.longitude)
        XCTAssertEqual(summer.altitude, 64.6, accuracy: 1)
        XCTAssertTrue(SunPosition(date: date("2026-12-06T08:00:00Z"), latitude: paris.latitude, longitude: paris.longitude).isMorning)
        XCTAssertFalse(SunPosition(date: date("2026-12-06T15:00:00Z"), latitude: paris.latitude, longitude: paris.longitude).isMorning)
    }

    func testAmbianceFollowsTheSun() {
        func at(_ text: String) -> MapAmbiance { MapAmbiance.at(date(text), latitude: paris.latitude, longitude: paris.longitude) }
        XCTAssertEqual(at("2026-12-06T12:00:00Z"), .day)
        XCTAssertEqual(at("2026-12-06T07:20:00Z"), .dawn, "8 h 20 à Paris, juste avant le lever")
        XCTAssertEqual(at("2026-12-06T16:00:00Z"), .dusk, "17 h, juste après le coucher")
        XCTAssertEqual(at("2026-12-06T17:22:00Z"), .night, "18 h 22 : la nuit, comme dans la vidéo")
        XCTAssertEqual(at("2026-12-06T02:00:00Z"), .night)
        XCTAssertEqual(at("2026-06-21T19:00:00Z"), .day, "21 h en été, il fait encore jour")
        XCTAssertTrue(MapAmbiance.night.isDark)
        XCTAssertFalse(MapAmbiance.dawn.isDark)
    }

    func testModelOfEachLine() {
        func model(_ code: String, _ mode: String) -> String { LiveVehicleModel.of(LiveLine(code: code, mode: mode, color: "", text: "")).name }
        XCTAssertEqual(model("1", "metro"), "metro6")
        XCTAssertEqual(model("14", "metro"), "metro8")
        XCTAssertEqual(model("7B", "metro"), "metro3")
        XCTAssertEqual(model("13", "metro"), "metro5")
        XCTAssertEqual(model("B", "rer"), "rerb")
        XCTAssertEqual(model("A", "rer"), "rer")
        XCTAssertEqual(model("H", "train"), "train")
        XCTAssertEqual(model("T3a", "tram"), "tram")
        XCTAssertEqual(model("C1", "cable"), "cabine")
        XCTAssertEqual(model("38", "bus"), "bus")
        XCTAssertEqual(Set(LiveVehicleModel.all.map(\.name)).count, LiveVehicleModel.all.count)
    }

    func testSmallVehiclesGrowWhenZoomingOut() {
        let latitude = 48.85
        // Au zoom 17, un bus de 12 m mesure ~30 points : taille réelle.
        XCTAssertEqual(LiveMapPolicy.modelScale(zoom: 17, length: 12, latitude: latitude), 1)
        // Au zoom 15, ~7,6 points : grossi au plafond (2,5).
        XCTAssertEqual(LiveMapPolicy.modelScale(zoom: 15, length: 12, latitude: latitude), 2.5)
        // Au zoom 16, ~15 points : grossi pour en faire 28.
        let points16 = 12 / LiveMapPolicy.metersPerPoint(zoom: 16, latitude: latitude)
        XCTAssertEqual(LiveMapPolicy.modelScale(zoom: 16, length: 12, latitude: latitude), 28 / points16, accuracy: 1e-9)
        // Une rame de RER B (209 m) garde sa taille réelle, même au zoom 15.
        XCTAssertEqual(LiveMapPolicy.modelScale(zoom: 15, length: 209, latitude: latitude), 1)
        XCTAssertEqual(LiveMapPolicy.metersPerPoint(zoom: 15, latitude: 0), 2.3887, accuracy: 1e-3)
    }

    func testAnimationPaceFollowsTheZoom() {
        XCTAssertEqual(LiveMapPolicy.frameInterval(zoom: 16, models: true, following: false, reduced: false), 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(LiveMapPolicy.frameInterval(zoom: 16, models: false, following: false, reduced: false), 0.25)
        XCTAssertEqual(LiveMapPolicy.frameInterval(zoom: 13, models: true, following: false, reduced: false), 0.25)
        XCTAssertEqual(LiveMapPolicy.frameInterval(zoom: 11, models: true, following: false, reduced: true), 2)
        XCTAssertEqual(LiveMapPolicy.frameInterval(zoom: 11, models: true, following: true, reduced: false), 1.0 / 30, accuracy: 1e-9,
                       "un véhicule suivi avance en douceur à tous les zooms")
    }

    func testLineColorsAndOrder() {
        XCTAssertEqual(LiveLine(code: "1", mode: "metro", color: "ffcd00", text: "000000").cssColor, "#FFCD00")
        XCTAssertEqual(LiveLine(code: "1", mode: "metro", color: "#003CA6", text: "").cssColor, "#003CA6")
        XCTAssertEqual(LiveLine(code: "1", mode: "metro", color: "bleu", text: "").cssColor, "#8A93A3")
        XCTAssertGreaterThan(LiveLine(code: "A", mode: "rer", color: "", text: "").mapPriority,
                             LiveLine(code: "38", mode: "bus", color: "", text: "").mapPriority)
    }

    func testTouchingAVehicle() {
        // Un véhicule vu de près : un segment de (100, 100) à (100, 200) à l'écran.
        XCTAssertEqual(LiveMapHitTest.distance((110, 150), toSegment: (100, 100), (100, 200)), 10, accuracy: 1e-9)
        XCTAssertEqual(LiveMapHitTest.distance((100, 230), toSegment: (100, 100), (100, 200)), 30, accuracy: 1e-9)
        XCTAssertEqual(LiveMapHitTest.distance((103, 104), toSegment: (100, 100), (100, 100)), 5, accuracy: 1e-9)
        let best = LiveMapHitTest.best([(id: "bus", distance: 6, priority: 1), (id: "rer", distance: 8, priority: 4),
                                        (id: "loin", distance: 40, priority: 4)], tolerance: 22)
        XCTAssertEqual(best, "rer", "à distance presque égale, le RER")
        XCTAssertEqual(LiveMapHitTest.best([(id: "bus", distance: 2, priority: 1), (id: "rer", distance: 15, priority: 4)], tolerance: 22), "bus")
        XCTAssertNil(LiveMapHitTest.best([(id: "loin", distance: 40, priority: 4)], tolerance: 22))
    }

    func testOffsetAlongAHeading() {
        let start = Coordinate(latitude: 48.85, longitude: 2.35)
        let north = start.offset(meters: 100, bearing: 0)
        XCTAssertEqual(start.distance(to: north), 100, accuracy: 0.5)
        XCTAssertGreaterThan(north.latitude, start.latitude)
        let east = start.offset(meters: 100, bearing: 90)
        XCTAssertEqual(start.distance(to: east), 100, accuracy: 0.5)
        XCTAssertGreaterThan(east.longitude, start.longitude)
    }

    func testPitchedMapAsksForANearbyArea() {
        // Zoom 17, carte de 390 points : 0,0021° vue d'aplomb ; la zone demandée en garde au plus six fois.
        let span = LiveMapPolicy.cappedSpan(visibleLongitudeSpan: 0.3, visibleLatitudeSpan: 0.2, zoom: 17, widthPoints: 390, latitude: 48.85)
        XCTAssertEqual(span.longitude, 360 * 390 / (512 * 131_072) * 6, accuracy: 1e-9)
        XCTAssertLessThan(span.latitude, span.longitude)
        let flat = LiveMapPolicy.cappedSpan(visibleLongitudeSpan: 0.002, visibleLatitudeSpan: 0.003, zoom: 17, widthPoints: 390, latitude: 48.85)
        XCTAssertEqual(flat.longitude, 0.002, "zone visible plus petite : gardée")
        let far = LiveMapPolicy.cappedSpan(visibleLongitudeSpan: 3, visibleLatitudeSpan: 2, zoom: 8, widthPoints: 390, latitude: 48.85)
        XCTAssertEqual(far.longitude, 0.4)
    }

    /// Vers l'est à vitesse constante, un arrêt de 10 s, puis le départ.
    private func track() -> LiveTrack {
        let deltas = [232_000, 4_885_000, 50, 0, 50, 0, 0, 0, 50, 0, 50, 0]
        let vehicle = LiveVehicle(id: "v", line: "l", dest: "", next: "", nextAt: 0, delay: nil, t0: 1000, p: deltas)
        return LiveTrack(vehicle: vehicle, step: 10)
    }

    func testSmoothMotionPassesThroughEachPoint() throws {
        let track = track()
        for second in [1000.0, 1010, 1020, 1030, 1040] {
            let smooth = try XCTUnwrap(track.smoothPosition(at: Date(timeIntervalSince1970: second)))
            let linear = try XCTUnwrap(track.position(at: Date(timeIntervalSince1970: second)))
            XCTAssertEqual(smooth.longitude, linear.longitude, accuracy: 1e-9)
            XCTAssertEqual(smooth.latitude, linear.latitude, accuracy: 1e-9)
        }
        // Vitesse constante : au milieu du premier segment, comme la ligne droite.
        let cruise = try XCTUnwrap(track.smoothPosition(at: Date(timeIntervalSince1970: 1005)))
        XCTAssertEqual(cruise.longitude, 2.32025, accuracy: 1e-7)
    }

    func testSmoothMotionBrakesBeforeAStopAndAcceleratesAfter() throws {
        let track = track()
        // Avant l'arrêt (1010 → 1020) : plus loin que la ligne droite à mi-temps (il freine en fin de segment).
        let braking = try XCTUnwrap(track.smoothPosition(at: Date(timeIntervalSince1970: 1015)))
        XCTAssertGreaterThan(braking.longitude, 2.32075 + 1e-6)
        // À l'arrêt : immobile.
        let stopped = try XCTUnwrap(track.smoothPosition(at: Date(timeIntervalSince1970: 1025)))
        XCTAssertEqual(stopped.longitude, 2.321, accuracy: 1e-9)
        // Au départ (1030 → 1040) : moins loin que la ligne droite (il accélère).
        let starting = try XCTUnwrap(track.smoothPosition(at: Date(timeIntervalSince1970: 1035)))
        XCTAssertLessThan(starting.longitude, 2.32125 - 1e-6)
        XCTAssertEqual(try XCTUnwrap(track.smoothHeading(at: Date(timeIntervalSince1970: 1015))), 90, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(track.smoothHeading(at: Date(timeIntervalSince1970: 1025))), 90, accuracy: 0.5,
                       "à l'arrêt, le cap du départ")
        XCTAssertNil(track.smoothPosition(at: Date(timeIntervalSince1970: 1400)), "trajectoire périmée")
    }

    func testWeatherFromTheServer() throws {
        func decode(_ json: String) throws -> MapWeather {
            try JSONDecoder().decode(MapWeather.self, from: Data(json.utf8))
        }
        let rain = try decode(#"{"kind":"rain","intensity":0.7,"temperature":8.5,"code":63}"#)
        XCTAssertEqual(rain, MapWeather(kind: .rain, intensity: 0.7, temperature: 8.5))
        XCTAssertTrue(rain.isVisible)
        let unknown = try decode(#"{"kind":"grêle","intensity":2}"#)
        XCTAssertEqual(unknown.kind, .clear)
        XCTAssertEqual(unknown.intensity, 1)
        XCTAssertFalse(unknown.isVisible)
        XCTAssertFalse(MapWeather(kind: .fog, intensity: 0).isVisible)
    }

    func testProgressBetweenTwoStops() throws {
        let json = #"""
        {"id":"v","line":{"id":"C01371"},"dest":"Mairie d'Ivry","prev":{"name":"Place d'Italie","at":1000},
         "calls":[{"name":"Tolbiac","at":1090,"delay":60},{"name":"Maison Blanche","at":1180},{"name":"Porte d'Italie","at":1270},
                  {"name":"Porte de Choisy","at":1360}]}
        """#
        let detail = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.prev, LiveVehicleDetail.Stop(name: "Place d'Italie", at: 1000))
        let vehicle = LiveVehicle(id: "v", line: "C01371", dest: "Mairie d'Ivry", next: "Tolbiac", nextAt: 1090, delay: 60, t0: 1000, p: [])
        let progress = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1030))
        XCTAssertEqual(progress.previous?.name, "Place d'Italie")
        XCTAssertEqual(progress.upcoming.map(\.name), ["Tolbiac", "Maison Blanche", "Porte d'Italie"], "trois arrêts à venir")
        XCTAssertEqual(try XCTUnwrap(progress.fraction), 1.0 / 3, accuracy: 1e-9)

        // Tolbiac passé depuis plus de 30 s : il devient l'arrêt d'où vient le véhicule.
        let later = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1135))
        XCTAssertEqual(later.previous?.name, "Tolbiac")
        XCTAssertEqual(later.upcoming.first?.name, "Maison Blanche")
        XCTAssertEqual(try XCTUnwrap(later.fraction), 0.5, accuracy: 1e-9)

        // Sans détail (fiche qui charge) : le prochain arrêt de la carte, sans arrêt d'où il vient ; la barre est
        // estimée d'après le temps qu'il reste (une minute sur un trajet de deux).
        let bare = LiveVehicleProgress(vehicle: vehicle, detail: nil, now: Date(timeIntervalSince1970: 1030))
        XCTAssertNil(bare.previous)
        XCTAssertEqual(bare.upcoming.map(\.name), ["Tolbiac"])
        XCTAssertEqual(try XCTUnwrap(bare.fraction), 0.5, accuracy: 1e-9)

        // Sans arrêt d'où il vient, mais avec les suivants : le trajet jusqu'à Tolbiac dure à peu près autant que le
        // suivant (90 s) ; il en reste 60.
        let noPrevious = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(#"""
        {"id":"v","line":{"id":"C01371"},"calls":[{"name":"Tolbiac","at":1090},{"name":"Maison Blanche","at":1180}]}
        """#.utf8))
        let estimated = LiveVehicleProgress(vehicle: vehicle, detail: noPrevious, now: Date(timeIntervalSince1970: 1030))
        XCTAssertNil(estimated.previous)
        XCTAssertEqual(try XCTUnwrap(estimated.fraction), 1.0 / 3, accuracy: 1e-9)
    }

    func testProgressNeverGoesBackWhenTheDelayGrows() throws {
        // Le bus 4451 le 7 décembre : à quai à Rue de Châteaudun à 14 h 28, puis « à l'approche » à 14 h 29, son
        // retard ayant grandi d'une minute entre deux réponses.
        func detail(_ chateaudun: Int, _ lebrun: Int) throws -> LiveVehicleDetail {
            try JSONDecoder().decode(LiveVehicleDetail.self, from: Data("""
            {"id":"b","line":{"id":"C00001"},"prev":{"name":"Bâtiment Bresse","at":1000},
             "calls":[{"name":"Rue de Châteaudun","at":\(chateaudun)},{"name":"Rue Lebrun","at":\(lebrun)},{"name":"Hôpital","at":1300}]}
            """.utf8))
        }
        let vehicle = LiveVehicle(id: "b", line: "C00001", dest: "Gare de Dourdan", next: "Rue de Châteaudun", nextAt: 1060, delay: 60, t0: 1000, p: [])
        let hold = LiveProgressHold()
        let docked = hold.apply(LiveVehicleProgress(vehicle: vehicle, detail: try detail(1060, 1180), now: Date(timeIntervalSince1970: 1070)), vehicleID: "b")
        XCTAssertEqual(docked.fraction, 1)
        XCTAssertEqual(docked.nextETA(now: Date(timeIntervalSince1970: 1070)), "à quai")
        // La réponse suivante l'y fait arriver à 1120 : sans retenue, la barre reviendrait aux 5/6.
        let raw = LiveVehicleProgress(vehicle: vehicle, detail: try detail(1120, 1240), now: Date(timeIntervalSince1970: 1100))
        XCTAssertEqual(try XCTUnwrap(raw.fraction), 5.0 / 6, accuracy: 1e-9)
        let held = hold.apply(raw, vehicleID: "b")
        XCTAssertEqual(held.fraction, 1, "la barre reste pleine")
        XCTAssertEqual(held.nextETA(now: Date(timeIntervalSince1970: 1100)), "à quai")
        // Reparti : vers Rue Lebrun, la barre repart de zéro.
        let left = hold.apply(LiveVehicleProgress(vehicle: vehicle, detail: try detail(1120, 1240), now: Date(timeIntervalSince1970: 1160)), vehicleID: "b")
        XCTAssertEqual(left.previous?.name, "Rue de Châteaudun")
        XCTAssertEqual(left.upcoming.first?.name, "Rue Lebrun")
        XCTAssertLessThan(try XCTUnwrap(left.fraction), 0.5)
        // Rue de Châteaudun revient en tête (son heure a encore reculé) : elle reste derrière.
        let again = hold.apply(LiveVehicleProgress(vehicle: vehicle, detail: try detail(1200, 1300), now: Date(timeIntervalSince1970: 1170)), vehicleID: "b")
        XCTAssertEqual(again.previous?.name, "Rue de Châteaudun")
        XCTAssertEqual(again.upcoming.first?.name, "Rue Lebrun")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(again.fraction), try XCTUnwrap(left.fraction))
        // Un autre véhicule : tout repart de zéro.
        let other = hold.apply(raw, vehicleID: "autre")
        XCTAssertEqual(try XCTUnwrap(other.fraction), 5.0 / 6, accuracy: 1e-9)
    }

    func testTheVehicleWeAreOnFollowsThePhone() {
        let here = Coordinate(latitude: 48.85, longitude: 2.35)
        func at(_ meters: Double) -> Coordinate {
            Coordinate(latitude: 48.85, longitude: 2.35 + meters / (111_195 * cos(48.85 * .pi / 180)))
        }
        let board = LiveOnBoard(line: "C00001", position: here, heading: 90)
        let ahead = LiveOnBoard.Candidate(id: "devant", line: "C00001", position: at(120), heading: 90)
        let facing = LiveOnBoard.Candidate(id: "en-face", line: "C00001", position: at(30), heading: 270)
        let otherLine = LiveOnBoard.Candidate(id: "autre-ligne", line: "C00002", position: at(5), heading: 90)
        let far = LiveOnBoard.Candidate(id: "loin", line: "C00001", position: at(600), heading: 90)
        // Le bus 4451, dessiné 120 m devant le voyageur assis dedans : c'est le sien (pas celui d'en face, ni d'une
        // autre ligne).
        XCTAssertEqual(board.vehicle(among: [far, otherLine, facing, ahead], previous: nil), "devant")
        // Retenu, il le reste à 350 m (le serveur l'a mal placé), pas au-delà de 400 m.
        let drifted = LiveOnBoard.Candidate(id: "devant", line: "C00001", position: at(350), heading: 90)
        XCTAssertEqual(board.vehicle(among: [facing, drifted], previous: "devant"), "devant")
        XCTAssertNil(board.vehicle(among: [far], previous: "loin"))
        // À l'arrêt (sens inconnu) : le plus proche de la ligne.
        let stopped = LiveOnBoard(line: "C00001", position: here)
        XCTAssertEqual(stopped.vehicle(among: [ahead, facing], previous: nil), "en-face")
        XCTAssertNil(board.vehicle(among: [otherLine, far], previous: nil), "aucun véhicule de la ligne à moins de 200 m")
    }

    func testProgressWithStationDwell() throws {
        // Un RER à quai à Gare du Nord de 1060 à 1120, puis à Aulnay-sous-Bois (arrivée 1870, départ 1900).
        let json = #"""
        {"id":"r","line":{"id":"C01743"},"dest":"Aéroport CDG 2","prev":{"name":"Châtelet - Les Halles","at":900},
         "calls":[{"name":"Gare du Nord","at":1120,"arr":1060},{"name":"Aulnay-sous-Bois","at":1900,"arr":1870}]}
        """#
        let detail = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.calls.first?.arr, 1060)
        let vehicle = LiveVehicle(id: "r", line: "C01743", dest: "Aéroport CDG 2", next: "Gare du Nord", nextAt: 1120, delay: nil, t0: 900, p: [])
        // En route : la barre va du départ de Châtelet (900) à l'arrivée à Gare du Nord (1060).
        let onTheWay = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 980))
        XCTAssertEqual(try XCTUnwrap(onTheWay.fraction), 0.5, accuracy: 1e-9)
        XCTAssertEqual(onTheWay.upcoming.first?.arrivesAt, Date(timeIntervalSince1970: 1060))
        // À quai : Gare du Nord reste son prochain arrêt jusqu'au départ, barre pleine.
        let docked = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1100))
        XCTAssertEqual(docked.upcoming.first?.name, "Gare du Nord")
        XCTAssertEqual(docked.fraction, 1)
        XCTAssertTrue(docked.docked, "à quai : l'heure à annoncer est son départ")
        XCTAssertEqual(docked.upcoming.first?.at, Date(timeIntervalSince1970: 1120))
        XCTAssertFalse(onTheWay.docked)
        let arrival = try XCTUnwrap(docked.upcoming.first).arrivesAt
        XCTAssertEqual(LiveVehicleProgress.eta(arrival, now: Date(timeIntervalSince1970: 1100)), "à quai")
        // Reparti : Gare du Nord est derrière lui dès son départ.
        let left = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1125))
        XCTAssertEqual(left.previous?.name, "Gare du Nord")
        XCTAssertEqual(left.upcoming.first?.name, "Aulnay-sous-Bois")
    }

    func testProgressAtTheOriginTerminus() throws {
        // Un RER qui attend à Dourdan, d'où il part à 1600 : à quai depuis qu'il est montré (10 minutes avant).
        let json = #"""
        {"id":"c","line":{"id":"C01727"},"dest":"Musée d'Orsay",
         "calls":[{"name":"Dourdan","at":1600,"arr":1000},{"name":"Sermaise","at":1900,"arr":1870}]}
        """#
        let detail = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(json.utf8))
        let vehicle = LiveVehicle(id: "c", line: "C01727", dest: "Musée d'Orsay", next: "Dourdan", nextAt: 1600, delay: nil, t0: 1200, p: [])
        let waiting = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1240))
        XCTAssertTrue(waiting.docked)
        XCTAssertNil(waiting.previous)
        XCTAssertEqual(waiting.upcoming.first?.name, "Dourdan")
        XCTAssertEqual(waiting.fraction, 1, "à quai : barre pleine, pas « 6 min »")
        XCTAssertEqual(LiveVehicleProgress.eta(try XCTUnwrap(waiting.upcoming.first).arrivesAt, now: Date(timeIntervalSince1970: 1240)), "à quai")
        // Parti : Dourdan derrière lui, Sermaise devant.
        let gone = LiveVehicleProgress(vehicle: vehicle, detail: detail, now: Date(timeIntervalSince1970: 1700))
        XCTAssertFalse(gone.docked)
        XCTAssertEqual(gone.previous?.name, "Dourdan")
        XCTAssertEqual(gone.upcoming.first?.name, "Sermaise")
    }

    func testHeadingOfTheTrackFromTheServer() throws {
        let json = #"{"id":"v","line":"C01727","t0":100,"p":[230000,4853000,0,0],"heading":92}"#
        XCTAssertEqual(try JSONDecoder().decode(LiveVehicle.self, from: Data(json.utf8)).heading, 92)
        let older = #"{"id":"v","line":"C01727","t0":100,"p":[230000,4853000]}"#
        XCTAssertNil(try JSONDecoder().decode(LiveVehicle.self, from: Data(older.utf8)).heading)
    }

    func testTimeBeforeAStop() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(LiveVehicleProgress.eta(now.addingTimeInterval(20), now: now), "à l'approche")
        XCTAssertEqual(LiveVehicleProgress.eta(now, now: now), "à quai")
        XCTAssertEqual(LiveVehicleProgress.eta(now.addingTimeInterval(-10), now: now), "à quai")
        XCTAssertEqual(LiveVehicleProgress.eta(now.addingTimeInterval(50), now: now), "1 min")
        XCTAssertEqual(LiveVehicleProgress.eta(now.addingTimeInterval(150), now: now), "3 min")
        XCTAssertNil(LiveVehicleProgress.eta(now.addingTimeInterval(4000), now: now))
    }

    // MARK: Suivi sur l'écran verrouillé

    func testFollowingAVehicleOnTheLockScreen() async throws {
        var seen: [URLRequest] = []
        var bodies: [Data] = []
        var status = 200
        var reply = "{}"
        StubURLProtocol.handler = { request in
            seen.append(request)
            bodies.append(Self.body(of: request) ?? Data())
            return (status, Data(reply.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = VehicleClient(baseURL: URL(string: "https://serveur.example")!, token: "jeton", session: URLSession(configuration: config))

        try await client.follow(vehicle: "v1", token: "abcd", environment: "sandbox")
        let request = try XCTUnwrap(seen.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://serveur.example/v1/follow")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ligne-Token"), "jeton")
        let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(bodies.first)) as? [String: String]
        XCTAssertEqual(sent, ["vehicle": "v1", "token": "abcd", "environment": "sandbox"])

        status = 404
        reply = #"{"error":{"code":"vehicle_gone","message":"Véhicule introuvable"}}"#
        do {
            try await client.follow(vehicle: "v1", token: "abcd", environment: "sandbox")
            XCTFail("véhicule disparu")
        } catch {
            XCTAssertEqual(error as? FollowError, .vehicleGone)
        }
        // Un serveur qui ne connaît pas encore le suivi : la route est introuvable, pas le véhicule.
        reply = #"{"error":{"code":"not_found","message":"Introuvable"}}"#
        do {
            try await client.follow(vehicle: "v1", token: "abcd", environment: "sandbox")
            XCTFail("serveur pas à jour")
        } catch {
            XCTAssertEqual(error as? FollowError, .unavailable)
        }
        status = 503
        do {
            try await client.follow(vehicle: "v1", token: "abcd", environment: "production")
            XCTFail("serveur sans notifications")
        } catch {
            XCTAssertEqual(error as? FollowError, .unavailable)
        }

        status = 204
        try await client.unfollow(token: "abcd")
        XCTAssertEqual(seen.last?.httpMethod, "DELETE")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(bodies.last)) as? [String: String], ["token": "abcd"])
    }

    func testWhereTheVehicleIsNow() throws {
        let json = #"{"id":"v1","line":{"id":"L"},"dest":"Villejuif","calls":[],"pos":[2.3522,48.8566]}"#
        let detail = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.pos, Coordinate(latitude: 48.8566, longitude: 2.3522))
        let odd = try JSONDecoder().decode(LiveVehicleDetail.self, from: Data(#"{"id":"v1","line":{"id":"L"},"pos":[2.3]}"#.utf8))
        XCTAssertNil(odd.pos)
    }

    /// Le corps d'une requête : URLSession le passe en flux au protocole de test.
    static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
