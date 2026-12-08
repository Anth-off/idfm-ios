import XCTest
@testable import LigneCore

/// La carte à bord : en 3D de côté pendant le trajet, vue du dessus seulement quand la rame arrive vraiment à l'arrêt
/// où descendre, et la rame toujours dans le cadre. RER C du 07/12 : en retard, la rame était encore à des
/// kilomètres de Dourdan à l'heure prévue ; la vue du dessus, centrée entre elle et la gare, la faisait sortir de
/// l'écran.
final class RideMapTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let dourdan = Coordinate(latitude: 48.53376, longitude: 2.00876)

    var alighting: StopTime {
        StopTime(id: "dourdan", name: "Dourdan", coordinate: dourdan, arrival: now + 10, departure: now + 10)
    }

    /// Un point à `meters` à l'est de Dourdan, sur la voie qui arrive de Sermaise.
    func east(_ meters: Double) -> Coordinate {
        Coordinate(latitude: dourdan.latitude, longitude: dourdan.longitude + meters / (111_195 * cos(dourdan.latitude * .pi / 180)))
    }

    func view(at position: Coordinate?, estimated: Bool = false, remaining: Int? = 1, state: StopState = .moving,
              current: RideMapPolicy.View? = nil) -> RideMapPolicy.View {
        RideMapPolicy.view(alighting: alighting, stopsRemaining: remaining, stopState: state, position: position,
                           positionIsEstimated: estimated, now: now, current: current)
    }

    func testSideViewLooksAtTheFlankAndTheTrainMovesRight() {
        XCTAssertEqual(RideMapPolicy.sideBearing(heading: 0), 270, "vers le nord : l'ouest en haut, le nord à droite")
        XCTAssertEqual(RideMapPolicy.sideBearing(heading: 90), 0)
        XCTAssertEqual(RideMapPolicy.sideBearing(heading: 350), 260)
        XCTAssertGreaterThan(RideMapPolicy.reliefPitch, 55, "en 3D")
    }

    func testTopDownOnlyWhenTheTrainIsReallyArriving() {
        // L'horaire dit « arrivée dans 10 s », le GPS voit la rame à 3 km : en retard, la vue de côté reste.
        XCTAssertEqual(view(at: east(3000)), .relief)
        // Sans GPS fiable, l'horaire décide.
        XCTAssertEqual(view(at: east(3000), estimated: true), .approach)
        XCTAssertEqual(view(at: nil), .approach)
        // À 500 m : vue du dessus.
        XCTAssertEqual(view(at: east(500)), .approach)
        // Au seuil, le GPS qui tremble ne fait pas basculer la carte sans cesse.
        XCTAssertEqual(view(at: east(800), current: .approach), .approach)
        XCTAssertEqual(view(at: east(800), current: .relief), .relief)
        XCTAssertEqual(view(at: east(950), current: .approach), .relief)
        // À quai à l'arrêt où descendre, toujours ; encore deux arrêts, jamais.
        XCTAssertEqual(view(at: east(3000), state: .docked(alighting)), .approach)
        XCTAssertEqual(view(at: east(300), remaining: 2), .relief)
    }

    func testTheTrainNeverLeavesTheTopDownFrame() {
        let width = 390.0, height = 330.0
        // Tout près : le milieu de la rame et de la gare, les deux à l'écran.
        let near = east(300)
        let close = RideMapPolicy.approachFrame(vehicle: near, stop: dourdan, bearing: 0, visibleWidth: width, visibleHeight: height)
        let middle = RideMapPolicy.midpoint(near, dourdan)
        XCTAssertEqual(close.center.latitude, middle.latitude, accuracy: 1e-9)
        XCTAssertEqual(close.center.longitude, middle.longitude, accuracy: 1e-9)

        // Encore à 4 km (zoom au plus loin) : le centre glisse vers la rame, qui reste dans le cadre, marges comprises.
        let far = east(4000)
        let frame = RideMapPolicy.approachFrame(vehicle: far, stop: dourdan, bearing: 0, visibleWidth: width, visibleHeight: height)
        XCTAssertEqual(frame.zoom, RideMapPolicy.approachZoomRange.lowerBound, accuracy: 1e-9)
        let metersPerPoint = 40_075_016.686 * cos(dourdan.latitude * .pi / 180) / (512 * pow(2, frame.zoom))
        XCTAssertLessThanOrEqual(frame.center.distance(to: far) / metersPerPoint, width / 2 - 56 + 1)
        XCTAssertGreaterThan(frame.center.distance(to: dourdan), frame.center.distance(to: far), "plus près de la rame")
    }
}
