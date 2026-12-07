import Foundation

/// Le tracé exact d'un véhicule (la route d'un bus, la voie d'une rame) et son avancement le long de ce tracé,
/// envoyés par le serveur (champs `g`, `k` et `kt`) : la position suit chaque virage et chaque aiguillage, au lieu de
/// couper au plus court entre deux points pris toutes les 10 secondes. La vitesse varie en douceur entre les instants
/// donnés par le serveur (interpolation monotone : le véhicule ne recule jamais, et freine jusqu'à l'arrêt en
/// station).
public struct LivePath: Sendable {
    /// Les points du tracé.
    public let points: [Coordinate]
    /// La distance (m) du premier point à chacun.
    let cumulative: [Double]
    /// Les instants donnés par le serveur (secondes depuis 1970), croissants.
    let times: [Double]
    /// La distance parcourue le long du tracé (m) à chacun de ces instants, jamais décroissante.
    let distances: [Double]
    /// La vitesse (m/s) à chacun de ces instants, choisie pour que la distance ne décroisse jamais entre deux.
    let speeds: [Double]

    /// Au-delà du dernier instant, la trajectoire tient encore 2 minutes, ensuite elle est périmée.
    static let staleAfter: TimeInterval = 120

    public init?(vehicle: LiveVehicle) {
        guard let g = vehicle.g, let k = vehicle.k, let kt = vehicle.kt else { return nil }
        self.init(geometry: g, keys: k, keyTime: kt)
    }

    /// `geometry` : longitudes et latitudes en 1e-5 degré, chaque valeur relative à la précédente ; `keys` : paires
    /// [secondes depuis `keyTime`, fraction du tracé parcourue (0 à 1)].
    public init?(geometry: [Int], keys: [Double], keyTime: Int) {
        var points: [Coordinate] = []
        points.reserveCapacity(geometry.count / 2)
        var lon = 0
        var lat = 0
        var index = 0
        while index + 1 < geometry.count {
            lon += geometry[index]
            lat += geometry[index + 1]
            points.append(Coordinate(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5))
            index += 2
        }
        guard points.count >= 2, keys.count >= 4 else { return nil }
        var cumulative = [0.0]
        cumulative.reserveCapacity(points.count)
        for i in 1..<points.count {
            cumulative.append(cumulative[i - 1] + points[i - 1].distance(to: points[i]))
        }
        let total = cumulative[cumulative.count - 1]
        guard total.isFinite else { return nil }

        var times: [Double] = []
        var distances: [Double] = []
        index = 0
        while index + 1 < keys.count {
            let time: Double = Double(keyTime) + keys[index]
            let fraction: Double = min(1, max(0, keys[index + 1]))
            index += 2
            guard time.isFinite, fraction.isFinite else { continue }
            if let last = times.last, time <= last { continue }
            times.append(time)
            distances.append(max(distances.last ?? 0, fraction * total))
        }
        // Il faut au moins deux instants pour savoir comment il avance.
        guard times.count >= 2 else { return nil }
        self.points = points
        self.cumulative = cumulative
        self.times = times
        self.distances = distances
        self.speeds = Self.monotoneSpeeds(times: times, distances: distances)
    }

    private init(points: [Coordinate], cumulative: [Double], times: [Double], distances: [Double]) {
        self.points = points
        self.cumulative = cumulative
        self.times = times
        self.distances = distances
        speeds = Self.monotoneSpeeds(times: times, distances: distances)
    }

    /// Une nouvelle réponse met le véhicule à `time` derrière l'endroit où il était montré (`shown`), le plus souvent
    /// parce que son retard a grandi entre-temps : plutôt que de le faire reculer, la trajectoire le retient là, comme
    /// arrêté à un feu ou à quai, jusqu'à ce qu'elle l'y rejoigne, puis il la suit. nil quand rien ne change : pas
    /// derrière, `shown` loin du tracé (plus de 30 m), ou une vraie correction (plus de 1,5 km, ou plus de `maxWait`
    /// secondes d'attente).
    public func holding(_ shown: Coordinate, at time: TimeInterval, maxWait: TimeInterval = 150) -> LivePath? {
        guard let current = distance(at: time), let last = distances.last else { return nil }
        let along = PolylineMath.project(shown, onto: points, cumulative: cumulative)
        guard along > current + 2, along - current <= 1500, along <= last,
              let nearest = PolylineMath.point(on: points, cumulative: cumulative, at: along),
              nearest.distance(to: shown) <= 30,
              let reach = self.time(reaching: along), reach > time + 0.5, reach - time <= maxWait else { return nil }
        var heldTimes = [time, reach]
        var heldDistances = [along, along]
        for i in times.indices where times[i] > reach + 0.5 && distances[i] >= along {
            heldTimes.append(times[i])
            heldDistances.append(distances[i])
        }
        return LivePath(points: points, cumulative: cumulative, times: heldTimes, distances: heldDistances)
    }

    /// Le premier instant où le véhicule a parcouru `target` mètres ; nil s'il n'y arrive pas dans la trajectoire.
    func time(reaching target: Double) -> TimeInterval? {
        guard let i = distances.firstIndex(where: { $0 >= target }) else { return nil }
        if i == 0 { return times[0] }
        // La distance ne décroît jamais : une dichotomie entre les deux instants qui l'encadrent.
        var low = times[i - 1]
        var high = times[i]
        for _ in 0..<40 where high - low > 0.01 {
            let middle = (low + high) / 2
            if (distance(at: middle) ?? 0) >= target { high = middle } else { low = middle }
        }
        return high
    }

