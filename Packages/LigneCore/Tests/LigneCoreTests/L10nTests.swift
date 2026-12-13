import Foundation
import XCTest
@testable import LigneCore

/// Les textes de LigneCore en anglais, espagnol, allemand et italien : chaque texte affiché a sa traduction, les
/// valeurs y sont bien placées.
final class L10nTests: XCTestCase {
    func testValuesAreFilledInOrderOrByPosition() {
        XCTAssertEqual(L10n.fill("Montez à %@ · %@", ["Châtelet", "8:12"]), "Montez à Châtelet · 8:12")
        XCTAssertEqual(L10n.fill("%2$@ puis %1$@", ["a", "b"]), "b puis a")
        XCTAssertEqual(L10n.fill("%@ %% de retards", ["23"]), "23 % de retards")
        XCTAssertEqual(L10n.fill("Sans valeur", []), "Sans valeur")
    }

    func testEnglishTranslations() {
        XCTAssertEqual(L10n.translate("Montez à %@ · %@", ["Châtelet", "8:12"], language: "en"), "Board at Châtelet · 8:12")
        XCTAssertEqual(L10n.translate("D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus)", ["4", "23"], language: "en"),
                       "Usually 4 min late at this time (23% of runs 5 min or more late)")
        XCTAssertEqual(L10n.translate("Prenez %@ direction %@", ["metro line 9", "Mairie de Montreuil"], language: "en"),
                       "Take metro line 9 towards Mairie de Montreuil")
        // En français (langue de référence), la clé elle-même.
        XCTAssertEqual(tr("Montez à %@ · %@", "Châtelet", "8:12"), "Montez à Châtelet · 8:12")
    }

    func testSpanishGermanAndItalianTranslations() {
        XCTAssertEqual(L10n.translate("Montez à %@ · %@", ["Châtelet", "8:12"], language: "es"), "Sube en Châtelet · 8:12")
        XCTAssertEqual(L10n.translate("Montez à %@ · %@", ["Châtelet", "8:12"], language: "de"), "Einsteigen in Châtelet · 8:12")
        XCTAssertEqual(L10n.translate("Montez à %@ · %@", ["Châtelet", "8:12"], language: "it"), "Sali a Châtelet · 8:12")
        XCTAssertEqual(L10n.translate("Prenez %@ direction %@", ["el metro 9", "Mairie de Montreuil"], language: "es"),
                       "Toma el metro 9 dirección Mairie de Montreuil")
        XCTAssertEqual(L10n.translate("Vous êtes arrivé à %@. Bonne journée !", ["Châtelet"], language: "de"),
                       "Du bist in Châtelet angekommen. Schönen Tag noch!")
    }

    /// LigneCore parle la langue que l'app lui donne, quelle que soit celle du système (le Mac de la CI est en
    /// anglais) : le français tant que rien n'est dit, l'anglais pour toute variante d'anglais, de même pour
    /// l'espagnol, l'allemand et l'italien, le français pour une langue sans traduction.
    func testTextsFollowTheAppLanguage() {
        defer { L10n.use(language: "fr") }
        XCTAssertEqual(L10n.language, "fr")
        L10n.use(language: "en-GB")
        XCTAssertEqual(L10n.language, "en")
        XCTAssertEqual(tr("Montez à %@ · %@", "Châtelet", "8:12"), "Board at Châtelet · 8:12")
        L10n.use(language: "en_US")
        XCTAssertEqual(tr("Descendez à"), "Get off at")
        XCTAssertEqual(L10n.regionalIdentifier, "en-GB")
        L10n.use(language: "es-ES")
        XCTAssertEqual(L10n.language, "es")
        XCTAssertEqual(tr("Descendez à"), "Bájate en")
        L10n.use(language: "de")
        XCTAssertEqual(L10n.language, "de")
        XCTAssertEqual(L10n.regionalIdentifier, "de-DE")
        XCTAssertEqual(tr("Descendez à"), "Aussteigen in")
        L10n.use(language: "it_IT")
        XCTAssertEqual(L10n.language, "it")
        XCTAssertEqual(tr("Descendez à"), "Scendi a")
        L10n.use(language: "pt-BR")
        XCTAssertEqual(L10n.language, "fr")
        XCTAssertEqual(L10n.regionalIdentifier, "fr-FR")
        XCTAssertEqual(tr("Descendez à"), "Descendez à")
        L10n.use(language: "fr")
        XCTAssertEqual(tr("Montez à %@ · %@", "Châtelet", "8:12"), "Montez à Châtelet · 8:12")
    }

