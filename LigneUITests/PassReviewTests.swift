import StoreKitTest
import XCTest

/// Deux captures privées pour les fiches des abonnements, sans achat ni compte Apple.
final class PassReviewTests: XCTestCase {
    func testOffresFrancaises() throws {
        #if DEBUG
        throw XCTSkip("Ces captures nécessitent le schéma CapturesPass en Release.")
        #else
        continueAfterFailure = false
        let config = try XCTUnwrap(Bundle(for: PassReviewTests.self).url(forResource: "PassReseau", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.storefront = "FRA"
        defer { session.clearTransactions() }

        let app = XCUIApplication()
        app.launchArguments = ["-captures", "history", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryM"]
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["networkpass.open"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30), "PASS_ENTREE")
        entry.tap()
        let annual = app.buttons["networkpass.annual"]
        let monthly = app.buttons["networkpass.monthly"]
        for _ in 0..<3 {
            if annual.waitForExistence(timeout: 10) { break }
            let retry = app.buttons["Réessayer"]
            if retry.exists { retry.tap() }
        }
        XCTAssertTrue(annual.exists && monthly.exists, "PASS_TARIFS")
        XCTAssertFalse(app.buttons["pass.preview.start"].exists, "PASS_OUTILS")
        let buy = app.buttons["networkpass.purchase"]
        XCTAssertTrue(buy.waitForExistence(timeout: 10) && buy.isEnabled, "PASS_ACHAT")
        XCTAssertTrue(buy.label.contains("7 jours"), "PASS_ESSAI")
        for (button, name, price) in [(annual, "1-annuel", "19,99"), (monthly, "2-mensuel", "2,99")] {
            if !button.isSelected { button.tap() }
            XCTAssertTrue(button.isSelected && button.label.contains(price), "PASS_FORMULE")
            let renewal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                              "Renouvellement automatique", price)).firstMatch
            XCTAssertTrue(renewal.waitForExistence(timeout: 8), "PASS_RENOUVELLEMENT")
            if renewal.frame.maxY > app.frame.maxY - 38 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54)))
            }
            XCTAssertTrue(buy.isHittable && renewal.isHittable, "PASS_VISIBILITE")
            let photo = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            photo.name = name
            photo.lifetime = .keepAlways
            add(photo)
        }
        #endif
    }
}
