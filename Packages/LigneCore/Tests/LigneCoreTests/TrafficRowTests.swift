import XCTest
@testable import LigneCore

/// Ce qu'une ligne affiche : l'info trafic d'abord, l'état officiel s'il est seul à signaler quelque chose ou s'il dit
/// la ligne interrompue (mêmes cas que web/test/traffic.test.ts, sur la même fixture).
final class TrafficRowTests: XCTestCase {
    private struct Fixture: Decodable {
        let resume: TrafficFeed
    }

    private func feed() throws -> TrafficFeed {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "traffic-feed", withExtension: "json", subdirectory: "Fixtures"))
        return try ServerCoding.decoder().decode(Fixture.self, from: Data(contentsOf: url)).resume
    }

    private func line(_ code: String, _ mode: TransitMode, id: String? = nil) -> LineInfo {
        LineInfo(id: id, code: code, mode: mode, modeName: "", colorHex: "000000", textColorHex: "FFFFFF", direction: "")
    }

    private func status(_ line: LineInfo, _ level: TrafficLevel, _ messages: [String] = []) -> LineStatus {
        LineStatus(line: line, level: level, messages: messages)
    }

    override func setUp() {
        super.setUp()
        L10n.use(language: "fr")
    }

    /// RER C, le 4 décembre 2026 à 18 h 42 : l'état officiel ne voyait que les travaux de Saint-Michel, l'info trafic
    /// avait la panne de signalisation depuis 18 h 15. L'incident passe devant.
    func testIncidentBeforeOldWorks() throws {
        let feed = try feed()
        let m13 = line("13", .metro, id: "line:IDFM:C01383")
        let works = status(m13, .disrupted, ["Saint-Michel du 14/09 au 19/12."])
        XCTAssertEqual(TrafficRow.describe(m13, status: works, feed: feed),
                       TrafficRow(headline: "Trafic perturbé", details: ["Incident technique sur un train - Trafic perturbé"], tone: .warning, level: .disrupted))
        // Interrompue d'après l'état officiel, seulement perturbée d'après l'info trafic : l'état officiel.
        XCTAssertEqual(TrafficRow.describe(m13, status: status(m13, .blocked, ["Accident"]), feed: feed),
                       TrafficRow(headline: "Trafic interrompu", details: ["Accident"], tone: .blocked, level: .blocked))
        XCTAssertEqual(TrafficRow.describe(m13, status: status(m13, .normal), feed: feed).headline, "Trafic perturbé")
        // Sans info trafic (démo, serveur injoignable) : l'état officiel.
        XCTAssertEqual(TrafficRow.describe(m13, status: works, feed: nil).details, ["Saint-Michel du 14/09 au 19/12."])
        // La page d'une ligne passe sa propre ligne de l'info trafic : même règle.
        XCTAssertEqual(TrafficRow.describe(status: works, found: feed.line(for: m13)).level, .disrupted)
        XCTAssertNil(TrafficRow.officialFirst(works, feed.line(for: m13)))
    }

    func testClosedStopsAreNotAPerturbedLine() throws {
        let feed = try feed()
        let n151 = line("N151", .bus, id: "line:IDFM:C01635")
        let row = TrafficRow.describe(n151, status: status(n151, .disrupted, ["Arrêt fermé"]), feed: feed)
        XCTAssertEqual(row.headline, "Arrêts non desservis")
        XCTAssertEqual(row.details, ["Territoire Mantois - Travaux Boulevard Calmette"])
        XCTAssertEqual(row.tone, .warning)
        XCTAssertEqual(row.level, .normal)
    }

    func testOfficialWhenTheFeedSaysNothingNow() throws {
        let feed = try feed()
        let rerB = line("B", .rer, id: "line:IDFM:C01743")
        XCTAssertEqual(TrafficRow.describe(rerB, status: status(rerB, .disrupted, ["Grève"]), feed: feed),
                       TrafficRow(headline: "Trafic perturbé", details: ["Grève"], tone: .warning, level: .disrupted))
        XCTAssertEqual(TrafficRow.describe(rerB, status: nil, feed: feed),
                       TrafficRow(headline: "Trafic normal", details: ["3 perturbations à venir"], tone: .normal, level: .normal))
        let m14 = line("14", .metro)
        XCTAssertEqual(TrafficRow.describe(m14, status: status(m14, .blocked), feed: feed).level, .blocked)
        XCTAssertEqual(TrafficRow.describe(m14, status: nil, feed: feed),
                       TrafficRow(headline: "Trafic normal", details: [], tone: .normal, level: .normal))
        let bus75 = TrafficRow.describe(line("75", .bus, id: "line:IDFM:C01110"), status: nil, feed: feed)
        XCTAssertEqual(bus75.headline, "Travaux en cours")
        XCTAssertEqual(bus75.tone, .warning)
        XCTAssertEqual(bus75.details, ["Travaux aux abords des points d'arrêts : service perturbé du 14/09 au 01/07"], "avec une majuscule")
    }

    func testMergedStatusesAndJourneys() throws {
        let feed = try feed()
        let official = ["7B", "13", "14"].map { code in
            status(line(code, .metro), code == "13" ? .disrupted : .normal, code == "13" ? ["Saint-Michel"] : [])
        }
        let merged = TrafficRow.merged(official, feed: feed)
        XCTAssertEqual(merged.map(\.level), [.disrupted, .disrupted, .normal])
        XCTAssertEqual(merged[1].messages, ["Incident technique sur un train - Trafic perturbé"])
        XCTAssertEqual(TrafficRow.merged(official, feed: nil), official)
        // Le guidage ajoute les autres lignes perturbées de l'info trafic (le bus 75), sans doublon.
        let journey = TrafficRow.journeyStatuses(official: official, feed: feed)
        XCTAssertEqual(journey.map(\.line.code), ["7B", "13", "14", "75"])
        XCTAssertEqual(journey.map(\.level), [.disrupted, .disrupted, .normal, .disrupted])
        XCTAssertEqual(TrafficRow.journeyStatuses(official: official, feed: nil), official)
    }
}
