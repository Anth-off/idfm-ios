import XCTest

/// Les captures d'écran de l'App Store, sur le simulateur choisi par le workflow : d'abord la carte en relief et la
/// fiche d'un véhicule (vraies données du serveur de l'app), puis chaque écran clé en démo.
final class CapturesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testCaptures() {
        // Chaque vue de la carte est d'abord ouverte sans capture : ses tuiles, ses immeubles en relief et les modèles
        // des véhicules sont alors en cache, et la capture les a tous (au premier passage, un quartier peut rester vide).
        carte(nil, view: "gare-de-lyon-jour", wait: 35)
        carte("1-carte", view: "gare-de-lyon-jour", wait: 25)
        carte(nil, view: "gare-du-nord-fiche", wait: 30)
        carte("2-fiche", view: "gare-du-nord-fiche", wait: 25)
        capture("3-itineraires", scene: "journeys", wait: 5)
        capture("4-guidage", scene: "ride", wait: 18)
        capture("5-accueil", scene: "home", wait: 4)
        capture("6-trafic", scene: "traffic", wait: 4)
        capture("7-trajets", scene: "history", wait: 4)
        capture("8-statistiques", scene: "stats", wait: 5)
    }

    /// Vérification indépendante de la fiche du magasin, sans compte, réseau du projet ni jeton de carte.
    func testPetitsEcrans() {
        let scenes = ["home", "journeys", "guidance", "ride", "approach", "traffic", "history", "stats"]
        for (index, scene) in scenes.enumerated() {
            shoot("\(index + 1)-\(scene)", arguments: ["-captures", scene,
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"], wait: 5)
        }
    }

    /// Un écran de la démo (`-captures`).
    private func capture(_ name: String, scene: String, wait seconds: TimeInterval) {
        shoot(name, arguments: ["-captures", scene], wait: seconds)
    }

    /// Une vue de la carte en relief (`-carte`, version de développement) : sa caméra, sa lumière et sa météo.
    /// Sans nom : ouverte sans capture, pour tout mettre en cache.
    private func carte(_ name: String?, view: String, wait seconds: TimeInterval) {
        shoot(name, arguments: ["-carte", view], wait: seconds)
    }

    private func shoot(_ name: String?, arguments: [String], wait seconds: TimeInterval) {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        Thread.sleep(forTimeInterval: seconds)
        XCTAssertEqual(app.state, .runningForeground)
        guard let name else {
            app.terminate()
            return
        }
        // En PNG, la taille exacte de l'écran : ce qu'attend l'App Store.
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if name == "2-journeys" {
            let sorting = app.buttons["Moins de changements"]
            XCTAssertTrue(sorting.waitForExistence(timeout: 10))
            XCTAssertTrue(sorting.isHittable)
            sorting.tap()
            XCTAssertTrue(sorting.isSelected)
            XCTAssertTrue(app.buttons["Démarrer le guidage"].isHittable)
        } else if name == "4-ride" {
            let minimize = app.buttons["Réduire le guidage"]
            XCTAssertTrue(minimize.waitForExistence(timeout: 10))
            minimize.tap()
            let resume = app.buttons["guidance.resume"]
            XCTAssertTrue(resume.waitForExistence(timeout: 10))
            resume.tap()
            XCTAssertTrue(minimize.waitForExistence(timeout: 10))
        }
        app.terminate()
    }
}
