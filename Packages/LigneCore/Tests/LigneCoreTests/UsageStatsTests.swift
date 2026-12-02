import Foundation
import XCTest
@testable import LigneCore

/// Un faux UserDefaults, en mémoire.
private final class FakeStorage: UsageStorage {
    var values: [String: Any] = [:]
    func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
    func double(forKey defaultName: String) -> Double { values[defaultName] as? Double ?? 0 }
    func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    func removeObject(forKey defaultName: String) { values[defaultName] = nil }
}

/// Ce qui part au serveur (et ce qui y est effacé).
private final class FakeServer: @unchecked Sendable {
    var batches: [UsageBatch] = []
    var erased: [String] = []
    var fails = false
}

/// Statistiques d'utilisation anonymes : première ouverture, sessions, écrans, envoi par lots, refus.
@MainActor
final class UsageStatsTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_796_000_000)
    private let storage = FakeStorage()
    private let server = FakeServer()

    private func makeStats() -> UsageStats {
        let server = server
        return UsageStats(configuration: .init(channel: "appstore", version: "1.1 (57)", lang: "fr"), storage: storage,
                          now: { [unowned self] in self.clock },
                          send: { batch in if server.fails { throw URLError(.notConnectedToInternet) }; server.batches.append(batch) },
                          erase: { install in server.erased.append(install) })
    }

    func testFirstOpeningSessionsAndScreensAreSentAsOneBatch() async {
        let stats = makeStats()
        stats.appDidBecomeActive()
        let install = try? XCTUnwrap(stats.install)
        XCTAssertEqual(install, install?.lowercased())
        stats.screen("trajet")
        clock += 1
        stats.screen("trajet")  // revu tout de suite : une seule fois
        clock += 30
        stats.action("recherche")
        clock += 89
        stats.appDidEnterBackground()
        XCTAssertEqual(stats.pending.map(\.kind), [.install, .screen, .action, .session])
        XCTAssertEqual(stats.pending.last?.duration, 120)

        let sent = await stats.flush()
        XCTAssertTrue(sent)
        XCTAssertEqual(server.batches.count, 1)
        let batch = server.batches[0]
        XCTAssertEqual(batch.install, install)
        XCTAssertEqual([batch.channel, batch.version, batch.lang], ["appstore", "1.1 (57)", "fr"])
        XCTAssertEqual(batch.events.map(\.name), [nil, "trajet", "recherche", nil])
        XCTAssertTrue(stats.pending.isEmpty)

        // Deuxième ouverture : pas de nouvelle « installation », le même numéro.
        clock += 3600
        stats.appDidBecomeActive()
        XCTAssertEqual(stats.install, install)
        XCTAssertFalse(stats.pending.contains { $0.kind == .install })
    }

    func testFailedSendKeepsEventsAcrossLaunches() async {
        let stats = makeStats()
        stats.appDidBecomeActive()
        clock += 10
        stats.appDidEnterBackground()
        server.fails = true
        let sent = await stats.flush()
        XCTAssertFalse(sent)
        XCTAssertEqual(stats.pending.count, 2)
        // L'app relancée retrouve ce qui n'est pas parti.
        let relaunched = makeStats()
        XCTAssertEqual(relaunched.pending.count, 2)
        server.fails = false
        let resent = await relaunched.flush()
        XCTAssertTrue(resent)
        XCTAssertEqual(server.batches.first?.events.count, 2)
    }

    func testRefusalStopsEverythingAndErasesTheServerSide() async throws {
        let stats = makeStats()
        stats.appDidBecomeActive()
        let install = try XCTUnwrap(stats.install)
        stats.screen("carte")
        stats.setEnabled(false)
        XCTAssertFalse(stats.isEnabled)
        XCTAssertNil(stats.install)
        XCTAssertTrue(stats.pending.isEmpty)
        stats.screen("carte")
        stats.appDidBecomeActive()
        XCTAssertTrue(stats.pending.isEmpty, "plus rien n'est noté")
        let sent = await stats.flush()
        XCTAssertFalse(sent)
        for _ in 0..<20 where server.erased.isEmpty { await Task.yield() }
        XCTAssertEqual(server.erased, [install])
    }

    func testInstallNumberIsRenewedAfterThirteenMonthsWithoutCountingANewInstall() async {
        let stats = makeStats()
        stats.appDidBecomeActive()
        let first = stats.install
        stats.appDidEnterBackground()
        _ = await stats.flush()
        clock += UsageStats.installLifetime + 86_400
        stats.appDidBecomeActive()
        XCTAssertNotEqual(stats.install, first)
        XCTAssertFalse(stats.pending.contains { $0.kind == .install })
    }

    func testPendingEventsAreCapped() {
        let stats = makeStats()
        stats.appDidBecomeActive()
        for i in 0..<400 { stats.action("a\(i)") }
        XCTAssertEqual(stats.pending.count, UsageStats.maxPending)
        XCTAssertEqual(stats.pending.last?.name, "a399")
    }

    func testDashboardDecodesTheServerSummary() throws {
        let json = #"""
        {"channel":"appstore","generatedAt":1796000000000,"today":"2026-12-03",
         "totals":{"installs":2,"installsToday":1,"installs7":2,"active1":1,"active7":2,"active30":2},
         "sessions7":{"count":3,"avgSeconds":150,"medianSeconds":100,"perUser":1.5},
         "retention":{"cohort":1,"returned":1,"day1":1,"day1Cohort":1,"day7":null,"day7Cohort":0},
         "days":[{"day":"2026-12-03","installs":1,"active":1,"sessions":1,"avgSeconds":50}],
         "screens":[{"name":"carte","count":2,"users":1}],"actions":[{"name":"recherche","count":1,"users":1}],
         "versions":[{"value":"1.1 (57)","users":2}],"languages":[{"value":"fr","users":2}],
         "accounts":{"total":1,"new7":0,"days":[{"day":"2026-12-03","created":0}]}}
        """#
        let dashboard = try JSONDecoder().decode(UsageDashboard.self, from: Data(json.utf8))
        XCTAssertEqual(dashboard.totals.active7, 2)
        XCTAssertEqual(dashboard.sessions7.medianSeconds, 100)
        XCTAssertNil(dashboard.retention.day7)
        XCTAssertEqual(dashboard.screens.first?.name, "carte")
        XCTAssertEqual(dashboard.accounts.total, 1)
    }
}
