import Foundation

/// En marchant vers la ligne à prendre, pas encore au quai : ce que dit la carte du haut. Où aller, en combien de
/// minutes à pied, quelle ligne, à quelle heure, avec quelle marge.
///
/// En correspondance, la carte nomme la ligne et sa voie, pas la gare : c'est souvent celle de l'arrêt où l'on est
/// déjà. Le 11/12, descendu du bus devant la gare, on lisait « Prochain départ depuis » et le nom de cette gare : on ne
/// savait ni où l'on était, ni où aller.
///
/// Vers la première ligne (en marchant, ou en attendant l'heure de partir), elle nomme l'arrêt ou la gare à rejoindre,
/// et l'heure de passage de la ligne. Le 12/12, à 300 m de l'arrêt, on lisait « 0 min · Départ dans » et le nom de
/// l'arrêt : on croyait le bus parti, alors qu'il fallait se mettre en route.
public struct TransferGuide: Equatable, Sendable {
    public enum Urgency: Equatable, Sendable {
        /// Au moins une minute d'avance en marchant normalement.
        case relaxed
        /// Ça se joue à la minute.
        case hurry
        /// Le train part avant qu'on arrive au quai.
        case compromised
    }

    /// « À pied jusqu'au quai », « À pied jusqu'à l'arrêt », « Partez dans ».
    public var caption: String
    /// En correspondance : « RER B · voie 2 », « Bus 91-03 ». Vers la première ligne : l'arrêt ou la gare à rejoindre.
    public var headline: String
    public var line: LineInfo
    /// Le grand nombre de la carte : les minutes de marche ; avant l'heure de partir, les minutes qui restent.
    public var minutes: Int
    public var walkMinutes: Int
    /// « Départ 19:17 · 7 min d'avance », « Bus 27 à 18:05 · pressez le pas », « 5 min à pied · Bus 27 à 18:05 ».
    public var departure: String
    public var urgency: Urgency
    /// Pas encore l'heure de partir : la carte dit « Partez dans », le temps de marche passe en dessous.
    public var isCountdown = false

    /// Marche à 1,25 m/s sur un chemin 20 % plus long qu'à vol d'oiseau.
    public static func walkSeconds(toEdge meters: Double) -> TimeInterval { max(0, meters) * 1.2 / 1.25 }

    /// Plus d'une minute avant l'heure de partir : « Partez dans » ; ensuite, la marche.
    public static let countdownThreshold: TimeInterval = 60

    /// `distanceToQuay` : distance (GPS) jusqu'au bord du quai, nil sans GPS. `atQuay` : on y est déjà (on attend,
    /// la carte habituelle le dit). Ni en marche vers une ligne, ni avant le départ : nil.
    public static func make(progress p: TripProgress, distanceToQuay: Double?, atQuay: Bool, platform: String?, now: Date) -> TransferGuide? {
        guard !atQuay, let next = p.nextTransitLeg, let line = next.line, next.departure > now.addingTimeInterval(-60) else { return nil }
        let approach: Bool
        switch p.phase {
        case .transfer: approach = false
        // L'horaire dit « sur le quai » mais le GPS nous en voit loin : on marche encore.
        case .waiting where distanceToQuay != nil: approach = !p.afterTransit
        case .walking: approach = true
        // Sans GPS, un trajet qui commence par la ligne elle-même : la carte « Départ dans » dit déjà tout.
        case .notStarted where distanceToQuay != nil || p.leg?.kind == .walk: approach = true
        default: return nil
        }
        let walk: TimeInterval
        if let distanceToQuay {
            walk = walkSeconds(toEdge: distanceToQuay)
        } else if p.phase == .notStarted {
            walk = p.leg?.duration ?? 0
        } else {
            walk = max(0, p.legEnd.timeIntervalSince(now))
        }
        let walkMinutes = max(1, Int((walk / 60).rounded(.up)))
        let time = LigneFormat.time(next.departure)
        let margin = next.departure.timeIntervalSince(now) - walk
        let urgency: Urgency = margin >= 60 ? .relaxed : (margin >= -60 ? .hurry : .compromised)

        guard approach else {
            let caption = line.mode.sharesTheRoad ? tr("À pied jusqu'à l'arrêt") : tr("À pied jusqu'au quai")
            let headline = platform.flatMap { $0.isEmpty ? nil : tr("%@ · voie %@", line.displayName, $0) } ?? line.displayName
            let departure: String
            switch urgency {
            case .relaxed: departure = tr("Départ %@ · %@ min d'avance", time, LigneFormat.minutes(margin))
            case .hurry: departure = tr("Départ %@ · pressez le pas", time)
            case .compromised: departure = tr("Départ %@ · correspondance compromise", time)
            }
            return TransferGuide(caption: caption, headline: headline, line: line, minutes: walkMinutes, walkMinutes: walkMinutes,
                                 departure: departure, urgency: urgency)
        }

        let place = LigneFormat.shortName(next.boardingStop?.name ?? p.targetName)
        let headline = place.isEmpty ? line.displayName : place
        if p.phase == .notStarted {
            // L'heure de partir prévue, avancée si le GPS nous voit plus loin de l'arrêt que prévu.
            var leaveIn = p.legEnd.timeIntervalSince(now)
            if distanceToQuay != nil { leaveIn = min(leaveIn, margin) }
            if leaveIn > countdownThreshold {
                return TransferGuide(caption: tr("Partez dans"), headline: headline, line: line,
                                     minutes: max(1, Int(leaveIn / 60)), walkMinutes: walkMinutes,
                                     departure: tr("%@ min à pied · %@ à %@", walkMinutes, line.displayName, time),
                                     urgency: .relaxed, isCountdown: true)
            }
        }
        let caption: String
        switch line.mode {
        case .bus, .tram: caption = tr("À pied jusqu'à l'arrêt")
        case .rer, .train: caption = tr("À pied jusqu'à la gare")
        default: caption = tr("À pied jusqu'à la station")
        }
        let departure: String
        switch urgency {
        case .relaxed: departure = tr("%@ à %@ · %@ min d'avance", line.displayName, time, LigneFormat.minutes(margin))
        case .hurry: departure = tr("%@ à %@ · pressez le pas", line.displayName, time)
        case .compromised: departure = tr("%@ à %@ · vous risquez de le manquer", line.displayName, time)
        }
        return TransferGuide(caption: caption, headline: headline, line: line, minutes: walkMinutes, walkMinutes: walkMinutes,
                             departure: departure, urgency: urgency)
    }
}
