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
