import Foundation
import XCTest
@testable import LigneCore

/// Le français fun : choisi seulement quand l'app le demande, des textes qui gardent leurs valeurs, et des annonces
/// vocales qui varient.
final class FunFrenchTests: XCTestCase {
    private static let spec = try! NSRegularExpression(pattern: "%(?:[0-9]+\\$)?[-+ #0]*[0-9]*(?:\\.[0-9]+)?(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaA%]")

    private func specifiers(_ text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return Self.spec.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// Chaque variante fun garde les valeurs de la clé (même type, même ordre) et ses espaces de début et de fin
    /// (« Ensuite : … » s'ajoute à une phrase) ; chaque clé est un vrai texte de LigneCore.
    func testEveryFunTextKeepsItsValues() throws {
        let english = try XCTUnwrap(L10n.lproj("en"))
        for (key, value) in FunFrench.texts {
            XCTAssertNotEqual(english.localizedString(forKey: key, value: "∅", table: nil), "∅", "clé inconnue : \(key)")
            for variant in value.components(separatedBy: FunFrench.separator) {
                XCTAssertFalse(variant.isEmpty, key)
                XCTAssertEqual(specifiers(variant), specifiers(key), "valeurs différentes : \(variant)")
                XCTAssertEqual(variant.hasPrefix(" "), key.hasPrefix(" "), "espace de début : \(variant)")
                XCTAssertEqual(variant.hasSuffix(" "), key.hasSuffix(" "), "espace de fin : \(variant)")
            }
        }
        XCTAssertGreaterThan(FunFrench.texts.count, 80)
    }

    func testFunFrenchOnlyWhenAsked() {
        defer { L10n.use(language: "fr") }
        for normal in ["fr", "fr-FR", "fr_FR", "fr-BE", "fr-CA", "en-GB", "de"] {
            L10n.use(language: normal)
            XCTAssertFalse(L10n.isFun, normal)
        }
        L10n.use(language: L10n.funIdentifier)
        XCTAssertTrue(L10n.isFun)
        // Le reste (heures, voix, dates, serveur) suit le français.
        XCTAssertEqual(L10n.language, "fr")
        XCTAssertEqual(L10n.regionalIdentifier, "fr-FR")
        XCTAssertEqual(tr("Descendez à %@ · %@", "Place du Marché", "2 arrêts"), "Descendez à Place du Marché · 2 arrêts", "sans texte fun : le français")
        XCTAssertEqual(tr("Bondé"), "Sardines")
        L10n.use(language: "fr_AQ")
        XCTAssertTrue(L10n.isFun)
        L10n.use(language: "fr-FR")
        XCTAssertEqual(tr("Bondé"), "Bondé")
    }

    /// À l'écran, toujours la première variante ; à voix haute, une tirée au sort (une autre d'un trajet à l'autre),
    /// valeurs bien placées.
    func testSpokenTextsVary() throws {
        let seed = L10n.spokenSeed
        defer { L10n.use(language: "fr"); L10n.spokenSeed = seed }
        L10n.use(language: L10n.funIdentifier)
        let key = "Prochain arrêt : %@. Préparez-vous à descendre."
        let variants = try XCTUnwrap(FunFrench.texts[key]).components(separatedBy: FunFrench.separator)
        XCTAssertGreaterThan(variants.count, 1)
        XCTAssertEqual(tr(key, "Place du Marché"), L10n.fill(variants[0], ["Place du Marché"]))
        var heard = Set<String>()
        for trip in 0..<60 {
            L10n.spokenSeed = UInt64(trip)
            heard.insert(trSpoken(key, "Place du Marché"))
        }
        XCTAssertGreaterThan(heard.count, 1)
        XCTAssertTrue(heard.allSatisfy { $0.contains("Place du Marché") })
        XCTAssertTrue(heard.isSubset(of: Set(variants.map { L10n.fill($0, ["Place du Marché"]) })))
    }

    /// Pendant un trajet (même graine), une phrase est toujours dite pareil : celle préparée en ligne au départ
    /// (voix naturelles) est bien celle qui sera dite. Une autre phrase peut tomber sur une autre variante.
    func testSpokenVariantIsStableDuringATrip() {
        let seed = L10n.spokenSeed
        defer { L10n.use(language: "fr"); L10n.spokenSeed = seed }
        L10n.use(language: L10n.funIdentifier)
        let key = "%@. Encore %@."
        var choices = Set<String>()
        for trip in 0..<20 {
            L10n.spokenSeed = UInt64(trip) &* 7919
            let first = trSpoken(key, "Nation", "2 arrêts")
            for _ in 0..<5 { XCTAssertEqual(trSpoken(key, "Nation", "2 arrêts"), first) }
            XCTAssertEqual(L10n.spokenVariant("Me revoilà !‖C'est parti, je cause."), L10n.spokenVariant("Me revoilà !‖C'est parti, je cause."))
            choices.insert(trSpoken(key, "Nation", "2 arrêts") + "|" + trSpoken(key, "Bastille", "3 arrêts"))
        }
        XCTAssertGreaterThan(choices.count, 1)
    }

    /// Les phrases de l'app dites à voix haute : une variante tirée au sort, entière.
    func testSpokenVariantOfAppText() {
        let seed = L10n.spokenSeed
        defer { L10n.spokenSeed = seed }
        XCTAssertEqual(L10n.spokenVariant("Annonces vocales activées."), "Annonces vocales activées.")
        var heard = Set<String>()
        for trip in 0..<60 {
            L10n.spokenSeed = UInt64(trip)
            heard.insert(L10n.spokenVariant("Me revoilà !‖C'est parti, je cause."))
        }
        XCTAssertEqual(heard, ["Me revoilà !", "C'est parti, je cause."])
        XCTAssertEqual(L10n.spokenVariants("Me revoilà !‖C'est parti, je cause."), ["Me revoilà !", "C'est parti, je cause."])
        XCTAssertEqual(L10n.spokenVariants("Annonces vocales activées."), ["Annonces vocales activées."])
    }

    /// Les SMS aux proches ne sont jamais en français fun : ils partent chez quelqu'un d'autre.
    func testMessagesToOthersAreNeverFun() throws {
        defer { L10n.use(language: "fr") }
        let journey = try XCTUnwrap(DemoService.decodeJourneys(Fixture.data("journeys")).first)
        let url = URL(string: "https://relais.example/s/abc")
        let updates: [FollowUpdate] = [.started, .later(previous: journey.arrival.addingTimeInterval(-420)),
                                       .earlier(previous: journey.arrival.addingTimeInterval(420)), .rerouted, .arrived]
        L10n.use(language: "fr")
        let plain = updates.map { FollowPolicy.message(for: $0, journey: journey, url: url, sender: "Léa") }
        let share = ShareText.message(journey: journey, url: url, sender: "Léa")
        L10n.use(language: L10n.funIdentifier)
        XCTAssertEqual(updates.map { FollowPolicy.message(for: $0, journey: journey, url: url, sender: "Léa") }, plain)
        XCTAssertEqual(ShareText.message(journey: journey, url: url, sender: "Léa"), share)
        XCTAssertNotEqual(tr("Votre trajet"), "Votre trajet", "le reste de l'écran, lui, est bien en français fun")
    }

    /// Les annonces du guidage passent par le français fun.
    func testVoiceAnnouncementsAreFun() {
        defer { L10n.use(language: "fr") }
        let stop = StopTime(id: "s", name: "Place du Marché", coordinate: nil, arrival: Date(), departure: Date())
        L10n.use(language: "fr")
        XCTAssertEqual(VoiceScript.nextIsAlighting(stop), "Prochain arrêt : Place du Marché. Préparez-vous à descendre.")
        L10n.use(language: L10n.funIdentifier)
        let fun = VoiceScript.nextIsAlighting(stop)
        XCTAssertNotEqual(fun, "Prochain arrêt : Place du Marché. Préparez-vous à descendre.")
        XCTAssertTrue(fun.hasPrefix("Prochain arrêt : Place du Marché."))
    }
}
