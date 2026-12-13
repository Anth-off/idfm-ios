#if os(macOS)
import Foundation
import SwiftUI
import XCTest

/// Sonde provisoire (CI macOS) : une localisation « français fun » à part (fr-AQ, fr-ZZ…) n'est-elle choisie que quand
/// on la demande (AppleLanguages) ? Rien n'est vérifié ici : le résultat est écrit dans le journal.
final class SondeLangueTests: XCTestCase {
    func testSondeLangue() throws {
        let candidates = ["fr-AQ", "fr-ZZ", "fr-funny", "fr-x-fun", "fr_FR_FUN", "fr-150"]
        let base = ["Base", "fr", "en", "es", "de", "it"]
        let preferences: [[String]] = [["fr-FR"], ["fr"], ["fr-BE"], ["fr-CA"], ["fr-CH"], ["fr-LU"], ["en-FR", "fr-FR"],
                                       ["pt-PT", "fr-FR"], ["en-AU"], ["de-AT"], ["it-CH"], ["es-MX"], ["ar-FR", "fr-FR"]]
        for candidate in candidates {
            let available = base + [candidate]
            let asked = Bundle.preferredLocalizations(from: available, forPreferences: [candidate])
            let askedWithFR = Bundle.preferredLocalizations(from: available, forPreferences: [candidate, "fr-FR"])
            let others = preferences.map { "\($0.joined(separator: "+"))→\(Bundle.preferredLocalizations(from: available, forPreferences: $0).first ?? "-")" }
            let name = Locale(identifier: "fr_FR").localizedString(forIdentifier: candidate) ?? "nil"
            print("SONDE-LANGUE \(candidate) | demandé → \(asked) | demandé+fr → \(askedWithFR) | nom « \(name) » | \(others.joined(separator: " "))")
        }
        // Un vrai bundle : fr.lproj, en.lproj et fr-AQ.lproj ; la langue choisie par String(localized:locale:).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonde-\(UUID().uuidString).bundle")
        for (folder, value) in [("fr", "Salut"), ("fr-AQ", "Wesh"), ("fr-ZZ", "Yo"), ("en", "Hi")] {
            let lproj = dir.appendingPathComponent("\(folder).lproj")
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try "\"Salut\" = \"\(value)\";\n".write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(path: dir.path))
        print("SONDE-LANGUE bundle \(bundle.localizations.sorted()) préférée \(bundle.preferredLocalizations)")
        for id in ["fr-AQ", "fr-ZZ", "fr", "en"] {
            let viaLocale = String(localized: "Salut", bundle: bundle, locale: Locale(identifier: id))
            let resource = LocalizedStringResource("Salut", locale: Locale(identifier: id), bundle: .atURL(dir))
            print("SONDE-LANGUE \(id) : String(localized:locale:) → \(viaLocale) | LocalizedStringResource → \(String(localized: resource))")
        }
    }

    /// Text de SwiftUI suit-il la langue de l'environnement (.environment(\.locale)) pour choisir sa traduction ?
    /// On compare l'image rendue à celles des textes bruts « Wesh » (fr-AQ), « Yo » (fr-ZZ) et « Salut » (fr).
    @MainActor func testSondeTextEnvironnement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonde-\(UUID().uuidString).bundle")
        for (folder, value) in [("fr", "Salut"), ("fr-AQ", "Wesh"), ("fr-ZZ", "Yo"), ("en", "Hi")] {
            let lproj = dir.appendingPathComponent("\(folder).lproj")
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try "\"Salut\" = \"\(value)\";\n".write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(path: dir.path))
        func pixels<V: View>(_ view: V) -> Data? {
            let renderer = ImageRenderer(content: view.frame(width: 120, height: 30).background(Color.white))
            renderer.scale = 1
            guard let image = renderer.cgImage, let data = image.dataProvider?.data else { return nil }
            return data as Data
        }
        let raw = ["Salut", "Wesh", "Yo", "Hi"].map { ($0, pixels(Text(verbatim: $0))) }
        for id in ["fr-AQ", "fr-ZZ", "fr", "en", "fr-FR"] {
            let shown = pixels(Text("Salut", bundle: bundle).environment(\.locale, Locale(identifier: id)))
            let match = raw.first { $0.1 != nil && $0.1 == shown }?.0 ?? "aucun"
            print("SONDE-LANGUE Text + environnement \(id) → \(match)")
        }
    }
}
#endif
