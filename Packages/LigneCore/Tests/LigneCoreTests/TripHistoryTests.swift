import XCTest
@testable import LigneCore

/// Trajets et dépenses, avec les tarifs IDFM 2026.
final class TripHistoryTests: XCTestCase {
    private let metro = LineInfo(id: "m4", code: "4", mode: .metro, modeName: "Métro", colorHex: "BE418D", textColorHex: "FFFFFF", direction: "Bagneux")
    private let bus = LineInfo(id: "b39", code: "39", mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Gare de l'Est")
    private let rerB = LineInfo(id: "rb", code: "B", mode: .rer, modeName: "RER", colorHex: "5291CE", textColorHex: "FFFFFF", direction: "Aéroport Charles de Gaulle 2 TGV")

    private func day(_ d: Int, _ h: Int = 8) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = d; c.hour = h
        return Expenses.calendar.date(from: c)!
    }

    private func trip(_ start: Date, _ lines: [LineInfo], to destination: String = "Châtelet") -> TripRecord {
        TripRecord(id: UUID().uuidString, start: start, end: start.addingTimeInterval(1200), origin: "Place d'Italie",
                   destination: destination, lines: lines, source: .guidance)
    }

    func testPriceOfATrip() {
        let metroOnly = FareKind(lines: [metro], places: ["Châtelet"])
        XCTAssertEqual(Expenses.price(of: metroOnly, pass: .tickets, reduced: false)!, 2.55, accuracy: 0.001)
        XCTAssertEqual(Expenses.price(of: metroOnly, pass: .libertePlus, reduced: false)!, 2.04, accuracy: 0.001)
        XCTAssertNil(Expenses.price(of: metroOnly, pass: .navigoMonth, reduced: false), "forfait")
        let metroAndBus = FareKind(lines: [metro, bus], places: [])
        XCTAssertEqual(Expenses.price(of: metroAndBus, pass: .tickets, reduced: false)!, 4.60, accuracy: 0.001)
        XCTAssertEqual(Expenses.price(of: metroAndBus, pass: .libertePlus, reduced: true)!, 1.84, accuracy: 0.001, "tarif réduit")
        let airport = FareKind(lines: [rerB], places: ["Aéroport Charles de Gaulle 2 TGV"])
        XCTAssertTrue(airport.airport)
        XCTAssertEqual(Expenses.price(of: airport, pass: .tickets, reduced: false)!, 14, accuracy: 0.001)
    }

    /// Liberté+ : une fois le prix du Navigo Jour atteint dans la journée, la suite est offerte.
    func testLibertePlusDailyCap() {
        let trips = (0..<7).map { trip(day(3, 8 + $0), [metro]) }
        let month = Expenses.month(day(3), trips: trips, pass: .libertePlus, reduced: false)
        XCTAssertEqual(month.spent, 12.30, accuracy: 0.001, "7 × 2,04 € = 14,28 €, plafonné à 12,30 €")
    }

    func testMonthlySummaryComparesPasses() {
        // 2 trajets en métro par jour, 10 jours.
        let trips = (1...10).flatMap { d in [trip(day(d, 8), [metro]), trip(day(d, 18), [metro])] }
        let month = Expenses.month(day(15), trips: trips, pass: .navigoMonth, reduced: false)
        XCTAssertEqual(month.trips, 20)
        XCTAssertEqual(month.spent, 90.80, accuracy: 0.001)
        XCTAssertEqual(month.costPerTrip!, 4.54, accuracy: 0.001)
        XCTAssertEqual(month.byPass[.tickets]!, 51.0, accuracy: 0.001)
        XCTAssertEqual(month.byPass[.libertePlus]!, 40.8, accuracy: 0.001)
        XCTAssertEqual(month.cheapest, .libertePlus)
        // Un autre mois : rien.
        XCTAssertEqual(Expenses.month(day(15).addingTimeInterval(40 * 86400), trips: trips, pass: .navigoMonth, reduced: false).spent, 0)
    }

