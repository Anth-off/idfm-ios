import Foundation

/// Nettoie le tracé d'une section en transport.
///
/// PRIM renvoie parfois, pour une section de RER, le tracé de toute la ligne, en morceaux
/// et dans le désordre (vu sur Auber → La Défense : le tracé va jusqu'à Nation).
/// On ne garde que les points proches de la suite des arrêts réellement desservis,
/// rangés dans le sens du trajet, du premier au dernier arrêt.
public enum PathCleaner {
    /// Distance maximale (en mètres) entre un point du tracé et la ligne qui relie les arrêts.
    static let corridor = 700.0
    /// Espacement minimal entre deux points gardés.
    static let spacing = 25.0

    public static func clean(path: [Coordinate], stops: [Coordinate]) -> [Coordinate] {
        guard stops.count >= 2 else { return path }
        guard path.count >= 2 else { return stops }

        let ref = stops[0].latitude
        func planar(_ c: Coordinate) -> (x: Double, y: Double) {
            (c.longitude * cos(ref * .pi / 180) * 111_320, c.latitude * 110_540)
        }
        let chain = stops.map(planar)
        var cumulative = [0.0]
        for i in 1..<chain.count {
            cumulative.append(cumulative[i - 1] + hypot(chain[i].x - chain[i - 1].x, chain[i].y - chain[i - 1].y))
        }
        guard let total = cumulative.last, total > 0 else { return stops }

        // Position de chaque point le long de la suite d'arrêts, et son écart latéral.
        var kept: [(along: Double, point: Coordinate)] = []
        for coordinate in path {
            let p = planar(coordinate)
            var best = (distance: Double.infinity, along: 0.0)
            for i in 0..<(chain.count - 1) {
                let a = chain[i], b = chain[i + 1]
                let dx = b.x - a.x, dy = b.y - a.y
                let length2 = dx * dx + dy * dy
                let t = length2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length2)) : 0
                let d = hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
                if d < best.distance {
                    best = (d, cumulative[i] + t * (cumulative[i + 1] - cumulative[i]))
                }
            }
            if best.distance <= corridor, best.along > 0, best.along < total {
                kept.append((best.along, coordinate))
            }
        }
        kept.sort { $0.along < $1.along }

        var result = [stops[0]]
        var lastAlong = 0.0
        for item in kept where item.along - lastAlong >= spacing && total - item.along >= spacing {
            result.append(item.point)
            lastAlong = item.along
        }
        result.append(stops[stops.count - 1])
        return result
    }
}
