import XCTest

/// Les captures d'écran de l'App Store, en démo : chaque écran clé, sur le simulateur choisi par le workflow.
final class CapturesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testCaptures() {
        capture("1-accueil", scene: "home", wait: 4)
        capture("2-itineraires", scene: "journeys", wait: 5)
        capture("3-guidage", scene: "guidance", wait: 16)
        capture("4-trafic", scene: "traffic", wait: 4)
        capture("5-trajets", scene: "history", wait: 4)
        capture("6-statistiques", scene: "stats", wait: 5)
    }

    private func capture(_ name: String, scene: String, wait seconds: TimeInterval) {
        let app = XCUIApplication()
        app.launchArguments = ["-captures", scene, "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        Thread.sleep(forTimeInterval: seconds)
        // En PNG, la taille exacte de l'écran : ce qu'attend l'App Store.
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
    }
}
