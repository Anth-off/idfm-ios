import Foundation

/// En correspondance (ou en attente d'après l'horaire) sans être encore au quai : ce que dit la carte du haut.
/// Où aller (la ligne et sa voie), en combien de minutes à pied, avec quelle marge sur le départ.
///
/// Le nom de la gare n'y figure plus : c'est souvent celui de l'arrêt où l'on est déjà. Le 11/12, descendu du bus
/// devant la gare, on lisait « Prochain départ depuis » et le nom de cette gare : on ne savait ni où l'on était, ni
/// où aller.
public struct TransferGuide: Equatable, Sendable {
    public enum Urgency: Equatable, Sendable {
        /// Au moins une minute d'avance en marchant normalement.
        case relaxed
        /// Ça se joue à la minute.
        case hurry
        /// Le train part avant qu'on arrive au quai.
        case compromised
    }

    /// « À pied jusqu'au quai », « À pied jusqu'à l'arrêt ».
    public var caption: String
    /// « RER B · voie 2 », « Bus 91-03 ».
    public var headline: String
    public var line: LineInfo
    public var walkMinutes: Int
    /// « Départ 19:17 · 7 min d'avance ».
    public var departure: String
    public var urgency: Urgency

    /// Marche à 1,25 m/s sur un chemin 20 % plus long qu'à vol d'oiseau.
    public static func walkSeconds(toEdge meters: Double) -> TimeInterval { max(0, meters) * 1.2 / 1.25 }

    /// `distanceToQuay` : distance (GPS) jusqu'au bord du quai, nil sans GPS. `atQuay` : on y est déjà (on attend,
    /// la carte habituelle le dit). Hors correspondance, ou en attente sans GPS : nil.
    public static func make(progress p: TripProgress, distanceToQuay: Double?, atQuay: Bool, platform: String?, now: Date) -> TransferGuide? {
        guard !atQuay, let next = p.nextTransitLeg, let line = next.line, next.departure > now.addingTimeInterval(-60) else { return nil }
        switch p.phase {
        case .transfer: break
        // L'horaire dit « sur le quai » mais le GPS nous en voit loin : on marche encore.
        case .waiting where distanceToQuay != nil: break
        default: return nil
        }
        let walk = distanceToQuay.map(walkSeconds) ?? max(0, p.legEnd.timeIntervalSince(now))
        let minutes = max(1, Int((walk / 60).rounded(.up)))
        let caption = line.mode.sharesTheRoad ? tr("À pied jusqu'à l'arrêt") : tr("À pied jusqu'au quai")
        let headline = platform.flatMap { $0.isEmpty ? nil : tr("%@ · voie %@", line.displayName, $0) } ?? line.displayName
        let time = LigneFormat.time(next.departure)
        let margin = next.departure.timeIntervalSince(now) - walk
        let urgency: Urgency
        let departure: String
        if margin >= 60 {
            urgency = .relaxed
            departure = tr("Départ %@ · %@ min d'avance", time, LigneFormat.minutes(margin))
        } else if margin >= -60 {
            urgency = .hurry
            departure = tr("Départ %@ · pressez le pas", time)
        } else {
            urgency = .compromised
            departure = tr("Départ %@ · correspondance compromise", time)
        }
        return TransferGuide(caption: caption, headline: headline, line: line, walkMinutes: minutes,
                             departure: departure, urgency: urgency)
    }
}