    func testNavigoWeekCountsTheWeeksTravelled() {
        let trips = [trip(day(2), [metro]), trip(day(4), [metro]), trip(day(10), [metro]), trip(day(24), [metro])]
        let month = Expenses.month(day(1), trips: trips, pass: .navigoWeek, reduced: false)
        XCTAssertEqual(month.spent, 3 * 32.40, accuracy: 0.001, "semaines du 2, du 9 et du 23 novembre")
    }

    func testGuidedTripIsRecordedAsItHappened() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let record = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.arrival))
        XCTAssertEqual(record.lines.map(\.code), journey.transitLegs.compactMap(\.line).map(\.code))
        XCTAssertEqual(record.start, journey.transitLegs.first?.departure)
        XCTAssertEqual(record.destination, journey.destination?.name)
        XCTAssertNil(TripRecord.make(from: journey, endedAt: journey.departure.addingTimeInterval(-60)), "aucune ligne prise")
    }

    /// Le trajet du 07/12 : bus 4451 de Rue de Châteaudun à la Gare de Dourdan, puis le car 9103, vers Montmartre.
    private func dourdanJourney() -> Journey {
        let base = day(7, 14).addingTimeInterval(30 * 60)
        func stop(_ id: String, _ name: String, _ lat: Double, _ lon: Double, _ minutes: Double, planned: Double? = nil) -> StopTime {
            let at = base.addingTimeInterval(minutes * 60)
            return StopTime(id: id, name: name, coordinate: Coordinate(latitude: lat, longitude: lon), arrival: at, departure: at,
                            baseDeparture: planned.map { base.addingTimeInterval($0 * 60) }, baseArrival: planned.map { base.addingTimeInterval($0 * 60) })
        }
        let bus4451 = LineInfo(id: "l4451", code: "4451", mode: .bus, modeName: "Bus", colorHex: "8CC9E8", textColorHex: "000000", direction: "Gare de Dourdan")
        let bus9103 = LineInfo(id: "l9103", code: "9103", mode: .bus, modeName: "Bus", colorHex: "0064B0", textColorHex: "FFFFFF", direction: "Gare de Massy - Palaiseau")
        let first = Leg(id: "4451", kind: .transit, departure: base, arrival: base.addingTimeInterval(9 * 60), from: nil, to: nil, line: bus4451, stops: [
            stop("a", "Rue de Châteaudun", 48.5230, 2.0060, 0),
            stop("b", "Hôpital", 48.5262, 2.0110, 4, planned: 3),
            stop("c", "Place du Marché", 48.5281, 2.0140, 6, planned: 5),
            stop("d", "Gare de Dourdan", 48.5296, 2.0168, 9, planned: 7),
        ])
        let walk = Leg(id: "w", kind: .walk, departure: base.addingTimeInterval(9 * 60), arrival: base.addingTimeInterval(12 * 60), from: nil, to: nil)
        let second = Leg(id: "9103", kind: .transit, departure: base.addingTimeInterval(24 * 60), arrival: base.addingTimeInterval(64 * 60), from: nil,
                         to: nil, line: bus9103, stops: [
            stop("e", "Gare de Dourdan", 48.5296, 2.0168, 24),
            stop("f", "Gare Autoroutière", 48.6190, 2.1350, 49),
            stop("g", "Gare de Massy - Palaiseau", 48.7253, 2.2593, 64),
        ])
        let montmartre = Place(id: "adresse", name: "Montmartre", kind: .address, coordinate: Coordinate(latitude: 48.8867, longitude: 2.3431))
        let last = Leg(id: "w2", kind: .walk, departure: base.addingTimeInterval(64 * 60), arrival: base.addingTimeInterval(110 * 60), from: nil, to: montmartre)
        return Journey(id: "dourdan", departure: base, arrival: base.addingTimeInterval(110 * 60), transfers: 1, walkingDuration: 0, fareCents: nil,
                       status: nil, legs: [first, walk, second, last])
    }

    /// Guidage relancé en route après le 4451 : ce bout de trajet s'arrête à la Gare de Dourdan, pas à « Montmartre »
    /// (la destination du trajet entier, où ce bus ne va pas).
    func testPartialTripEndsWhereWeGotOffNotAtTheDestination() throws {
        let journey = dourdanJourney()
        let gotOff = journey.legs[0].arrival
        let partial = try XCTUnwrap(TripRecord.make(from: journey, endedAt: gotOff.addingTimeInterval(5 * 60)))
        XCTAssertEqual(partial.origin, "Rue de Châteaudun")
        XCTAssertEqual(partial.destination, "Gare de Dourdan")
        XCTAssertEqual(partial.end, gotOff, "fini à la descente, pas quand le guidage a été relancé")
        XCTAssertEqual(partial.lines.map(\.code), ["4451"])
        // Arrêté dans le bus : l'arrêt où il allait.
        let aboard = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.legs[0].departure.addingTimeInterval(120)))
        XCTAssertEqual(aboard.destination, "Gare de Dourdan")
        // Le trajet entier : sa destination.
        let whole = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.arrival))
        XCTAssertEqual(whole.destination, "Montmartre")
        XCTAssertEqual(whole.lines.map(\.code), ["4451", "9103"])
        XCTAssertEqual(whole.stops?.map(\.name), ["Gare Autoroutière", "Gare de Massy - Palaiseau"], "les arrêts de la dernière ligne")
    }

    /// Le voyageur dit lui-même où il est descendu : parmi les arrêts de la ligne (heure, distance et bilan carbone
    /// suivent), ou écrit à la main.
    func testTravellerSaysWhereTheyGotOff() throws {
        let journey = dourdanJourney()
        let record = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.legs[0].arrival.addingTimeInterval(60)))
        let stops = try XCTUnwrap(record.stops)
        XCTAssertEqual(stops.map(\.name), ["Hôpital", "Place du Marché", "Gare de Dourdan"])
        XCTAssertEqual(stops.map(\.distance), stops.map(\.distance).sorted(), "de plus en plus loin")
        let full = try XCTUnwrap(record.distance)

        let early = record.alighting(atStop: 0)
        XCTAssertEqual(early.destination, "Hôpital")
        XCTAssertEqual(early.alightedAt, 0)
        XCTAssertEqual(early.end, journey.legs[0].stops[1].arrival)
        XCTAssertEqual(try XCTUnwrap(early.distance), stops[0].distance, accuracy: 0.5)
        XCTAssertEqual(early.distanceByMode?["bus"] ?? 0, stops[0].distance, accuracy: 0.5)
        XCTAssertEqual(early.arrivalDelay, 60, "1 min de retard à Hôpital")

        // Retour à la descente prévue : tout revient.
        let back = early.alighting(atStop: 2)
        XCTAssertEqual(back.destination, "Gare de Dourdan")
        XCTAssertNil(back.alightedAt)
        XCTAssertEqual(try XCTUnwrap(back.distance), full, accuracy: 0.5)

        let elsewhere = record.alighting(named: "  Massy - Palaiseau ")
        XCTAssertEqual(elsewhere.destination, "Massy - Palaiseau")
        XCTAssertEqual(record.alighting(named: "   ").destination, "Gare de Dourdan", "rien d'écrit : rien ne change")
        XCTAssertEqual(record.alighting(atStop: 9), record, "arrêt inconnu : rien ne change")
    }

    /// La gare où commence le trajet suivant, peu après, est sans doute celle où l'on est descendu.
    func testLikelyExitIsWhereTheNextTripStarts() throws {
        let journey = dourdanJourney()
        let bus = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.legs[0].arrival))
        let old = TripRecord(id: "ancien", start: bus.start, end: bus.end, origin: "Rue de Châteaudun", destination: "Montmartre",
                             lines: bus.lines, source: .guidance)
        let entry = Expenses.trips(from: [NavigoValidation(date: bus.end.addingTimeInterval(17 * 60), station: "Gare de Dourdan")], besides: [])
        let next = Expenses.trips(from: [NavigoValidation(date: bus.end.addingTimeInterval(51 * 60), station: "Massy - Palaiseau")], besides: [])
        let all = [old] + entry + next
        let exit = try XCTUnwrap(old.likelyExit(among: all))
        XCTAssertEqual(exit.name, "Gare de Dourdan")
        XCTAssertEqual(exit.at, bus.end.addingTimeInterval(17 * 60))
        // La validation de Dourdan : sortie sans doute à Massy - Palaiseau, au portique suivant.
        XCTAssertEqual(entry.first?.likelyExit(among: all)?.name, "Massy - Palaiseau")
        // Rien de proche après le dernier ; rien non plus si le suivant repart d'où l'on vient.
        XCTAssertNil(next.first?.likelyExit(among: all))
        XCTAssertNil(bus.likelyExit(among: [bus] + entry), "déjà arrivé à la Gare de Dourdan")
        XCTAssertNil(old.likelyExit(among: all, within: 10 * 60), "trop tard pour être lié")
    }

    /// Une validation ne dit que l'entrée : la sortie que donne le voyageur devient l'arrivée du trajet.
    func testValidationExitBecomesTheDestination() {
        var validation = NavigoValidation(date: day(7, 14), station: "Gare de Dourdan")
        XCTAssertEqual(Expenses.trips(from: [validation], besides: []).first?.destination, "")
        validation.exit = "Massy - Palaiseau"
        XCTAssertEqual(Expenses.trips(from: [validation], besides: []).first?.destination, "Massy - Palaiseau")
    }

    /// Une validation pendant un trajet guidé ne compte pas deux fois ; seule, elle devient un trajet.
    func testValidationsBecomeTripsWhenNotGuided() {
        let guided = [trip(day(5, 8), [metro])]
        let during = NavigoValidation(date: day(5, 8).addingTimeInterval(-120), station: "Place d'Italie")
        let alone = NavigoValidation(date: day(5, 19), station: "Châtelet")
        let busTap = NavigoValidation(date: day(6, 9), merchant: "RATP Bus")
        let extra = Expenses.trips(from: [during, alone, busTap], besides: guided)
        XCTAssertEqual(extra.map(\.origin), ["Châtelet", "Validation Navigo"])
        XCTAssertTrue(extra[0].fareKind.rail)
        XCTAssertTrue(extra[1].fareKind.bus && !extra[1].fareKind.rail)
    }
}

