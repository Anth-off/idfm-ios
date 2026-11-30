import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LigneCore

/// Sécurité à bord, retour le soir, justificatif de retard, plan B.
final class HelpTests: XCTestCase {
    private let calendar = Expenses.calendar
    private let rerB = LineInfo(id: "line:IDFM:C01743", code: "B", mode: .rer, modeName: "RER", colorHex: "5291CE", textColorHex: "FFFFFF",
                                direction: "Aéroport CDG 2 (Tremblay-en-France)")

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour, minute: minute))!
    }

    private func ride(_ line: LineInfo, from: Date, minutes: Double = 10) -> Leg {
        let stops = [
            StopTime(id: "stop_point:IDFM:1", name: "Châtelet - Les Halles", coordinate: nil, arrival: from, departure: from,
                     baseDeparture: from, baseArrival: from),
            StopTime(id: "stop_point:IDFM:2", name: "Gare du Nord", coordinate: nil, arrival: from.addingTimeInterval(minutes * 30),
                     departure: from.addingTimeInterval(minutes * 30)),
            StopTime(id: "stop_point:IDFM:3", name: "Aulnay-sous-Bois", coordinate: nil, arrival: from.addingTimeInterval(minutes * 60),
                     departure: from.addingTimeInterval(minutes * 60), baseDeparture: from.addingTimeInterval(minutes * 60 - 600),
                     baseArrival: from.addingTimeInterval(minutes * 60 - 600)),
        ]
        var leg = Leg(id: "b", kind: .transit, departure: from, arrival: from.addingTimeInterval(minutes * 60), from: nil, to: nil, line: line, stops: stops)
        leg.tripName = "PAKO12"
        return leg
    }

    func testSafetyMessageSaysWhereTheTrainIs() {
        let leg = ride(rerB, from: date(8))
        let message = SafetyAlert.message(leg: leg, nextStop: leg.stops[1])
        XCTAssertEqual(message, "RER B direction Aéroport CDG 2, train PAKO12, entre Châtelet - Les Halles et Gare du Nord. Situation : ")
        let url = SafetyAlert.smsURL(message: message)
        XCTAssertEqual(url?.scheme, "sms")
        XCTAssertTrue(url?.absoluteString.hasPrefix("sms:31177&body=RER%20B%20direction") == true, url?.absoluteString ?? "")
        XCTAssertEqual(SafetyAlert.message(leg: nil, nextStop: nil), "Situation : ")
        XCTAssertEqual(SafetyAlert.phoneURL(SafetyAlert.callNumber)?.absoluteString, "tel:3117")
    }

    func testLastDepartureRemindersBeforeTheLastTrain() {
        let leg = ride(rerB, from: date(23, 50), minutes: 30)
        let journey = Journey(id: "j", departure: date(23, 50), arrival: date(23, 50).addingTimeInterval(1800), transfers: 0,
                              walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
        let early = LastDeparture.reminders(for: journey, now: date(22))
        XCTAssertEqual(early.map(\.date), [date(23, 20), date(23, 40)], "30 et 10 min avant")
        XCTAssertEqual(early[0].title, "Dernier départ pour rentrer dans 30 min")
        XCTAssertTrue(early[0].body.hasPrefix("RER B à 23:50 depuis Châtelet"), early[0].body)
        XCTAssertEqual(LastDeparture.reminders(for: journey, now: date(23, 30)).map(\.date), [date(23, 40)], "le rappel passé n'est pas reprogrammé")
    }

    func testStopOnRequestOnlyForBusesAtNight() {
        let bus = LineInfo(id: "line:IDFM:C01100", code: "38", mode: .bus, modeName: "Bus", colorHex: "8A93A3", textColorHex: "FFFFFF", direction: "")
        XCTAssertTrue(NightBus.offersStopOnRequest(ride(bus, from: date(22, 15))))
        XCTAssertTrue(NightBus.offersStopOnRequest(ride(bus, from: date(1, 10))))
        XCTAssertFalse(NightBus.offersStopOnRequest(ride(bus, from: date(21, 50))))
        XCTAssertFalse(NightBus.offersStopOnRequest(ride(rerB, from: date(23))), "seulement le bus")
    }

    func testDelayCertificateGoesToTheRightOperator() {
        func line(_ mode: TransitMode, _ code: String, network: String? = nil) -> LineInfo {
            LineInfo(id: nil, code: code, mode: mode, modeName: "", colorHex: "000000", textColorHex: "FFFFFF", direction: "", network: network)
        }
        XCTAssertEqual(DelayCertificate.operator(of: line(.metro, "14")), .ratp)
        XCTAssertEqual(DelayCertificate.operator(of: line(.rer, "A")), .ratp)
        XCTAssertEqual(DelayCertificate.operator(of: line(.rer, "D")), .sncf)
        XCTAssertEqual(DelayCertificate.operator(of: line(.train, "H")), .sncf)
        XCTAssertEqual(DelayCertificate.operator(of: line(.tram, "T4")), .sncf)
        XCTAssertEqual(DelayCertificate.operator(of: line(.tram, "T3a")), .ratp)
        XCTAssertEqual(DelayCertificate.operator(of: line(.bus, "38", network: "RATP")), .ratp)
        XCTAssertEqual(DelayCertificate.operator(of: line(.bus, "4202", network: "Transdev")), .other)
        XCTAssertEqual(DelayCertificate.Operator.ratp.url.absoluteString, "https://www.ratp.fr/attestation-de-retard")
    }

    func testTripRecordKeepsTheDelayForTheCertificate() throws {
        let leg = ride(rerB, from: date(8), minutes: 30)
        let journey = Journey(id: "j", departure: date(8), arrival: date(8, 30), transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: [leg])
        let record = try XCTUnwrap(TripRecord.make(from: journey, endedAt: date(9)))
        XCTAssertEqual(record.plannedArrival, date(8, 20))
        XCTAssertEqual(record.arrivalDelay, 600, "10 min de retard à la descente")
        let summary = DelayCertificate.summary(of: record)
        XCTAssertTrue(summary.hasPrefix("Trajet du 30/11/2026 : RER B, de Châtelet - Les Halles (départ 8:00)"), summary)
        XCTAssertTrue(summary.contains("arrivée prévue 8:20, réelle 8:30 : 10 min de retard"), summary)
    }

    func testExitsComeFromTheRealItinerary() throws {
        // Vraie réponse de PRIM : Châtelet → La Défense en RER A, par l'accès 2 « Forum Porte Berger » et la sortie
        // 1 « Grande Arche ».
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys-sorties")).first)
        let rideIndex = try XCTUnwrap(journey.legs.firstIndex { $0.kind == .transit })
        let exit = try XCTUnwrap(StationExits.exit(after: rideIndex, in: journey))
        XCTAssertEqual(exit.name, "Grande Arche")
        XCTAssertEqual(exit.code, "1")
        XCTAssertEqual(exit.label("sortie"), "sortie 1 « Grande Arche »")
        XCTAssertNotNil(exit.coordinate)
        XCTAssertEqual(StationExits.entrance(before: rideIndex, in: journey)?.name, "Forum Porte Berger")
        let steps = RouteSteps.make(journey)
        let ride = try XCTUnwrap(steps.first { $0.kind == .ride })
        XCTAssertTrue(ride.details.contains { $0.hasPrefix("Sortie 1 « Grande Arche »") }, "\(ride.details)")
        let first = try XCTUnwrap(steps.first)
        XCTAssertTrue(first.details.contains("Entrez par l'accès 2 « Forum Porte Berger »"), "\(first.details)")
        let last = try XCTUnwrap(steps.last { $0.kind == .walk })
        XCTAssertEqual(last.details.first, "Prenez la sortie 1 « Grande Arche »")
    }

    func testBoardingPositionTowardTheExit() {
        // Une rame qui roule vers l'est ; le quai fait 225 m (RER).
        let stop = Coordinate(latitude: 48.85, longitude: 2.35)
        let path = [Coordinate(latitude: 48.85, longitude: 2.34), stop]
        let stops = [StopTime(id: "a", name: "A", coordinate: path[0], arrival: date(8), departure: date(8)),
                     StopTime(id: "b", name: "B", coordinate: stop, arrival: date(8, 5), departure: date(8, 5))]
        let leg = Leg(id: "r", kind: .transit, departure: date(8), arrival: date(8, 5), from: nil, to: nil, line: rerB, stops: stops, path: path)
        func access(_ meters: Double) -> StationAccess {
            StationAccess(name: "x", code: nil, coordinate: Coordinate(latitude: 48.85, longitude: 2.35 + meters / 73_170), length: nil)
        }
        XCTAssertEqual(StationExits.boardingPosition(for: leg, toward: access(150)), .tete, "devant, dans le sens de marche")
        XCTAssertEqual(StationExits.boardingPosition(for: leg, toward: access(-150)), .queue)
        XCTAssertEqual(StationExits.boardingPosition(for: leg, toward: access(20)), .milieu)
        XCTAssertNil(StationExits.boardingPosition(for: leg, toward: access(900)), "trop loin pour le dire")
    }

    func testPlanBAsksToAvoidTheDisruptedLine() async throws {
        var seen: URL?
        StubURLProtocol.handler = { request in
            seen = request.url
            return (200, Data(#"{"journeys":[]}"#.utf8))
        }
        defer { StubURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = PrimClient(baseURL: URL(string: "https://relais.example")!, token: nil, session: URLSession(configuration: config))
        let place = Place(id: "p", name: "Ici", kind: .address, coordinate: Coordinate(latitude: 48.85, longitude: 2.35))
        _ = try? await client.journeys(JourneyRequest(from: place, to: place, avoidLines: ["line:IDFM:C01384"]))
        let query = try XCTUnwrap(seen?.query)
        XCTAssertTrue(query.contains("forbidden_uris%5B%5D=line:IDFM:C01384") || query.contains("forbidden_uris[]=line:IDFM:C01384"), query)
    }
}
