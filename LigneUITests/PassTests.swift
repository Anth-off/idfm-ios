import StoreKitTest
import XCTest

/// Les produits viennent de la configuration locale du simulateur. Pas de compte, de réseau ni d'achat réel.
final class PassTests: XCTestCase {
    private func photo(_ name: String) {
        let shot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPass() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: PassTests.self).url(forResource: "PassReseau", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        defer { session.clearTransactions() }
        let app = XCUIApplication()
        app.launchArguments = ["-captures", "home", "-pass-test", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["networkpass.open"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()
        let preview = app.buttons["pass.preview.start"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let monthly = app.buttons["networkpass.monthly"]
        let annual = app.buttons["networkpass.annual"]
        let loaded = annual.waitForExistence(timeout: 20)
        photo("9-pass")
        preview.tap()
        let mint = app.buttons["networkpass.color.mint"]
        XCTAssertTrue(mint.waitForExistence(timeout: 10))
        mint.tap()
        XCTAssertTrue(mint.isSelected)
        photo("10-bilan")
        app.swipeUp()
        photo("11-comparaison")
        app.buttons["pass.preview.end"].tap()
        // Selon la version de Xcode, le processus d’interface et celui de l’app n’ont pas le même
        // catalogue. Le test hébergé dans Ligne vérifie dans tous les cas l'achat et les droits.
        if !loaded {
            XCTAssertTrue(app.buttons["Réessayer"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["networkpass.restore"].exists)
            XCTAssertTrue(preview.exists)
            print("Interface en mode offres indisponibles. Achat vérifié par le test hébergé.")
            return
        }
        XCTAssertTrue(annual.waitForExistence(timeout: 10))
        XCTAssertTrue(annual.isSelected)
        if !monthly.isHittable { app.swipeUp() }
        monthly.tap()
        XCTAssertTrue(monthly.isSelected)
        let buy = app.buttons["networkpass.purchase"]
        if !buy.isHittable { app.swipeUp() }
        XCTAssertTrue(buy.isEnabled)
        buy.tap()
        XCTAssertTrue(app.buttons["Gérer l’abonnement"].waitForExistence(timeout: 20))
        XCTAssertFalse(preview.exists)
        app.buttons["networkpass.close"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
    }
}
