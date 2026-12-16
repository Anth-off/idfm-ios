import XCTest

/// Contrôle de la localisation au simulateur (CI, job « carte ») : un premier lancement comme un nouvel utilisateur
/// (présentation, localisation autorisée « pendant l'utilisation »), l'onglet Carte, un autre onglet, la carte à
/// nouveau, puis l'app en arrière-plan. L'app note chaque démarrage et arrêt de suivi de position
/// (AuditLocalisation, version de développement seulement) ; la CI lit ce relevé (scripts/audit_localisation.py)
/// et vérifie que rien — ni l'app, ni Mapbox — ne suit la position hors de l'onglet Carte ou d'un trajet guidé.
final class AuditLocalisationTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testLocalisationHorsCarte() {
        let app = XCUIApplication()
        // La présentation enregistre elle-même la version courante. Une valeur forcée ici réouvrirait
        // les nouveautés après la demande de localisation à chaque changement de version.
        app.launchArguments = ["-auditLocalisation", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-calendar.offered", "YES"]
        app.launch()

        // La présentation du premier lancement : « Continuer » demande la localisation, autorisée pendant l'utilisation.
        let continuer = app.buttons["Continuer"]
        if continuer.waitForExistence(timeout: 20) { continuer.tap() }
        allowLocationWhileUsing()
        Thread.sleep(forTimeInterval: 5)

        // L'onglet Carte (Mapbox) : les tuiles, les modèles, la position.
        let carte = app.tabBars.buttons["Carte"]
        XCTAssertTrue(carte.waitForExistence(timeout: 15), "onglet Carte introuvable")
        carte.tap()
        Thread.sleep(forTimeInterval: 25)

        // Un autre onglet, l'app toujours au premier plan : la carte n'est plus à l'écran.
        app.tabBars.buttons["Trajet"].tap()
        Thread.sleep(forTimeInterval: 15)

        // La carte à nouveau, puis l'app en arrière-plan depuis la carte.
        carte.tap()
        Thread.sleep(forTimeInterval: 12)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 30)

        // Retour dans l'app, puis fin.
        app.activate()
        Thread.sleep(forTimeInterval: 5)
        app.terminate()
    }

    /// L'alerte d'iOS (dans la langue du simulateur) : « Autoriser lorsque l'app est active ».
    private func allowLocationWhileUsing() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = ["Allow While Using App", "Autoriser lorsque l’app est active", "Autoriser lorsque l'app est active",
                      "Autoriser pendant l’utilisation de l’app", "Autoriser pendant l'utilisation de l'app"]
        for _ in 0..<15 {
            for label in labels where springboard.buttons[label].exists {
                springboard.buttons[label].tap()
                return
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
