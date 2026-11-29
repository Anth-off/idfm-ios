import AppIntents
import CoreLocation
import Foundation
import LigneCore

/// Les validations du passe Navigo (portique, valideur) que l'automatisation « Transaction » de Raccourcis
/// transmet à Ligne. iOS ne montre pas les passages au portique aux apps ; mais Raccourcis peut, quand on
/// présente la carte Navigo du Wallet, lancer l'action « Validation au portique Navigo » de Ligne.
/// C'est un repère précis sous terre (on entre dans la station, on sort d'une gare de RER), et la base de
/// l'historique des trajets et des dépenses.
enum NavigoValidations {
    private static let key = "navigo.lastValidation"

    /// Dernière validation reçue.
    static var last: Date? { UserDefaults.standard.object(forKey: key) as? Date }

    static func record(_ date: Date) {
        UserDefaults.standard.set(date, forKey: key)
    }
}

/// L'action à mettre dans l'automatisation Raccourcis (Transaction › carte Navigo › Exécuter immédiatement).
/// « Commerçant » et « Montant » de la transaction peuvent lui être passés, s'ils sont fournis.
struct NavigoValidationIntent: AppIntent {
    static var title: LocalizedStringResource = "Validation au portique Navigo"

    @Parameter(title: "Commerçant")
    var merchant: String?

    @Parameter(title: "Montant")
    var amount: Double?

    func perform() async throws -> some IntentResult {
        let now = Date()
        NavigoValidations.record(now)
        // La dernière position connue (souvent l'entrée de la station, sous terre) situe la validation.
        var coordinate: Coordinate?
        var accuracy: Double?
        if let location = CLLocationManager().location, location.horizontalAccuracy >= 0,
           now.timeIntervalSince(location.timestamp) < 900 {
            coordinate = Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            accuracy = location.horizontalAccuracy
        }
        let validation = NavigoValidation(date: now, coordinate: coordinate, accuracy: accuracy,
                                          merchant: merchant, amount: amount)
        await MainActor.run { TripHistory.shared.add(validation) }
        return .result()
    }
}
