import Foundation

/// Reconstitue le tracé réel d'une section en transport à partir de la géométrie PRIM.
///
/// PRIM renvoie souvent, pour un RER, le tracé de toute la ligne en plusieurs morceaux,
/// dans le désordre et avec des trous (vu sur Auber → La Défense : 7 morceaux jusqu'à Nation).
/// On en fait un petit réseau de voies, puis on cherche, entre chaque paire d'arrêts desservis,
/// le plus court chemin le long des voies, comme un GPS routier. Le tracé suit ainsi la vraie voie,
/// même entre deux gares très éloignées (Juvisy → Paris le long de la Seine).
public enum PathCleaner {
    /// Écart au-delà duquel deux points consécutifs n'appartiennent pas au même morceau.
    static let pieceGap = 400.0
    /// Points de deux morceaux plus proches que ça : ils se touchent.
    static let snap = 40.0
    /// Pont entre les bouts de deux morceaux (trou dans les données), un peu pénalisé.
    static let bridge = 1500.0
    static let bridgePenalty = 1.5
    /// Un arrêt doit être à moins de ça de la voie pour s'y raccrocher.
    static let stopReach = 300.0

    public static func clean(path: [Coordinate], stops: [Coordinate]) -> [Coordinate] {
        guard stops.count >= 2 else { return path }
        guard path.count >= 2 else { return stops }

        let graph = TrackGraph(path)
        // Chaque arrêt est ramené sur la voie : PRIM place souvent le point d'une gare RER
        // au milieu du bâtiment, à côté des quais. Le tracé ne fait plus de crochet à chaque gare.
        let onTrack = stops.map { graph.project($0) ?? $0 }
        var result = [onTrack[0]]
        for k in 0..<(stops.count - 1) {
            if var segment = graph.route(from: stops[k], to: stops[k + 1]) {
                // Le sommet le plus proche de l'arrêt peut être juste derrière lui : pas de retour en arrière.
                if segment.count >= 2, onTrack[k].distance(to: segment[1]) < segment[0].distance(to: segment[1]) {
                    segment.removeFirst()
                }
                if segment.count >= 2,
                   onTrack[k + 1].distance(to: segment[segment.count - 2]) < segment[segment.count - 1].distance(to: segment[segment.count - 2]) {
                    segment.removeLast()
                }
                result += segment
            }
            result.append(onTrack[k + 1])
        }
        return deduplicated(result)
    }

    /// Le point de la voie le plus proche (à moins de `stopReach`), là où s'arrête vraiment la rame.
    public static func snap(_ stop: Coordinate, onto path: [Coordinate]) -> Coordinate {
        TrackGraph(path).project(stop) ?? stop
    }

    private static func deduplicated(_ points: [Coordinate]) -> [Coordinate] {
        var out: [Coordinate] = []
        for p in points where out.last.map({ $0.distance(to: p) > 1 }) ?? true {
            out.append(p)
        }
        return out
    }
}

/// Réseau de voies construit à partir des points du tracé.
private struct TrackGraph {
    let points: [Coordinate]
    private(set) var edges: [[(to: Int, cost: Double)]]

    init(_ points: [Coordinate]) {
        self.points = points
        let n = points.count
        edges = Array(repeating: [], count: n)

        // 1. Points consécutifs d'un même morceau.
        var ends: Set<Int> = [0, n - 1]
        for i in 0..<(n - 1) {
            let d = points[i].distance(to: points[i + 1])
            if d < PathCleaner.pieceGap {
                connect(i, i + 1, d)
            } else {
                ends.insert(i)
                ends.insert(i + 1)
            }
        }

        // 2. Morceaux qui se touchent (grille d'environ 50 m pour aller vite).
        var grid: [Cell: [Int]] = [:]
        for (i, p) in points.enumerated() { grid[Cell(p), default: []].append(i) }
        for (i, p) in points.enumerated() {
            let c = Cell(p)
            for dx in -1...1 {
                for dy in -1...1 {
                    for j in grid[Cell(x: c.x + dx, y: c.y + dy)] ?? [] where j > i + 1 {
                        let d = p.distance(to: points[j])
                        if d < PathCleaner.snap { connect(i, j, d) }
                    }
                }
            }
        }

        // 3. Ponts entre les bouts de morceaux proches (trous dans les données).
        let endList = ends.sorted()
        for x in endList.indices {
            for y in endList.indices where y > x {
                let i = endList[x], j = endList[y]
                let d = points[i].distance(to: points[j])
                if d < PathCleaner.bridge { connect(i, j, d * PathCleaner.bridgePenalty) }
            }
        }
    }

