import XCTest

/// Les captures d'écran de l'App Store, sur le simulateur choisi par le workflow : d'abord la carte en relief et la
/// fiche d'un véhicule (vraies données du serveur de l'app), puis chaque écran clé en démo.
final class CapturesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testCaptures() {
        // Le premier lancement charge les tuiles, les immeubles et les modèles des véhicules : il attend plus longtemps.
        carte("1-carte", view: "chatelet-jour", wait: 30)
        carte("2-fiche", view: "gare-du-nord-fiche", wait: 30)
        capture("3-itineraires", scene: "journeys", wait: 5)
        capture("4-guidage", scene: "ride", wait: 18)
        capture("5-accueil", scene: "home", wait: 4)
        capture("6-trafic", scene: "traffic", wait: 4)
        capture("7-trajets", scene: "history", wait: 4)
        capture("8-statistiques", scene: "stats", wait: 5)
    }

    /// Un écran de la démo (`-captures`).
    private func capture(_ name: String, scene: String, wait seconds: TimeInterval) {
        shoot(name, arguments: ["-captures", scene], wait: seconds)
    }

    /// Une vue de la carte en relief (`-carte`, version de développement) : sa caméra, sa lumière et sa météo.
    private func carte(_ name: String, view: String, wait seconds: TimeInterval) {
        shoot(name, arguments: ["-carte", view], wait: seconds)
    }

    private func shoot(_ name: String, arguments: [String], wait seconds: TimeInterval) {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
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