    /// La position à `time` (secondes depuis 1970) ; nil quand la trajectoire est périmée.
    public func position(at time: TimeInterval) -> Coordinate? {
        guard let distance = distance(at: time) else { return nil }
        return point(at: distance)
    }

    /// Le cap (degrés, 0 = nord) du tracé là où se trouve le véhicule, dans son sens de marche ; à l'arrêt aussi.
    public func heading(at time: TimeInterval) -> Double? {
        guard let distance = distance(at: time) else { return nil }
        return heading(atDistance: distance)
    }

    /// Le cap du tracé au point le plus proche de `coordinate`, dans le sens de marche ; nil à plus de `within` mètres
    /// du tracé.
    public func heading(near coordinate: Coordinate, within: Double = 60) -> Double? {
        let along = PolylineMath.project(coordinate, onto: points, cumulative: cumulative)
        guard point(at: along).distance(to: coordinate) <= within else { return nil }
        return heading(atDistance: along)
    }

    private func heading(atDistance distance: Double) -> Double? {
        var i = segmentIndex(at: distance)
        while i < points.count - 1 {
            let a = points[i]
            let b = points[i + 1]
            let dx: Double = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180)
            let dy: Double = b.latitude - a.latitude
            if abs(dx) + abs(dy) > 1e-7 {
                return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            }
            i += 1
        }
        return nil
    }

    /// Vrai quand le véhicule a encore du chemin à faire d'ici la fin de la trajectoire (à quai, il va repartir) ;
    /// faux au terminus, ou quand la trajectoire est périmée.
    public func moves(after time: TimeInterval) -> Bool {
        guard let distance = distance(at: time), let last = distances.last else { return false }
        return last - distance > 1
    }

    /// La distance parcourue le long du tracé à `time` ; nil quand la trajectoire est périmée.
    func distance(at time: TimeInterval) -> Double? {
        guard let lastTime = times.last, time <= lastTime + Self.staleAfter else { return nil }
        if time <= times[0] { return distances[0] }
        if time >= lastTime { return distances[distances.count - 1] }
        var low = 0
        var high = times.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if times[middle] <= time { low = middle } else { high = middle }
        }
        let h: Double = times[high] - times[low]
        let u: Double = (time - times[low]) / h
        let u2: Double = u * u
        let u3: Double = u2 * u
        let h00: Double = 2 * u3 - 3 * u2 + 1
        let h10: Double = u3 - 2 * u2 + u
        let h01: Double = 3 * u2 - 2 * u3
        let h11: Double = u3 - u2
        let start: Double = h00 * distances[low] + h10 * h * speeds[low]
        let end: Double = h01 * distances[high] + h11 * h * speeds[high]
        return min(distances[high], max(distances[low], start + end))
    }

    /// Le point du tracé à `distance` mètres du début.
    func point(at distance: Double) -> Coordinate {
        let i = segmentIndex(at: distance)
        guard i < points.count - 1 else { return points[points.count - 1] }
        let length: Double = cumulative[i + 1] - cumulative[i]
        let along: Double = distance - cumulative[i]
        let fraction: Double = length > 0 ? min(1, max(0, along / length)) : 0
        let a = points[i]
        let b = points[i + 1]
        return Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                          longitude: a.longitude + (b.longitude - a.longitude) * fraction)
    }

    /// Le segment du tracé qui contient `distance` (son premier point).
    private func segmentIndex(at distance: Double) -> Int {
        if distance <= 0 { return 0 }
        var low = 0
        var high = cumulative.count - 1
        if distance >= cumulative[high] { return max(0, high - 1) }
        while high - low > 1 {
            let middle = (low + high) / 2
            if cumulative[middle] <= distance { low = middle } else { high = middle }
        }
        return low
    }

    /// Vitesses de Fritsch et Carlson : la courbe passe par chaque instant donné, sans jamais revenir en arrière ni
    /// dépasser l'arrêt suivant ; nulles autour d'un arrêt (deux instants à la même distance).
    static func monotoneSpeeds(times: [Double], distances: [Double]) -> [Double] {
        let n = times.count
        guard n >= 2 else { return Array(repeating: 0, count: n) }
        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let rise: Double = distances[i + 1] - distances[i]
            let run: Double = times[i + 1] - times[i]
            slopes[i] = rise / run
        }
        var speeds = [Double](repeating: 0, count: n)
        speeds[0] = slopes[0]
        speeds[n - 1] = slopes[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                let before: Double = slopes[i - 1]
                let after: Double = slopes[i]
                speeds[i] = before * after > 0 ? (before + after) / 2 : 0
            }
        }
        for i in 0..<(n - 1) {
            if slopes[i] == 0 {
                speeds[i] = 0
                speeds[i + 1] = 0
                continue
            }
            let slope: Double = slopes[i]
            let alpha: Double = speeds[i] / slope
            let beta: Double = speeds[i + 1] / slope
            let norm: Double = alpha * alpha + beta * beta
            if norm > 9 {
                let tau: Double = 3 / norm.squareRoot()
                speeds[i] = tau * alpha * slope
                speeds[i + 1] = tau * beta * slope
            }
        }
        return speeds
    }
}