    private mutating func connect(_ i: Int, _ j: Int, _ cost: Double) {
        edges[i].append((j, cost))
        edges[j].append((i, cost))
    }

    /// Chemin le long des voies entre deux arrêts, ou nil (on tracera alors une ligne droite).
    func route(from a: Coordinate, to b: Coordinate) -> [Coordinate]? {
        guard let start = nearest(to: a), let end = nearest(to: b),
              start.1 <= PathCleaner.stopReach, end.1 <= PathCleaner.stopReach, start.0 != end.0,
              let found = shortestPath(from: start.0, to: end.0) else { return nil }
        // Un détour démesuré veut dire que les données ne relient pas vraiment ces arrêts.
        guard found.1 <= a.distance(to: b) * 3 + 1000 else { return nil }
        return found.0.map { points[$0] }
    }

    /// Projection sur le morceau de voie le plus proche (segments entre points voisins d'un même morceau).
    func project(_ p: Coordinate) -> Coordinate? {
        guard points.count >= 2 else { return nil }
        var best: (point: Coordinate, distance: Double)?
        for i in 0..<(points.count - 1) where points[i].distance(to: points[i + 1]) < PathCleaner.pieceGap {
            let segment = [points[i], points[i + 1]]
            let cum = PolylineMath.cumulative(segment)
            let along = PolylineMath.project(p, onto: segment, cumulative: cum)
            guard let q = PolylineMath.point(on: segment, cumulative: cum, at: along) else { continue }
            let d = p.distance(to: q)
            if best == nil || d < best!.distance { best = (q, d) }
        }
        guard let best, best.distance <= PathCleaner.stopReach else { return nil }
        return best.point
    }

    private func nearest(to p: Coordinate) -> (Int, Double)? {
        var best: (Int, Double)?
        for (i, q) in points.enumerated() {
            let d = p.distance(to: q)
            if best == nil || d < best!.1 { best = (i, d) }
        }
        return best
    }

    /// Dijkstra avec un petit tas binaire.
    private func shortestPath(from source: Int, to target: Int) -> ([Int], Double)? {
        var distance = [Double](repeating: .infinity, count: points.count)
        var previous = [Int](repeating: -1, count: points.count)
        var heap = MinHeap()
        distance[source] = 0
        heap.push(0, source)
        while let next = heap.pop() {
            let (d, u) = next
            if u == target { break }
            if d > distance[u] { continue }
            for edge in edges[u] {
                let nd = d + edge.cost
                if nd < distance[edge.to] {
                    distance[edge.to] = nd
                    previous[edge.to] = u
                    heap.push(nd, edge.to)
                }
            }
        }
        guard distance[target].isFinite else { return nil }
        var path = [target]
        while let last = path.last, last != source {
            path.append(previous[last])
        }
        return (path.reversed(), distance[target])
    }
}

/// Case d'environ 50 m de côté en Île-de-France.
private struct Cell: Hashable {
    let x: Int
    let y: Int

    init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    init(_ p: Coordinate) {
        x = Int((p.latitude * 2200).rounded(.down))
        y = Int((p.longitude * 1450).rounded(.down))
    }
}

private struct MinHeap {
    private var items: [(Double, Int)] = []

    mutating func push(_ priority: Double, _ value: Int) {
        items.append((priority, value))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard items[i].0 < items[parent].0 else { break }
            items.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var smallest = i
                if l < items.count && items[l].0 < items[smallest].0 { smallest = l }
                if r < items.count && items[r].0 < items[smallest].0 { smallest = r }
                if smallest == i { break }
                items.swapAt(i, smallest)
                i = smallest
            }
        }
        return top
    }
}
