import XCTest
@testable import LigneCore

/// L'info trafic de toutes les lignes, telle que le serveur la donne (Fixtures/traffic-feed.json : sortie du serveur
/// sur une vraie réponse de PRIM, le 4 décembre 2026 à 13 h, heure de Paris).
final class TrafficFeedTests: XCTestCase {
    private struct Fixture: Decodable {
        let resume: TrafficFeed
        let metro13: LineTraffic
        let rerB: LineTraffic
        let bus75: LineTraffic
        let inconnue: LineTraffic
    }

    private let now = TrafficFeedTests.date("2026-12-04T12:00:00Z")

    private static func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    private func fixture() throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "traffic-feed", withExtension: "json", subdirectory: "Fixtures"))
        return try ServerCoding.decoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private func line(_ code: String, _ mode: TransitMode, id: String? = nil) -> LineInfo {
        LineInfo(id: id, code: code, mode: mode, modeName: "", colorHex: "000000", textColorHex: "FFFFFF", direction: "")
    }

    override func setUp() {
        super.setUp()
        L10n.use(language: "fr")
    }

    override func tearDown() {
        L10n.use(language: "fr")
        super.tearDown()
    }

    func testDecodesTheServerFeed() throws {
        let feed = try fixture().resume
        XCTAssertNotNil(feed.updatedAt)
        let m13 = try XCTUnwrap(feed.lines.first { $0.id == "line:IDFM:C01383" })
        XCTAssertEqual(m13.mode, .metro)
        XCTAssertEqual(m13.code, "13")
        XCTAssertEqual(m13.level, .disrupted)
        XCTAssertFalse(m13.works)
        XCTAssertEqual(m13.since, Self.date("2026-12-04T11:55:40Z"))
        XCTAssertEqual(m13.line.colorHex, "82C8E6")
        XCTAssertEqual(m13.line.displayName, "Métro 13")
        XCTAssertEqual(m13.status.level, .disrupted)
        XCTAssertEqual(m13.status.messages, ["Incident technique sur un train - Trafic perturbé"])
        XCTAssertEqual(m13.summary, "Trafic perturbé")

        // Bus 75 : déviation pour travaux depuis septembre, et des arrêts fermés ; couleur pas encore connue : gris.
        let bus75 = try XCTUnwrap(feed.lines.first { $0.code == "75" })
        XCTAssertEqual(bus75.mode, .bus)
        XCTAssertEqual(bus75.level, .disrupted)
        XCTAssertTrue(bus75.works)
        XCTAssertTrue(bus75.partial)
        XCTAssertEqual(bus75.line.colorHex, "8A93A3")
        XCTAssertEqual(bus75.summary, "Travaux en cours")

        let n151 = try XCTUnwrap(feed.lines.first { $0.code == "N151" })
        XCTAssertEqual(n151.level, .normal)
        XCTAssertEqual(n151.summary, "Arrêts non desservis")
        XCTAssertTrue(n151.status.messages.isEmpty)
        XCTAssertEqual(try XCTUnwrap(feed.lines.first { $0.code == "T12" }).summary, "Information")
        XCTAssertEqual(try XCTUnwrap(feed.lines.first { $0.code == "B" }).summary, "3 perturbations à venir")
    }

    func testWhatHappensRightNow() throws {
        let feed = try fixture().resume
        // Les incidents du jour ; pas la déviation du 75 (depuis septembre), ni les arrêts fermés du N151.
        XCTAssertEqual(feed.current(in: [.metro, .bus], now: now).map(\.code), ["7B", "13"])
        XCTAssertTrue(feed.current(in: [.bus], now: now).isEmpty)
        // Deux jours plus tard, l'incident du 13 n'est plus une nouvelle (s'il durait encore).
        XCTAssertFalse(try XCTUnwrap(feed.lines.first { $0.code == "13" }).isNews(now: now.addingTimeInterval(3 * 86_400)))
        let blocked = TrafficLine(id: "x", code: "12", mode: .metro, modeName: "Métro", level: .blocked, works: true,
                                  since: now.addingTimeInterval(-30 * 86_400))
        XCTAssertTrue(blocked.isNews(now: now), "une interruption reste toujours visible")
    }

    func testMatchingAndSearch() throws {
        let feed = try fixture().resume
        XCTAssertEqual(feed.line(for: line("13", .metro))?.id, "line:IDFM:C01383")
        XCTAssertEqual(feed.line(for: line("75", .bus, id: "line:IDFM:C01110"))?.code, "75")
        XCTAssertNil(feed.line(for: line("75", .bus, id: "line:IDFM:C09999")), "pas de rapprochement par numéro pour les bus")
        XCTAssertNil(feed.line(for: line("14", .metro)))

        XCTAssertEqual(feed.search("bus 75").map(\.code), ["75"])
        XCTAssertEqual(feed.search("n151").map(\.code), ["N151"])
        XCTAssertEqual(feed.search("RER B").map(\.code), ["B"])
        XCTAssertEqual(feed.search("métro 7b").map(\.code), ["7B"])
        XCTAssertEqual(feed.search("7").map(\.code), ["7B", "75"], "l'incident avant les travaux")
        XCTAssertEqual(feed.search("13").first?.code, "13")
        XCTAssertTrue(feed.search("   ").isEmpty)
        // Aussi pour les lignes qui roulent normalement (état officiel du métro, du RER…).
        XCTAssertEqual(TrafficFeed.match(code: "14", mode: .metro, query: "14"), 0)
        XCTAssertEqual(TrafficFeed.match(code: "14", mode: .metro, query: "métro 1"), 1)
        XCTAssertNil(TrafficFeed.match(code: "14", mode: .metro, query: "bus 14"))
        XCTAssertNil(TrafficFeed.match(code: "14", mode: .metro, query: "4"))
    }

    func testLiveSearchOnX() throws {
        let rerB = try XCTUnwrap(TrafficLinks.liveSearch(for: line("B", .rer)))
        let components = try XCTUnwrap(URLComponents(url: rerB, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "x.com")
        XCTAssertEqual(components.queryItems?.first { $0.name == "q" }?.value, "#RERB OR \"RER B\"")
        XCTAssertEqual(components.queryItems?.first { $0.name == "f" }?.value, "live")
        XCTAssertFalse(rerB.absoluteString.contains("#"), "le # est encodé")
        let metro = try XCTUnwrap(TrafficLinks.liveSearch(for: line("7B", .metro)))
        XCTAssertEqual(URLComponents(url: metro, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "#Ligne7B OR \"ligne 7B\" OR \"métro 7B\"")
        let tram = try XCTUnwrap(TrafficLinks.liveSearch(for: line("3a", .tram)))
        XCTAssertEqual(URLComponents(url: tram, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "#T3a OR \"tram T3a\"")
        XCTAssertNil(TrafficLinks.liveSearch(for: line(" ", .bus)))
    }

    func testLineDetail() throws {
        let f = try fixture()
        let incident = try XCTUnwrap(f.metro13.current.first)
        XCTAssertEqual(f.metro13.current.count, 1)
        XCTAssertEqual(incident.severity, .disrupted)
        XCTAssertEqual(incident.cause, .disruption)
        XCTAssertTrue(incident.isActive)
        XCTAssertTrue(incident.wholeLine)
        XCTAssertEqual(incident.title, "Incident technique sur un train - Trafic perturbé")
        XCTAssertEqual(incident.periods.first?.end, Self.date("2026-12-05T03:30:00Z"))
        XCTAssertTrue(incident.text.hasPrefix("Le trafic est perturbé entre Saint-Denis"))
        XCTAssertTrue(f.metro13.upcoming.isEmpty)

        XCTAssertTrue(f.rerB.current.isEmpty)
        XCTAssertEqual(f.rerB.upcoming.count, 3)
        XCTAssertTrue(f.rerB.upcoming.contains { $0.title.hasPrefix("Mouvement Social") })

        // Bus 75 : la déviation (toute la ligne) d'abord, puis les arrêts fermés, en orange et non en rouge.
        let first = try XCTUnwrap(f.bus75.current.first)
        XCTAssertTrue(first.wholeLine)
        let closure = try XCTUnwrap(f.bus75.current.first { !$0.wholeLine })
        XCTAssertEqual(closure.severity, .blocked)
        XCTAssertEqual(closure.level, .disrupted)
        XCTAssertEqual(closure.cause, .works)
        XCTAssertFalse(closure.stops.isEmpty)

        XCTAssertNil(f.inconnue.line)
        XCTAssertTrue(f.inconnue.disruptions.isEmpty)
    }

    func testWhenTexts() throws {
        let f = try fixture()
        let incident = try XCTUnwrap(f.metro13.current.first)
        // Fin à 4:30 (heure de Paris) le lendemain.
        XCTAssertEqual(TrafficFeedText.when(incident, now: now), "jusqu'à demain 4:30")
        let evening = try XCTUnwrap(f.rerB.upcoming.first { $0.periods.first?.begin == Self.date("2026-12-04T21:45:00Z") })
        XCTAssertEqual(TrafficFeedText.when(evening, now: now), "à partir de 22:45")
        let strike = try XCTUnwrap(f.rerB.upcoming.first { $0.title.hasPrefix("Mouvement Social") })
        XCTAssertEqual(TrafficFeedText.when(strike, now: now), "à partir de demain 3:00")
        // Plus loin : le jour en toutes lettres (abrégé).
        let later = TrafficFeedText.moment(Self.date("2026-12-07T06:00:00Z"), now: now)
        XCTAssertTrue(later.hasSuffix(" 7:00"), later)
        XCTAssertTrue(later.contains("7"), later)
        XCTAssertNotEqual(later, "7:00")
        XCTAssertEqual(TrafficFeedText.range(TrafficDisruption.Period(begin: Self.date("2026-12-04T21:45:00Z"), end: Self.date("2026-12-05T02:00:00Z")), now: now),
                       "22:45 → demain 3:00")

        let closure = try XCTUnwrap(f.bus75.current.first { !$0.wholeLine && $0.stops.count > 1 })
        let stops = try XCTUnwrap(TrafficFeedText.stops(closure))
        XCTAssertTrue(stops.hasPrefix("Arrêts touchés : "), stops)

        L10n.use(language: "en")
        XCTAssertEqual(TrafficFeedText.when(incident, now: now), "until tomorrow 4:30")
        XCTAssertEqual(TrafficFeedText.when(strike, now: now), "from tomorrow 3:00")
        XCTAssertEqual(try XCTUnwrap(f.resume.lines.first { $0.code == "75" }).summary, "Engineering works")
    }

    func testMyLinesAreTheMostUsed() {
        let m13 = line("13", .metro, id: "line:IDFM:C01383")
        let rerB = line("B", .rer, id: "line:IDFM:C01743")
        let bus75 = line("75", .bus, id: "line:IDFM:C01110")
        let old = line("1", .metro, id: "line:IDFM:C01371")
        func trip(_ daysAgo: Double, _ lines: [LineInfo]) -> TripRecord {
            let start = now.addingTimeInterval(-daysAgo * 86_400)
            return TripRecord(id: UUID().uuidString, start: start, end: start.addingTimeInterval(1800), origin: "A", destination: "B",
                              lines: lines, source: .guidance)
        }
        let trips = [trip(1, [m13, rerB]), trip(2, [m13]), trip(3, [bus75]), trip(120, [old]), trip(5, [rerB, m13])]
        XCTAssertEqual(MyLines.from(trips, now: now).map(\.code), ["13", "B", "75"])
        XCTAssertEqual(MyLines.from(trips, now: now, limit: 1).map(\.code), ["13"])
        XCTAssertTrue(MyLines.from([], now: now).isEmpty)
    }
}
