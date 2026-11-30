import Foundation
import XCTest
@testable import LigneCore

/// Les textes de LigneCore en anglais : chaque texte affiché a sa traduction, les valeurs y sont bien placées.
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

    /// LigneCore parle la langue que l'app lui donne, quelle que soit celle du système (le Mac de la CI est en
    /// anglais) : le français tant que rien n'est dit, l'anglais pour toute variante d'anglais, le français pour une
    /// langue sans traduction.
    func testTextsFollowTheAppLanguage() {
        defer { L10n.use(language: "fr") }
        XCTAssertEqual(L10n.language, "fr")
        L10n.use(language: "en-GB")
        XCTAssertEqual(L10n.language, "en")
        XCTAssertEqual(tr("Montez à %@ · %@", "Châtelet", "8:12"), "Board at Châtelet · 8:12")
        L10n.use(language: "en_US")
        XCTAssertEqual(tr("Descendez à"), "Get off at")
        L10n.use(language: "de")
        XCTAssertEqual(L10n.language, "fr")
        XCTAssertEqual(tr("Descendez à"), "Descendez à")
        L10n.use(language: "fr")
        XCTAssertEqual(tr("Montez à %@ · %@", "Châtelet", "8:12"), "Montez à Châtelet · 8:12")
    }

    /// Tout texte de LigneCore passé par tr() doit avoir sa traduction anglaise (sinon il resterait en français).
    func testEveryTextHasAnEnglishTranslation() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LigneCore")
        let english = try XCTUnwrap(L10n.englishBundle, "en.lproj de LigneCore introuvable")
        let pattern = try NSRegularExpression(pattern: #"\btr\("((?:[^"\\]|\\.)*)""#)
        var missing: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let key = text[range].replacingOccurrences(of: "\\\"", with: "\"")
                if english.localizedString(forKey: key, value: "\u{0}", table: nil) == "\u{0}" { missing.append(key) }
            }
        }
        XCTAssertEqual(missing, [], "textes sans traduction anglaise")
    }
}

