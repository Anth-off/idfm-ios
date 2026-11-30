import Foundation

/// Combien de temps un guidage garde la localisation : jamais au-delà du trajet réellement suivi.
///
/// Un trajet que personne ne suit (resté chez soi, changé d'avis, guidage oublié) se décalait sans fin
/// sur le train suivant à chaque « train raté » : le guidage ne finissait jamais, et la localisation
/// restait active en arrière-plan (flèche bleue). Lancé longtemps à l'avance, il l'allumait aussi trop tôt.
public enum GuidanceLifetime {
    /// La localisation et les capteurs démarrent au plus tôt 20 minutes avant le départ.
    public static let sensorsLead: TimeInterval = 20 * 60
    /// Trains ratés d'affilée sans montée constatée : au troisième, le trajet n'est plus suivi.
    public static let maxMissedInARow = 3
    /// Hors d'une rame : une heure après l'arrivée attendue au dernier signe de suivi.
    public static let graceAfterArrival: TimeInterval = 60 * 60
    /// Et jamais plus de 3 heures après, même « dans une rame ».
    public static let hardLimitAfterArrival: TimeInterval = 3 * 60 * 60

    /// Faut-il déjà suivre la position (et les capteurs) pour ce départ ?
    public static func sensorsNeeded(now: Date, departure: Date) -> Bool {
        departure.timeIntervalSince(now) <= sensorsLead
    }

    public enum Verdict: Equatable, Sendable {
        case keep
        /// Trains ratés à répétition sans jamais monter : le voyageur ne suit pas ce trajet.
        case notFollowed
        /// Bien après l'arrivée attendue.
        case expired
    }

    /// - Parameters:
    ///   - expectedArrival: l'arrivée prévue au dernier signe que le voyageur suit le trajet
    ///     (début du guidage, montée constatée, itinéraire choisi par lui).
    ///   - isRiding: le trajet le place dans une rame en ce moment.
    ///   - missedInARow: trains ratés (GPS loin du quai) depuis ce dernier signe.
    public static func verdict(now: Date, expectedArrival: Date, isRiding: Bool, missedInARow: Int) -> Verdict {
        if missedInARow >= maxMissedInARow { return .notFollowed }
        let late = now.timeIntervalSince(expectedArrival)
        if late > hardLimitAfterArrival || (!isRiding && late > graceAfterArrival) { return .expired }
        return .keep
    }
}
