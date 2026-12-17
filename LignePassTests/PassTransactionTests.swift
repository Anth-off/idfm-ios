import StoreKit
import StoreKitTest
import UIKit
import XCTest
@testable import Ligne

/// Ce test s'exécute dans le processus de l'app. Le catalogue et les achats restent sur le simulateur.
final class PassTransactionTests: XCTestCase {
    @MainActor
    func testIconesEtApercu() throws {
        let icons = PassIcon.collection
        let info = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let choices = try XCTUnwrap(info["CFBundleAlternateIcons"] as? [String: Any])
        XCTAssertEqual(icons.count, 30)
        XCTAssertEqual(Set(icons.map(\.id)), Set(choices.keys))
        for icon in icons {
            XCTAssertNotNil(UIImage(named: icon.id + "Preview"))
        }
        let store = PassStore()
        XCTAssertFalse(store.access.isOwner)
        store.preview = true
        XCTAssertTrue(store.unlocked)
        XCTAssertFalse(store.access.isOwner)
        store.preview = false
        XCTAssertFalse(store.unlocked)
    }

    func testExpirationDuCadeau() {
        let code = String(repeating: "A", count: 16)
        let end = Date(timeIntervalSinceReferenceDate: 345_678)
        let grant = PassAccount(code: code, owner: false, active: true, expiresAt: end.timeIntervalSince1970, gifts: nil)
        XCTAssertTrue(grant.valid(at: end - 1))
        XCTAssertFalse(grant.valid(at: end))
        XCTAssertEqual(PassAccount.normalize(PassAccount.display(code).lowercased()), code)
    }

    @MainActor
    func testCycleDuPass() async throws {
        let url = try XCTUnwrap(Bundle(for: PassTransactionTests.self).url(forResource: "PassReseau", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        defer { session.clearTransactions() }

        let store = PassStore()
        await store.refresh()
        XCTAssertFalse(store.unlocked)
        await store.loadOffers()
        XCTAssertEqual(store.offers.count, 2)
        let monthly = try XCTUnwrap(store.offers.first { $0.id == .monthly })
        let annual = try XCTUnwrap(store.offers.first { $0.id == .annual })
        XCTAssertTrue(monthly.weekTrial)
        XCTAssertTrue(annual.weekTrial)
        await store.purchase(monthly)
        XCTAssertEqual(store.activePlan, .monthly)
        XCTAssertTrue(store.unlocked)

        let reopened = PassStore()
        await reopened.refresh()
        XCTAssertEqual(reopened.activePlan, .monthly)
        try session.expireSubscription(productIdentifier: monthly.product.id)
        await reopened.refresh()
        XCTAssertFalse(reopened.unlocked)
        await reopened.loadOffers()
        XCTAssertFalse(reopened.offers.contains { $0.weekTrial })
        await reopened.purchase(annual)
        XCTAssertEqual(reopened.activePlan, .annual)
    }
}
