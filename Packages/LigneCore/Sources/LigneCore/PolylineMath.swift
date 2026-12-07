import Foundation

/// Calculs sur des tracés (listes de points) à l'échelle d'une ville :
/// une projection plane locale suffit largement en Île-de-France.
public enum PolylineMath {
    private static func planar(_ c: Coordinate, refLatitude: Double) -> (x: Double, y: Double) {
        (c.longitude * cos(refLatitude * .pi / 180) * 111_320, c.latitude * 110_540)
    }

    /// Distances cumulées (en mètres) depuis le premier point.
    public static func cumulative(_ points: [Coordinate]) -> [Double] {
        guard !points.isEmpty else { return [] }
        var result = [0.0]
        for i in 1..<points.count {
            result.append(result[i - 1] + points[i - 1].distance(to: points[i]))
        }
        return result
    }

    /// Distance le long du tracé du point le plus proche de `point`.
    public static func project(_ point: Coordinate, onto points: [Coordinate], cumulative cum: [Double]) -> Double {
        guard points.count >= 2 else { return 0 }
        let ref = points[0].latitude
        let p = planar(point, refLatitude: ref)
        var best = (distance: Double.infinity, along: 0.0)
        for i in 0..<(points.count - 1) {
            let a = planar(points[i], refLatitude: ref)
            let b = planar(points[i + 1], refLatitude: ref)
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            var t = lengthSquared > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared : 0
            t = min(1, max(0, t))
            let qx = a.x + t * dx, qy = a.y + t * dy
            let d = (p.x - qx) * (p.x - qx) + (p.y - qy) * (p.y - qy)
            if d < best.distance {
                best = (d, cum[i] + t * (cum[i + 1] - cum[i]))
            }
        }
        return best.along
    }

    /// Point situé à `distance` mètres du début du tracé.
    public static func point(on points: [Coordinate], cumulative cum: [Double], at distance: Double) -> Coordinate? {
        guard let first = points.first else { return nil }
        guard points.count >= 2, let total = cum.last, total > 0 else { return first }
        let d = min(total, max(0, distance))
        var i = 0
        while i < points.count - 2 && cum[i + 1] < d { i += 1 }
        let span = cum[i + 1] - cum[i]
        let t = span > 0 ? (d - cum[i]) / span : 0
        return Coordinate(
            latitude: points[i].latitude + (points[i + 1].latitude - points[i].latitude) * t,
            longitude: points[i].longitude + (points[i + 1].longitude - points[i].longitude) * t
        )
    }

    /// Position entre deux arrêts, en suivant le tracé réel de la ligne quand il existe.
    public static func interpolate(path: [Coordinate], from a: Coordinate?, to b: Coordinate?, fraction: Double) -> Coordinate? {
        let f = min(1, max(0, fraction))
        if path.count >= 2, let a, let b {
            let cum = cumulative(path)
            let da = project(a, onto: path, cumulative: cum)
            let db = project(b, onto: path, cumulative: cum)
            return point(on: path, cumulative: cum, at: da + (db - da) * f)
        }
        guard let a else { return b }
        guard let b else { return a }
        return Coordinate(
            latitude: a.latitude + (b.latitude - a.latitude) * f,
            longitude: a.longitude + (b.longitude - a.longitude) * f
        )
    }

    /// Sens du tracé là où se trouve `position` : deux points du tracé encadrant la position, distants
    /// de `span` mètres (pour orienter la rame à l'écran). Nil sur un tracé trop court.
    public static func direction(at position: Coordinate, on path: [Coordinate], span: Double = 40) -> (from: Coordinate, to: Coordinate)? {
        guard path.count >= 2 else { return nil }
        let cum = cumulative(path)
        guard let total = cum.last, total >= 2 else { return nil }
        let along = project(position, onto: path, cumulative: cum)
        let start = max(0, min(total - span, along - span / 2))
        let end = min(total, start + span)
        guard end - start >= 1,
              let a = point(on: path, cumulative: cum, at: start),
              let b = point(on: path, cumulative: cum, at: end) else { return nil }
        return (a, b)
    }

    /// Distance (en mètres) entre un point et le tracé.
    public static func distance(from point: Coordinate, to path: [Coordinate]) -> Double {
        guard path.count >= 2 else { return path.first.map { point.distance(to: $0) } ?? .infinity }
        let cum = cumulative(path)
        let along = project(point, onto: path, cumulative: cum)
        guard let nearest = self.point(on: path, cumulative: cum, at: along) else { return .infinity }
        return point.distance(to: nearest)
    }

    /// Portion du tracé entre deux distances depuis le début (ex. : la longueur d'un quai).
    public static func slice(_ path: [Coordinate], from start: Double, to end: Double) -> [Coordinate] {
        guard path.count >= 2 else { return path }
        let cum = cumulative(path)
        let a = max(0, min(start, end)), b = min(cum.last ?? 0, max(start, end))
        guard b > a, let first = point(on: path, cumulative: cum, at: a), let last = point(on: path, cumulative: cum, at: b) else { return [] }
        let middle = zip(path, cum).filter { $0.1 > a && $0.1 < b }.map { $0.0 }
        return [first] + middle + [last]
    }