final class CarbonAndAdviceTests: XCTestCase {
    func testGuidedTripsRecordTheirDistanceByMode() throws {
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let trip = try XCTUnwrap(TripRecord.make(from: journey, endedAt: journey.arrival))
        let distance = try XCTUnwrap(trip.distance)
        XCTAssertGreaterThan(distance, 1000)
        XCTAssertEqual(trip.distanceByMode?.values.reduce(0, +) ?? 0, distance, accuracy: 0.5)

        // Un trajet sans distance (ancien, ou validation Navigo) n'est pas compté.
        let summary = CarbonFootprint.summary(of: [trip, TripRecord(id: "v", start: Date(), end: Date(), origin: "A", destination: "",
                                                                   lines: [], source: .navigo)])
        XCTAssertEqual(summary.trips, 1)
        XCTAssertEqual(summary.kilometers, distance / 1000, accuracy: 0.01)
        XCTAssertGreaterThan(summary.avoided, summary.emitted, "le métro et le RER émettent bien moins que la voiture")
    }

    func testCarbonFactors() {
        let metro = TripRecord(id: "m", start: Date(), end: Date(), origin: "A", destination: "B", lines: [], source: .guidance,
                               distance: 10_000, distanceByMode: ["metro": 10_000])
        let summary = CarbonFootprint.summary(of: [metro])
        XCTAssertEqual(summary.emitted, 0.044, accuracy: 0.0001, "10 km de métro : 44 g")
        XCTAssertEqual(summary.avoided, 2.18 - 0.044, accuracy: 0.0001)
    }

    func testPassAdvice() {
        var summary = MonthlyExpenses(trips: 40, railTrips: 40, busTrips: 0, spent: 81.6,
                                      byPass: [.libertePlus: 81.6, .navigoMonth: 90.8, .tickets: 102, .navigoWeek: 129.6, .navigoYear: 83.23])
        XCTAssertNil(PassAdvice.saving(in: summary, current: .libertePlus), "Liberté+ déjà presque le moins cher (écart < 3 €)")
        summary.byPass[.libertePlus] = 110
        let advice = PassAdvice.saving(in: summary, current: .libertePlus)
        XCTAssertEqual(advice?.pass, .navigoYear)
        XCTAssertEqual(advice?.amount ?? 0, 110 - 83.23, accuracy: 0.01)
    }
}
