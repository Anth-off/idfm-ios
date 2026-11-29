import AppIntents
import Foundation

/// Les validations du passe Navigo (portique, valideur) que l'automatisation « Transaction » de Raccourcis
/// transmet à Ligne. iOS ne montre pas les passages au portique aux apps ; mais Raccourcis peut, quand on
/// présente la carte Navigo du Wallet, lancer l'action « Validation au portique Navigo » de Ligne.
/// C'est un repère précis sous terre : on entre dans la station, ou on sort d'une gare de RER.
enum NavigoValidations {
    private static let key = "navigo.lastValidation"

    /// Dernière validation reçue.
    static var last: Date? { UserDefaults.standard.object(forKey: key) as? Date }

    static func record(_ date: Date) {
        UserDefaults.standard.set(date, forKey: key)
    }
}

/// L'action à mettre dans l'automatisation Raccourcis (Transaction › carte Navigo › Exécuter immédiatement).
struct NavigoValidationIntent: AppIntent {
    static var title: LocalizedStringResource = "Validation au portique Navigo"

    func perform() async throws -> some IntentResult {
        NavigoValidations.record(Date())
        return .result()
    }
}
