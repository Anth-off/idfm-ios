import Foundation
import Testing
@testable import LigneCore

struct PassReportTests {
    private let calendar = Expenses.calendar
    private let now = Date(timeIntervalSinceReferenceDate: 123_456_789)

    private func ride(_ id: String, _ date: Date, duration: Double = 600) -> TripRecord {
        TripRecord(id: id, start: date, end: date.addingTimeInterval(duration),
                   origin: "Place du Marché", destination: "Jardin des Rêves",
                   lines: [], source: .guidance, distance: 1000)
    }

    @Test(arguments: NetworkPlan.allCases)
    func products(_ plan: NetworkPlan) {
        let key = plan.productID(bundle: "test")
        #expect(NetworkPlan.match(key, bundle: "test") == plan)
        #expect(NetworkPlan.match(key, bundle: "autre") == nil)
        #expect(NetworkPlan.match(key + ".extra", bundle: "test") == nil)
    }

    @Test(arguments: PassReport.Period.allCases)
    func periods(_ period: PassReport.Period) throws {
        let today = calendar.startOfDay(for: now)
        let first = try #require(calendar.date(byAdding: .day, value: 1 - period.rawValue, to: today))
        let previous = try #require(calendar.date(byAdding: .day, value: -period.rawValue, to: first))
        let result = PassReport(trips: [ride("a", first), ride("b", previous), ride("c", previous - 1),
                                       ride("d", first - 1), ride("e", now + 1)], period: period, now: now)
        #expect(result.current.journeys == 1)
        #expect(result.current.start == first)
        #expect(result.previous.journeys == 2)
        #expect(result.previous.activeDays == 2)
        #expect(result.previous.byWeekday.reduce(0, +) == 2)
    }

    @Test func connectionsAcrossMidnight() {
        let firstDay = PassReport(trips: [], period: .week, now: now).current.start
        var a = ride("a", firstDay - 800)
        var b = ride("b", firstDay + 100)
        a.journey = "commun"
        b.journey = "commun"
        let report = PassReport(trips: [b, a], period: .week, now: now)
        #expect(report.previous.journeys == 1)
        #expect(report.previous.connections == 1)
        #expect(report.previous.duration == 1500)
        #expect(report.previous.averageDuration == 1500)
        #expect(report.previous.distance == 2)
        #expect(report.current.journeys == 0)
    }

    @Test func missingMeasures() {
        var entry = ride("a", now, duration: 0)
        entry.distance = nil
        entry.source = .navigo
        let stats = PassReport(trips: [entry], period: .week, now: now).current
        #expect(stats.journeys == 1)
        #expect(stats.averageDuration == nil)
        #expect(stats.duration == nil)
        #expect(stats.distance == nil)
        #expect(stats.avoidedCO2 == nil)
    }
}