    /// Les textes qui restaient en français dans les autres langues : quai et voie (Siri, guidage), « Ma position »,
    /// « Direct », affluence, signalements, prix.
    func testRemainingTextsFollowTheAppLanguage() {
        defer { L10n.use(language: "fr") }
        let boarding = BoardingInfo(direction: "Pontoise", platform: "2", mode: .rer)
        XCTAssertEqual(boarding.title, "Voie 2")
        XCTAssertEqual(boarding.detail, "direction Pontoise")
        XCTAssertEqual(LigneFormat.transfers(0, hasTransit: true), "Direct")
        XCTAssertEqual(LigneFormat.fare(cents: 255), "2,55 €")

        L10n.use(language: "de")
        XCTAssertEqual(boarding.title, "Gleis 2")
        XCTAssertEqual(boarding.detail, "Richtung Pontoise")
        XCTAssertEqual(Place.currentLocation(Coordinate(latitude: 48.85, longitude: 2.35)).name, "Mein Standort")
        XCTAssertEqual(LigneFormat.transfers(0, hasTransit: true), "Direkt")
        XCTAssertEqual(CrowdLevel.standing.title, "Nur Stehplätze")
        XCTAssertEqual(LigneFormat.fare(cents: 255), "2,55 €")

        L10n.use(language: "en")
        XCTAssertEqual(boarding.title, "Track 2")
        XCTAssertEqual(Place.currentLocation(Coordinate(latitude: 48.85, longitude: 2.35)).name, "My location")
        XCTAssertEqual(LigneFormat.fare(cents: 255), "€2.55")

        L10n.use(language: "es")
        XCTAssertEqual(boarding.title, "Vía 2")
        XCTAssertEqual(LigneFormat.transfers(0, hasTransit: true), "Directo")

        L10n.use(language: "it")
        XCTAssertEqual(boarding.title, "Binario 2")
        XCTAssertEqual(CrowdLevel.standing.title, "In piedi")
    }

    /// Tout texte de LigneCore passé par tr() doit avoir sa traduction dans chaque langue (sinon il resterait en
    /// français).
    func testEveryTextIsTranslated() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LigneCore")
        let pattern = try NSRegularExpression(pattern: #"\btr\("((?:[^"\\]|\\.)*)""#)
        var keys: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                keys.append(text[range].replacingOccurrences(of: "\\\"", with: "\""))
            }
        }
        XCTAssertFalse(keys.isEmpty)
        for language in ["en", "es", "de", "it"] {
            let bundle = try XCTUnwrap(L10n.lproj(language), "\(language).lproj de LigneCore introuvable")
            let missing = keys.filter { bundle.localizedString(forKey: $0, value: "\u{0}", table: nil) == "\u{0}" }
            XCTAssertEqual(missing, [], "textes sans traduction (\(language))")
        }
    }

    /// Les annonces vocales dans la langue de l'app : l'heure dite à la française en français, « 13:11 » ailleurs
    /// (les voix anglaise, espagnole, allemande et italienne la lisent comme une heure).
    func testSpokenTimeFollowsTheAppLanguage() throws {
        defer { L10n.use(language: "fr") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NavitiaDate.timeZone
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 13, minute: 11)))
        L10n.use(language: "fr")
        XCTAssertEqual(VoiceScript.time(date), "13 h 11")
        for language in ["en", "es", "de", "it"] {
            L10n.use(language: language)
            XCTAssertEqual(VoiceScript.time(date), "13:11", language)
        }
    }
}