    /// Le quai autour d'un arrêt, le long de la voie : `length` mètres centrés sur la projection de l'arrêt.
    /// Le tracé d'une section commence à son premier arrêt : on le prolonge alors en ligne droite
    /// vers l'arrière (les voies sont droites le long d'un quai), sinon le quai ne s'étendrait que d'un côté.
    public static func platform(around stop: Coordinate, on path: [Coordinate], length: Double) -> [Coordinate] {
        guard path.count >= 2, length > 0 else { return [] }
        let cum = cumulative(path)
        guard let total = cum.last, total > 1 else { return [] }
        let center = project(stop, onto: path, cumulative: cum)
        let half = length / 2
        var extended = path
        var offset = 0.0
        if center - half < 0, let a = point(on: path, cumulative: cum, at: 0),
           let b = point(on: path, cumulative: cum, at: min(total, 80)), a.distance(to: b) > 1 {
            offset = half - center + 1
            extended.insert(extrapolate(from: b, through: a, by: offset), at: 0)
        }
        if center + half > total, let a = point(on: path, cumulative: cum, at: total),
           let b = point(on: path, cumulative: cum, at: max(0, total - 80)), a.distance(to: b) > 1 {
            extended.append(extrapolate(from: b, through: a, by: center + half - total + 1))
        }
        return slice(extended, from: offset + center - half, to: offset + center + half)
    }

    /// Point à `distance` mètres au-delà de `b`, dans le prolongement de `a` → `b`.
    static func extrapolate(from a: Coordinate, through b: Coordinate, by distance: Double) -> Coordinate {
        let d = a.distance(to: b)
        guard d > 0 else { return b }
        let f = distance / d
        return Coordinate(latitude: b.latitude + (b.latitude - a.latitude) * f,
                          longitude: b.longitude + (b.longitude - a.longitude) * f)
    }

    /// Point situé à une fraction de la longueur totale du tracé.
    public static func point(on path: [Coordinate], fraction: Double) -> Coordinate? {
        let cum = cumulative(path)
        return point(on: path, cumulative: cum, at: (cum.last ?? 0) * min(1, max(0, fraction)))
    }

    // MARK: Tracé grossier

    /// Un segment de tracé plus long que ça, sans aucun point entre ses deux bouts, n'est pas la voie : c'est une
    /// ligne droite tirée d'une gare desservie à la suivante, faute de vraie géométrie (RER et trains SNCF chez PRIM).
    public static let coarseSegment = 1000.0

    /// Longueur du segment du tracé où tombe la distance `along` (le plus long des deux sur un sommet).
    public static func segmentLength(at along: Double, cumulative cum: [Double]) -> Double {
        guard cum.count >= 2 else { return 0 }
        var longest = 0.0
        for i in 0..<(cum.count - 1) where cum[i] - 1 <= along && along <= cum[i + 1] + 1 {
            longest = max(longest, cum[i + 1] - cum[i])
        }
        return longest
    }

    /// Où tombe une position par rapport à un tracé : `along`, sa projection (m depuis le début) ; `offset`, l'écart
    /// au tracé ; `coarse`, vrai si la projection tombe sur une ligne droite tirée entre deux gares lointaines.
    public struct TrackFit: Equatable, Sendable {
        public let along: Double
        public let offset: Double
        public let segmentLength: Double
        public var coarse: Bool { segmentLength >= PolylineMath.coarseSegment }

        /// L'écart toléré pour croire la position sur la voie : `tolerance` sur un vrai tracé ; sur une ligne droite
        /// tirée faute de géométrie, la vraie voie s'en écarte jusqu'au quart de sa longueur (RER C entre Bibliothèque
        /// François-Mitterrand et Juvisy : 15 km tout droit, la voie longe la Seine jusqu'à 2,8 km plus à l'est).
        public func allowance(_ tolerance: Double) -> Double {
            coarse ? max(tolerance, min(5000, segmentLength * 0.25)) : tolerance
        }

        /// La position est sur la voie, à `tolerance` près (élargie sur une ligne droite tirée faute de géométrie).
        public func fits(_ tolerance: Double) -> Bool { offset <= allowance(tolerance) }
    }

    /// Projection d'une position sur un tracé (au moins deux points), avec ce qu'il faut pour juger si elle y est.
    public static func fit(_ position: Coordinate, onto track: [Coordinate], cumulative cum: [Double]) -> TrackFit? {
        guard track.count >= 2, cum.count == track.count else { return nil }
        let along = project(position, onto: track, cumulative: cum)
        guard let nearest = point(on: track, cumulative: cum, at: along) else { return nil }
        return TrackFit(along: along, offset: position.distance(to: nearest), segmentLength: segmentLength(at: along, cumulative: cum))
    }
}

// MARK: - Préchargement de la carte

/// Sous terre, le réseau mobile est lent ou absent : là où va la rame, la carte resterait grise
/// (fonds de carte pas encore chargés). Ces points, le long des lignes probablement souterraines
/// du trajet, sont ceux où faire charger la carte au départ, tant que le réseau est bon.
public enum MapPrefetch {
    /// Tous les `spacing` mètres le long du métro, du RER et du train dans Paris, et des navettes
    /// (CDGVAL, Orlyval, en partie en tunnel) ; au plus `limit` points, répartis sur tout le trajet.
    public static func points(for journey: Journey, spacing: Double = 400, limit: Int = 40) -> [Coordinate] {
        var points: [Coordinate] = []
        for leg in journey.legs where leg.kind == .transit {
            guard let mode = leg.line?.mode, mode != .bus, mode != .tram, mode != .cable else { continue }
            let path = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
            guard path.count >= 2 else { continue }
            let cum = PolylineMath.cumulative(path)
            let length = cum.last ?? 0
            var distance = 0.0
            while true {
                if let point = PolylineMath.point(on: path, cumulative: cum, at: distance),
                   mode == .other || Underground.isLikely(mode: mode, at: point) {
                    points.append(point)
                }
                if distance >= length { break }
                distance = min(distance + spacing, length)
            }
        }
        guard points.count > limit, limit > 0 else { return points }
        let step = Double(points.count) / Double(limit)
        return (0..<limit).map { points[Int(Double($0) * step)] }
    }
}
