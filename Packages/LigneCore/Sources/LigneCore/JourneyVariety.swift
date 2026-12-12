import Foundation

/// Plus de solutions qu'une seule recherche PRIM : la recherche normale, puis la même sans la ligne principale de la
/// meilleure solution (d'autres lignes, d'autres arrêts), fusionnées sans doublon.
public enum JourneyVariety {
    /// Les lignes à écarter tour à tour pour faire apparaître d'autres itinéraires : celle où l'on passe le plus de temps
    /// dans la meilleure solution (la plus tôt arrivée), puis la première prise si elle est différente. Deux au plus.
    public static func linesToAvoid(in journeys: [Journey], alreadyAvoided: [String]) -> [String] {
        guard let best = journeys.filter({ !$0.transitLegs.isEmpty }).min(by: { $0.arrival < $1.arrival }) else { return [] }
        let transit = best.transitLegs.filter { $0.line?.id != nil }
        let longest = transit.max { $0.duration < $1.duration }?.line?.id
        let first = transit.first?.line?.id
        var lines: [String] = []
        for id in [longest, first].compactMap({ $0 }) where !lines.contains(id) && !alreadyAvoided.contains(id) {
            lines.append(id)
        }
        return lines
    }

    /// Fusion sans doublon (mêmes lignes depuis les mêmes arrêts, départs et arrivée à moins d'une minute) : la première
    /// vue reste, dans l'ordre des recherches. Identifiants rendus uniques (PRIM numérote chaque réponse depuis 0).
    public static func merge(_ groups: [[Journey]], limit: Int = 16) -> [Journey] {
        var kept: [Journey] = []
        for (g, group) in groups.enumerated() {
            for journey in group where kept.count < limit {
                let duplicate = kept.contains {
                    $0.isSameRoute(as: journey, tolerance: 59) && abs($0.arrival.timeIntervalSince(journey.arrival)) < 60
                }
                guard !duplicate else { continue }
                var copy = journey
                if kept.contains(where: { $0.id == copy.id }) { copy.id += "-\(g)" }
                kept.append(copy)
            }
        }
        return kept
    }
}
