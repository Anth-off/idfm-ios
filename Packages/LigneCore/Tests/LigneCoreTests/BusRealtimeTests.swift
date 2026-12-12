import Foundation
import XCTest
@testable import LigneCore

/// Bus : retrouver notre course parmi les passages annoncés, sans la confondre avec la suivante, et ne corriger les
/// heures que d'après le vrai temps réel.
final class BusRealtimeTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 80_000)
    private let bus = LineInfo(id: "line:bus27", code: "27", mode: .bus, modeName: "Bus", colorHex: "A0006E", textColorHex: "FFFFFF",
                               direction: "Gare Routière (Ville)")

    /// Notre course, dont le départ a déjà été recalé de `shift` secondes par une annonce en temps réel.
    private func leg(trip: String? = "27", vehicle: String? = nil, shift: TimeInterval = 0) -> Leg {
        let stops = [
            StopTime(id: "a", name: "Place du Marché", coordinate: nil, arrival: base + shift, departure: base + shift,
                     baseDeparture: base, baseArrival: base),
            StopTime(id: "b", name: "Gare Routière", coordinate: nil, arrival: base + 900 + shift, departure: base + 900 + shift,
                     baseDeparture: base + 900, baseArrival: base + 900),
        ]
        return Leg(id: "bus", kind: .transit, departure: base + shift, arrival: base + 900 + shift, from: nil, to: nil, line: bus,
                   stops: stops, vehicleJourneyID: vehicle, tripName: trip)
    }

    private func passage(at offset: TimeInterval, base baseOffset: TimeInterval, realtime: Bool = true, trip: String? = "27",
                         vehicle: String? = nil) -> Departure {
        Departure(time: base + offset, baseTime: base + baseOffset, direction: bus.shortDirection, line: bus, stopPointID: nil,
                  isRealtime: realtime, vehicleJourneyID: vehicle, tripName: trip)
    }

    /// Le « numéro de course » est le nom de la ligne, porté par toutes ses courses : notre bus n'est plus annoncé, les
    /// suivants (+30 et +60 min) ne sont pas lui. Avant, la course de +30 min était prise pour la nôtre.
    func testTheLineNameIsNotATripNumber() {
        let later = [passage(at: 1_800, base: 1_800), passage(at: 3_600, base: 3_600)]
        XCTAssertNil(Realtime.passage(of: leg(), at: 0, arrival: false, in: later))
        XCTAssertNil(Realtime.delta(of: leg(), at: 0, arrival: false, in: later))
    }

    /// Même seule dans la liste, la course suivante n'est pas la nôtre : en bus, jamais plus de 10 min d'écart sur
    /// l'horaire théorique.
    func testALaterCourseAloneIsNotOurs() {
        XCTAssertNil(Realtime.passage(of: leg(), at: 0, arrival: false, in: [passage(at: 1_800, base: 1_800)]))
        let ours = passage(at: 240, base: 0)
        XCTAssertEqual(Realtime.passage(of: leg(), at: 0, arrival: false, in: [ours, passage(at: 1_800, base: 1_800)]), ours,
                       "notre course, 4 min de retard, retrouvée à son horaire théorique")
    }

    /// Une course identifiée autrement (autre identifiant Navitia) n'est jamais la nôtre, même numéro ou pas.
    func testAnotherVehicleIsNeverOurs() {
        let mine = leg(trip: "ABCD12", vehicle: "vj:ours")
        let other = passage(at: 60, base: 0, trip: "ABCD12", vehicle: "vj:other")
        XCTAssertNil(Realtime.passage(of: mine, at: 0, arrival: false, in: [other]))
        let same = passage(at: 60, base: 0, trip: "ABCD12", vehicle: "vj:ours:RealTime:123")
        XCTAssertEqual(Realtime.passage(of: mine, at: 0, arrival: false, in: [other, same]), same)
    }

    /// Un horaire théorique ne corrige rien : il défaisait les 3 min de retard déjà constatées.
    func testOnlyRealtimeCorrects() {
        let delayed = leg(shift: 180)
        let timetable = [passage(at: 0, base: 0, realtime: false)]
        XCTAssertEqual(Realtime.delta(of: delayed, at: 0, arrival: false, in: timetable), -180, "sans la garde : le retard défait")
        XCTAssertNil(Realtime.delta(of: delayed, at: 0, arrival: false, in: timetable, realtimeOnly: true))
        XCTAssertEqual(Realtime.delta(of: delayed, at: 0, arrival: false, in: [passage(at: 300, base: 0)], realtimeOnly: true), 120,
                       "suivi en temps réel : 5 min de retard, 2 de plus que retenu")
    }

    /// Le nom de la ligne ne rend pas sûr un très gros retard ; le même identifiant de course, si.
    func testOnlyTheSameVehicleMakesABigDelaySure() {
        let late = passage(at: 1_200, base: 0)
        XCTAssertNil(Realtime.delta(of: leg(), at: 0, arrival: false, in: [late]), "20 min, reconnue à son seul horaire : douteux")
        let identified = passage(at: 1_200, base: 0, vehicle: "vj:ours")
        XCTAssertEqual(Realtime.delta(of: leg(vehicle: "vj:ours"), at: 0, arrival: false, in: [identified]), 1_200)
    }
}
