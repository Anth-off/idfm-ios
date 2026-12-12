import Foundation

/// Une solution qui arrive plus tôt que le trajet suivi, pendant une longue attente (bus suivant dans 30 min, rame prise
/// plus tôt que prévu) : un autre bus ou une autre ligne, souvent d'un arrêt voisin, qui va au même endroit.
///
/// Arrivé à la gare routière bien avant son bus, le voyageur attendait, alors qu'un autre bus partait peu après d'un
/// arrêt voisin, à quelques minutes à pied, et arrivait plus tôt.
public enum EarlierOption {
    /// L'attente avant la prochaine ligne à prendre, à partir de laquelle on cherche mieux.
    public static let longWait: TimeInterval = 10 * 60
    /// Le gain minimal pour proposer de changer.
    public static let minGain: TimeInterval = 3 * 60

    /// La prochaine ligne à prendre et l'attente avant elle : de la fin de la marche (ou de la ligne) qui la précède à
    /// son départ. `riding` : la section où l'on est, la suivante compte ; sinon la première ligne pas encore partie.
    public static func nextWait(in journey: Journey, now: Date, riding: Int?) -> (legIndex: Int, wait: TimeInterval)? {
        let start = riding.map { $0 + 1 } ?? 0
        guard start < journey.legs.count,
              let index = journey.legs.indices.first(where: { $0 >= start && journey.legs[$0].kind == .transit
                  && (riding != nil || journey.legs[$0].departure > now) }) else { return nil }
        let ready = journey.readyTime(forLeg: index, now: now)
        return (index, journey.legs[index].departure.timeIntervalSince(ready))
    }

    /// La meilleure des solutions trouvées (recherche faite pour partir à `from`) : elle arrive nettement plus tôt que le
    /// trajet suivi, et sa première ligne n'est pas déjà partie. La plus rapide, puis celle qui change le moins ; nil sinon.
    public static func pick(_ options: [Journey], current: Journey, from: Date) -> Journey? {
        options
            .filter { $0.arrival <= current.arrival.addingTimeInterval(-minGain) && !$0.transitLegs.isEmpty }
            .filter { ($0.transitLegs.first?.departure ?? $0.departure) >= from.addingTimeInterval(-30) }
            .min { a, b in
                if abs(a.arrival.timeIntervalSince(b.arrival)) >= 60 { return a.arrival < b.arrival }
                return a.transitLegs.count < b.transitLegs.count
            }
    }

    /// « Plus tôt : Bus 27 à 18:05 depuis Gare Routière, arrivée à 18:31 au lieu de 18:42 »
    public static func reason(for option: Journey, current: Journey) -> String {
        guard let first = option.transitLegs.first, let line = first.line else {
            return tr("Arrivée possible à %@ au lieu de %@", LigneFormat.time(option.arrival), LigneFormat.time(current.arrival))
        }
        let stop = first.boardingStop.map { LigneFormat.shortName($0.name) } ?? ""
        return tr("Plus tôt : %@ à %@ depuis %@, arrivée à %@ au lieu de %@", line.displayName, LigneFormat.time(first.departure),
                  stop, LigneFormat.time(option.arrival), LigneFormat.time(current.arrival))
    }
}
