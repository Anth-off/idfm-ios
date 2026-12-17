import StoreKit
import StoreKitTest
import UIKit
import XCTest
@testable import Ligne

/// Ce test s'exécute dans le processus de l'app. Le catalogue et les achats restent sur le simulateur.
final class PassTransactionTests: XCTestCase {
    /// Vérifier le service du simulateur avec un produit standard indépendant du fichier du Pass.
    /// Une erreur de lecture ou un catalogue du Pass partiellement disponible reste un échec.
    private func localStoreUnavailable() async throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".storekit")
        let data = """
        {
          "identifier": "BA29117C",
          "nonRenewingSubscriptions": [],
          "products": [{
            "displayPrice": "0.99", "familyShareable": false, "internalID": "DAD021EA",
            "localizations": [{"displayName": "Test", "description": "Test", "locale": "en_US"}],
            "productID": "test.catalogue.temoin", "referenceName": "Test", "type": "NonConsumable"
          }],
          "subscriptionGroups": [],
          "settings": {"_locale": "en_US", "_storefront": "USA", "_disableDialogs": true},
          "version": {"major": 4, "minor": 0}
        }
        """
        try Data(data.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = try SKTestSession(contentsOf: url)
        probe.disableDialogs = true
        defer { probe.clearTransactions() }
        let id = "test.catalogue.temoin"
        for _ in 0..<4 {
            let products = try await Product.products(for: [id])
            if !products.isEmpty { return false }
            try await Task.sleep(for: .milliseconds(500))
        }
        do {
            _ = try await probe.buyProduct(identifier: id, options: [])
            return false
        } catch {
            return true
        }
    }

    @MainActor
    func testIconesEtApercu() async throws {
        let icons = PassIcon.collection
        let info = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let choices = try XCTUnwrap(info["CFBundleAlternateIcons"] as? [String: Any])
        XCTAssertEqual(icons.count, 30)
        XCTAssertEqual(Set(icons.map(\.id)), Set(choices.keys), "PASS_ICONES")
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
        let session: SKTestSession
        if Bundle.main.url(forResource: "PassReseau", withExtension: "storekit") != nil {
            session = try SKTestSession(configurationFileNamed: "PassReseau")
        } else {
            session = try SKTestSession(contentsOf: url)
        }
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.storefront = "FRA"
        defer { session.clearTransactions() }

        let store = PassStore()
        await store.refresh()
        XCTAssertFalse(store.unlocked, "PASS_INITIAL")
        let identifiers = Set(["com.anthoff.ligne.pass.monthly", "com.anthoff.ligne.pass.annual"])
        let bundle = try XCTUnwrap(Bundle.main.bundleIdentifier, "PASS_BUNDLE_ABSENT")
        XCTAssertEqual(identifiers, Set([bundle + ".pass.monthly", bundle + ".pass.annual"]), "PASS_BUNDLE")
        // Le service StoreKit du simulateur se lance en parallèle avec le premier processus de test.
        for _ in 0..<8 {
            await store.loadOffers()
            if store.offers.count == 2 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        if store.offers.count != 2 {
            let raw = try await Product.products(for: identifiers)
            if raw.isEmpty {
                // Faire la distinction entre un catalogue absent du simulateur et un produit filtré.
                do {
                    _ = try await session.buyProduct(identifier: bundle + ".pass.monthly", options: [])
                    await store.refresh()
                    XCTFail(store.activePlan == .monthly ? "PASS_CATALOGUE_SEUL" : "PASS_HORS_APP")
                } catch {
                    if try await localStoreUnavailable() {
                        throw XCTSkip("PASS_SIMULATEUR_INDISPONIBLE — ni le catalogue du Pass ni le produit témoin ne fonctionnent.")
                    }
                    let problem = error as NSError
                    XCTFail("PASS_CATALOGUE_VIDE \(problem.domain) Code=\(problem.code)")
                }
            } else if raw.count != 2 {
                XCTFail("PASS_CATALOGUE_PARTIEL")
            } else if raw.contains(where: { $0.subscription == nil }) {
                XCTFail("PASS_TYPE_PRODUIT")
            } else {
                XCTFail("PASS_PERIODE_PRODUIT")
            }
            return
        }
        let monthly = try XCTUnwrap(store.offers.first { $0.id == .monthly }, "PASS_MENSUEL_ABSENT")
        let annual = try XCTUnwrap(store.offers.first { $0.id == .annual }, "PASS_ANNUEL_ABSENT")
        XCTAssertTrue(monthly.weekTrial, "PASS_ESSAI_MENSUEL")
        XCTAssertTrue(annual.weekTrial, "PASS_ESSAI_ANNUEL")
        store.preview = true
        await store.testPurchase(annual)
        XCTAssertNil(store.activePlan, "PASS_APERCU_SANS_ACHAT")
        store.preview = false
        await store.purchase(monthly)
        XCTAssertEqual(store.activePlan, .monthly, "PASS_ACHAT_MENSUEL")
        XCTAssertTrue(store.unlocked, "PASS_DEVERROUILLAGE")
        await store.testPurchase(monthly)
        XCTAssertEqual(store.activePlan, .monthly, "PASS_FORMULE_DEJA_ACTIVE")

        let reopened = PassStore()
        await reopened.refresh()
        XCTAssertEqual(reopened.activePlan, .monthly, "PASS_REOUVERTURE")
        try session.expireSubscription(productIdentifier: monthly.product.id)
        for _ in 0..<20 {
            await reopened.refresh()
            if !reopened.unlocked { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertFalse(reopened.unlocked, "PASS_EXPIRATION")
        await reopened.loadOffers()
        XCTAssertFalse(reopened.offers.contains { $0.weekTrial }, "PASS_DEUXIEME_ESSAI")
        await reopened.purchase(annual)
        XCTAssertEqual(reopened.activePlan, .annual, "PASS_ACHAT_ANNUEL")
    }
}
