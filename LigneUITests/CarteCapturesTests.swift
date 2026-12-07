import XCTest

/// Photos de la carte en relief (Mapbox) au simulateur, sur les vraies données : lancées à la demande par la CI
/// (« carte »), pour voir le rendu sans iPhone. Elles ne font pas partie des captures de l'App Store.
final class CarteCapturesTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testCarte() {
        // Le premier lancement charge les tuiles et les modèles : il attend plus longtemps.
        // Un nouveau quartier aussi : au simulateur de la CI, ses immeubles en relief mettent du temps à arriver.
        capture("chatelet-jour", wait: 18)
        capture("chatelet-nuit", wait: 12)
        capture("gare-de-lyon-pluie", wait: 25)
        capture("defense-neige", wait: 25)
        capture("seine-brume", wait: 20)
        capture("gare-du-nord-fiche", wait: 25, again: 4)
        capture("paris-nuit", wait: 15)
        capture("a-plat", wait: 15)
        // Le guidage sur la carte en relief (démo) : à bord, la caméra derrière la rame ; puis une minute avant l'arrêt
        // où descendre : en relief, la descente vers la vue du dessus, et « Descendez ici » à l'arrivée.
        guidage("ride", at: [25])
        guidage("approach", at: [12, 32, 52])
        // La mascotte, les écrans vides, les messages, les nouveautés, et « Où êtes-vous descendu ? » (sans carte).
        for page in 1...6 { galerie(page) }
    }

    /// Le guidage de la démo (`-captures`), une photo à chacun de ces instants après le lancement.
    private func guidage(_ scene: String, at moments: [TimeInterval]) {
        let app = XCUIApplication()
        app.launchArguments = ["-captures", scene, "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        var elapsed: TimeInterval = 0
        for (index, moment) in moments.enumerated() {
            Thread.sleep(forTimeInterval: max(0, moment - elapsed))
            elapsed = moment
            attach("carte-guidage-\(scene)" + (moments.count > 1 ? "-\(index + 1)" : ""))
        }
        app.terminate()
    }

    private func galerie(_ page: Int) {
        let app = XCUIApplication()
        app.launchArguments = ["-galerie", "\(page)", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        Thread.sleep(forTimeInterval: 3)
        attach("carte-galerie-\(page)")
        app.terminate()
    }

    /// Une photo après `wait` secondes ; avec `again`, une seconde quelques secondes plus tard (les véhicules avancent).
    private func capture(_ name: String, wait: TimeInterval, again: TimeInterval? = nil) {
        let app = XCUIApplication()
        app.launchArguments = ["-carte", name, "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        Thread.sleep(forTimeInterval: wait)
        attach("carte-\(name)")
        if let again {
            Thread.sleep(forTimeInterval: again)
            attach("carte-\(name)-suite")
        }
        app.terminate()
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
