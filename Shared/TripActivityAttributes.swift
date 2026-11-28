import ActivityKit
import Foundation

/// Données partagées entre l'app et l'extension pour la Live Activity du trajet.
/// L'app prépare tous les textes ; le widget ne fait que les afficher.
struct TripActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// "riding", "walking", "transfer", "waiting", "notStarted", "arrived"
        var phase: String
        var lineCode: String?
        var lineColorHex: String?
        var lineTextColorHex: String?
        /// Métro : pastille ronde ; RER, train, bus : carré arrondi.
        var lineIsRound: Bool
        /// "Descendez à", "Marchez jusqu'à", "Prochain départ"
        var caption: String
        /// "Havre-Caumartin"
        var headline: String
        /// "4" (arrêts) ou "5" (minutes)
        var bigValue: String
        /// "arrêts", "min"
        var bigUnit: String
        /// "Ensuite RER A · Auber"
        var next: String?
        var legStart: Date
        var legEnd: Date
        var arrival: Date
        /// Heure d'arrivée déjà formatée ("9:12"), juste même en démo accélérée.
        var arrivalText: String
    }

    var destinationName: String
}
