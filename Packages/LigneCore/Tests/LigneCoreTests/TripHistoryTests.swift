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
        // Bus puis métro avec Liberté+ : une seule course, au prix du métro-train-RER (IDFM 2026), ici en tarif réduit.
        XCTAssertEqual(Expenses.price(of: metroAndBus, pass: .libertePlus, reduced: true)!, 1.02, accuracy: 0.001)
        XCTAssertEqual(Expenses.price(of: metroAndBus, pass: .libertePlus, reduced: false)!, 2.04, accuracy: 0.001)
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

    // MARK: Trajets prouvés par les passages au portique

    private func at(_ minutes: Double) -> Date { day(7, 14).addingTimeInterval(minutes * 60) }

    private func makeLine(_ code: String, _ mode: TransitMode) -> LineInfo {
        LineInfo(id: "l\(code)", code: code, mode: mode, modeName: mode.rawValue, colorHex: "000000", textColorHex: "FFFFFF", direction: "")
    }

    /// Le trajet du 07/12 : car 9103 de la Gare de Dourdan à Massy - Palaiseau, RER B jusqu'à la Gare du Nord, métro 2
    /// de La Chapelle à Anvers, puis le funiculaire (pas pris : le voyageur s'est arrêté à Anvers) vers la rue du
    /// Mont-Cenis. Départ du car à 14:55, funiculaire prévu à 16:19.
    private func montmartreJourney() -> Journey {
        func stop(_ id: String, _ name: String, _ lat: Double, _ lon: Double, _ minutes: Double) -> StopTime {
            StopTime(id: id, name: name, coordinate: Coordinate(latitude: lat, longitude: lon), arrival: at(minutes), departure: at(minutes),
                     baseDeparture: at(minutes), baseArrival: at(minutes))
        }
        func ride(_ id: String, _ line: LineInfo, _ stops: [StopTime]) -> Leg {
            Leg(id: id, kind: .transit, departure: stops[0].departure, arrival: stops[stops.count - 1].arrival, from: nil, to: nil,
                line: line, stops: stops)
        }
        func walk(_ id: String, _ from: Double, _ to: Double, toward place: Place? = nil) -> Leg {
            Leg(id: id, kind: .walk, departure: at(from), arrival: at(to), from: nil, to: place)
        }
        let address = Place(id: "adresse", name: "11 B Rue du Mont Cenis", kind: .address, coordinate: Coordinate(latitude: 48.8872, longitude: 2.3410))
        let legs = [
            ride("9103", makeLine("9103", .bus), [stop("a", "Gare de Dourdan", 48.5296, 2.0168, 55),
                                                  stop("b", "Gare Autoroutière", 48.6190, 2.1350, 68),
                                                  stop("c", "Gare de Massy - Palaiseau", 48.7253, 2.2593, 80)]),
            walk("w1", 80, 85),
            ride("B", makeLine("B", .rer), [stop("d", "Massy - Palaiseau", 48.7258, 2.2620, 90), stop("e", "Antony", 48.7548, 2.3010, 96),
                                            stop("f", "Gare du Nord", 48.8809, 2.3553, 122)]),
            walk("w2", 122, 128),
            ride("2", makeLine("2", .metro), [stop("g", "La Chapelle", 48.8844, 2.3600, 132), stop("h", "Barbès - Rochechouart", 48.8837, 2.3497, 134),
                                              stop("i", "Anvers", 48.8829, 2.3441, 136)]),
            walk("w3", 136, 139),
            ride("FUN", makeLine("FUN", .cable), [stop("j", "Funiculaire Gare basse", 48.8835, 2.3431, 139),
                                                  stop("k", "Funiculaire Gare haute", 48.8858, 2.3430, 141)]),
            walk("w4", 141, 147, toward: address),
        ]
        return Journey(id: "montmartre", departure: at(55), arrival: at(147), transfers: 3, walkingDuration: 0, fareCents: nil, status: nil, legs: legs)
    }

    /// Le guidage arrêté à 16:25, après l'heure du funiculaire : seules les lignes validées au portique sont gardées, une
    /// par passage. Le funiculaire, sans validation, n'est plus inventé (même si le GPS a cru y voir le voyageur, qui
    /// montait l'escalier d'à côté).
    func testFunicularNeverTakenIsNotInvented() throws {
        let journey = montmartreJourney()
        let passes = RidePasses(entries: ["9103": at(51), "B": at(85), "2": at(130)])
        let records = TripRecord.records(from: journey, endedAt: at(145), passes: passes, boarded: ["9103", "B", "FUN"])
        XCTAssertEqual(records.map { $0.lines.map(\.code) }, [["9103"], ["B"], ["2"]])
        XCTAssertEqual(records.map(\.origin), ["Gare de Dourdan", "Massy - Palaiseau", "La Chapelle"])
        XCTAssertEqual(records.map(\.destination), ["Gare de Massy - Palaiseau", "Gare du Nord", "Anvers"])
        XCTAssertEqual(records.map(\.start), [at(51), at(85), at(130)], "l'heure du passage au portique")
        XCTAssertEqual(records.map(\.end), [at(80), at(122), at(136)])
        XCTAssertEqual(records.map { $0.validations ?? [] }, [[at(51)], [at(85)], [at(130)]])
        XCTAssertEqual(Set(records.map(\.id)).count, 3)
        XCTAssertTrue(records.allSatisfy { $0.journey == "montmartre" && $0.source == .guidance })
        XCTAssertEqual(records.last?.stops?.map(\.name), ["Barbès - Rochechouart", "Anvers"], "les arrêts du métro 2, pas du funiculaire")
        XCTAssertFalse(records.contains { $0.lines.contains { $0.mode == .cable } })
    }

    /// Sans validation (automatisation pas installée) : seulement les lignes où la montée a été constatée.
    func testWithoutValidationsOnlyConfirmedBoardingsCount() throws {
        let journey = montmartreJourney()
        XCTAssertEqual(TripRecord.records(from: journey, endedAt: at(145), passes: RidePasses(), boarded: []), [], "rien de prouvé")
        let bus = try XCTUnwrap(TripRecord.records(from: journey, endedAt: at(145), passes: RidePasses(), boarded: ["9103"]).first)
        XCTAssertEqual(bus.lines.map(\.code), ["9103"])
        XCTAssertEqual(bus.destination, "Gare de Massy - Palaiseau")
        XCTAssertEqual(bus.validations, [], "aucun passage")
        let upToAnvers = TripRecord.records(from: journey, endedAt: at(150), passes: RidePasses(), boarded: ["9103", "B", "2"])
        XCTAssertEqual(upToAnvers.map { $0.lines.map(\.code) }, [["9103", "B", "2"]])
        XCTAssertEqual(upToAnvers.first?.destination, "Anvers", "pas l'adresse : le funiculaire n'a pas été pris")
        let whole = TripRecord.records(from: journey, endedAt: at(150), passes: RidePasses(), boarded: ["9103", "B", "2", "FUN"])
        XCTAssertEqual(whole.first?.destination, "11 B Rue du Mont Cenis")
    }

    /// Avec des validations : un bus sans validation n'a pas été pris ; un métro pris sans repasser de portique, juste
    /// après le RER validé, est une correspondance du même passage.
    func testRailCorrespondenceWithoutGateFollowsItsValidation() {
        let journey = montmartreJourney()
        let records = TripRecord.records(from: journey, endedAt: at(140), passes: RidePasses(entries: ["B": at(85)]), boarded: ["9103", "B", "2"])
        XCTAssertEqual(records.map { $0.lines.map(\.code) }, [["B", "2"]])
        XCTAssertEqual(records.first?.origin, "Massy - Palaiseau")
        XCTAssertEqual(records.first?.destination, "Anvers")
    }

    /// Les validations enregistrées pendant le trajet, que le guidage n'a pas vues en direct, retrouvent leur section :
    /// à sa gare (position ou nom), peu avant son départ. Une validation ailleurs n'ouvre rien.
    func testStoredValidationsAreMatchedToTheirLegs() {
        let journey = montmartreJourney()
        let dourdan = NavigoValidation(date: at(51), coordinate: Coordinate(latitude: 48.5299, longitude: 2.0172), accuracy: 30)
        let massy = NavigoValidation(date: at(85), station: "Massy-Palaiseau")
        let chapelle = NavigoValidation(date: at(130), coordinate: Coordinate(latitude: 48.8846, longitude: 2.3597), accuracy: 50)
        let elsewhere = NavigoValidation(date: at(139), coordinate: Coordinate(latitude: 48.8584, longitude: 2.3470), accuracy: 20)
        let passes = RidePasses().completed(with: [elsewhere, chapelle, massy, dourdan], in: journey, until: at(145))
        XCTAssertEqual(passes.entries, ["9103": at(51), "B": at(85), "2": at(130)])
        XCTAssertTrue(StationName.same("Gare de Massy - Palaiseau", "Massy-Palaiseau"))
        XCTAssertFalse(StationName.same("La Chapelle", "Gare du Nord"))
    }

    /// L'ancien trajet guidé du 07/12 (enregistré avec le funiculaire) laisse la place à ses trois passages, chacun avec
    /// sa ligne ; un ancien trajet que ses passages justifient reste. Avec Liberté+, car, RER et métro font une seule
    /// course, au prix du RER.
    func testOldGuidedTripWithAnUnbackedLineMakesWayForItsPasses() throws {
        let old = TripRecord(id: "ancien", start: at(55), end: at(145), origin: "Gare de Dourdan", destination: "11 B Rue du Mont Cenis",
                             lines: [makeLine("9103", .bus), makeLine("B", .rer), makeLine("2", .metro), makeLine("FUN", .cable)], source: .guidance)
        let bus = TripRecord(id: "bus", start: at(-30), end: at(-26), origin: "Rue de Châteaudun", destination: "Gare de Dourdan",
                             lines: [makeLine("4451", .bus)], source: .guidance)
        var dourdan = NavigoValidation(date: at(51), station: "Gare de Dourdan")
        dourdan.exit = "Massy - Palaiseau"
        var massy = NavigoValidation(date: at(85), station: "Massy - Palaiseau")
        massy.exit = "Gare Du Nord"
        var chapelle = NavigoValidation(date: at(130), station: "La Chapelle")
        chapelle.exit = "Anvers"
        let inBus = NavigoValidation(date: at(-31), merchant: "Bus")
        let migrated = TripTimeline.migrate(trips: [old, bus], validations: [dourdan, massy, chapelle, inBus])
        XCTAssertEqual(migrated.trips.map(\.id), ["bus"])
        XCTAssertEqual(migrated.trips.first?.validations, [at(-31)])
        let rows = Expenses.trips(from: migrated.validations, besides: migrated.trips)
        XCTAssertEqual(rows.map { $0.lines.map(\.code) }, [["9103"], ["B"], ["2"]])
        XCTAssertEqual(rows.map(\.destination), ["Massy - Palaiseau", "Gare Du Nord", "Anvers"])
        XCTAssertTrue(rows.allSatisfy { $0.journey == "ancien" })
        // Plus rien à faire au deuxième passage.
        XCTAssertEqual(TripTimeline.migrate(trips: migrated.trips, validations: migrated.validations), migrated)

        let all = migrated.trips + rows
        let prices = Expenses.prices(of: all, pass: .libertePlus, reduced: false)
        XCTAssertEqual(try XCTUnwrap(prices[rows[0].id]?.amount), 1.64, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(prices[rows[1].id]?.amount), 0.40, accuracy: 0.001, "du car au RER : la différence")
        XCTAssertEqual(prices[rows[1].id]?.isConnection, true)
        XCTAssertEqual(prices[rows[2].id]?.isFree, true, "RER puis métro : correspondance")
        let month = Expenses.month(day(7), trips: all, pass: .libertePlus, reduced: false)
        XCTAssertEqual(month.trips, 2, "le bus 4451, puis car + RER + métro")
        XCTAssertEqual(month.spent, 1.64 + 2.04, accuracy: 0.001)
        let tickets = Expenses.month(day(7), trips: rows, pass: .tickets, reduced: false)
        XCTAssertEqual(tickets.spent, 2.05 + 2.55, accuracy: 0.001, "avec des tickets : un bus-tram et un métro-train-RER")
    }

    /// Une validation de sortie (gare de RER) n'est pas un trajet : elle donne la sortie du passage d'avant.
    func testExitValidationIsNotATrip() {
        let entry = NavigoValidation(date: day(9, 8), station: "Châtelet - Les Halles")
        var exit = NavigoValidation(date: day(9, 8).addingTimeInterval(25 * 60), station: "Saint-Germain-en-Laye")
        exit.isExit = true
        let rows = Expenses.trips(from: [exit, entry], besides: [])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.destination, "Saint-Germain-en-Laye")
    }

    /// Le guidage réenregistre un trajet en route : l'arrivée choisie par le voyageur reste.
    func testTravellersExitSurvivesRecordingAgain() throws {
        let journey = montmartreJourney()
        let passes = RidePasses(entries: ["2": at(130)])
        let first = try XCTUnwrap(TripRecord.records(from: journey, endedAt: at(133), passes: passes, boarded: []).first)
        XCTAssertEqual(first.destination, "Anvers", "en route : l'arrêt prévu")
        let chosen = first.choosingExit("Barbès - Rochechouart")
        XCTAssertEqual(chosen.alightedAt, 0)
        XCTAssertEqual(chosen.exitChosen, true)
        let again = try XCTUnwrap(TripRecord.records(from: journey, endedAt: at(150), passes: passes, boarded: []).first)
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.keepingExit(of: chosen).destination, "Barbès - Rochechouart")
        XCTAssertEqual(again.keepingExit(of: first).destination, "Anvers", "rien de choisi : l'arrêt prévu")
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
