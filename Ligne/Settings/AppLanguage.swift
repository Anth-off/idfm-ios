import Foundation
import LigneCore

/// La langue de l'app choisie dans Réglages. iOS l'applique au prochain lancement : c'est la clé AppleLanguages de
/// l'app, la même que le réglage « Langue » de l'app dans Réglages iOS. Le français fun (fr-AQ) ne se choisit qu'ici.
enum AppLanguage {
    static let key = "AppleLanguages"

    struct Choice: Identifiable {
        let id: String
        let name: String
    }

    /// Les langues proposées, chacune écrite dans sa propre langue.
    static let choices = [
        Choice(id: "fr", name: "Français"), Choice(id: L10n.funIdentifier, name: "Français fun"),
        Choice(id: "en", name: "English"), Choice(id: "es", name: "Español"), Choice(id: "de", name: "Deutsch"),
        Choice(id: "it", name: "Italiano"),
    ]

    /// La langue choisie pour l'app (dans l'app ou dans Réglages iOS) ; vide : comme l'iPhone.
    static var chosen: String {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let languages = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String],
                  let first = languages.first else { return "" }
            if L10n.isFunIdentifier(first) { return L10n.funIdentifier }
            let code = String(first.prefix { $0 != "-" && $0 != "_" }).lowercased()
            return choices.contains { $0.id == code } ? code : ""
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set([newValue], forKey: key)
            }
        }
    }

    /// La langue de l'app en ce moment : celle qu'iOS a choisie au lancement.
    static let current = Bundle.main.preferredLocalizations.first ?? "fr"

    /// La langue au prochain lancement, d'après le choix enregistré, sinon les langues de l'iPhone.
    static var next: String {
        let preferences = UserDefaults.standard.stringArray(forKey: key) ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: preferences).first ?? "fr"
    }

    /// Faut-il relancer l'app pour voir la langue choisie ?
    static var needsRestart: Bool { next != current }
}
