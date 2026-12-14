package com.anthoff.ligne.core

/**
 * Reconstitue le tracé réel d'une section en transport à partir de la géométrie PRIM.
 *
 * PRIM renvoie souvent, pour un RER, le tracé de toute la ligne en plusieurs morceaux, dans le désordre et avec des
 * trous. On en fait un petit réseau de voies, puis on cherche, entre chaque paire d'arrêts desservis, le plus court
 * chemin le long des voies, comme un GPS routier.
 */
object PathCleaner {
    /** Écart au-delà duquel deux points consécutifs n'appartiennent pas au même morceau. */
    const val pieceGap = 400.0
    /** Points de deux morceaux plus proches que ça : ils se touchent. */
    const val snap = 40.0
    /** Pont entre les bouts de deux morceaux (trou dans les données), un peu pénalisé. */
    const val bridge = 1500.0
    const val bridgePenalty = 1.5
    /** Un arrêt doit être à moins de ça de la voie pour s'y raccrocher. */
    const val stopReach = 300.0

    fun clean(path: List<Coordinate>, stops: List<Coordinate>): List<Coordinate> {
        if (stops.size < 2) return path
        if (path.size < 2) return stops

        val graph = TrackGraph(path)
        // Chaque arrêt est ramené sur la voie : PRIM place souvent le point d'une gare RER au milieu du bâtiment.
        val onTrack = stops.map { graph.project(it) ?: it }
        val result = arrayListOf(onTrack[0])
        for (k in 0 until stops.size - 1) {
            val found = graph.route(stops[k], stops[k + 1])
            if (found != null) {
                val segment = found.toMutableList()
                // Le sommet le plus proche de l'arrêt peut être juste derrière lui : pas de retour en arrière.
                if (segment.size >= 2 && onTrack[k].distance(segment[1]) < segment[0].distance(segment[1])) {
                    segment.removeAt(0)
                }
                if (segment.size >= 2 &&
                    onTrack[k + 1].distance(segment[segment.size - 2]) < segment[segment.size - 1].distance(segment[segment.size - 2])
                ) {
                    segment.removeAt(segment.size - 1)
                }
                result.addAll(segment)
            }
            result.add(onTrack[k + 1])
        }
        return deduplicated(result)
    }

    /** Le point de la voie le plus proche (à moins de `stopReach`), là où s'arrête vraiment la rame. */
    fun snap(stop: Coordinate, onto: List<Coordinate>): Coordinate = TrackGraph(onto).project(stop) ?: stop

    private fun deduplicated(points: List<Coordinate>): List<Coordinate> {
        val out = ArrayList<Coordinate>()
        for (p in points) {
            val last = out.lastOrNull()
            if (last == null || last.distance(p) > 1) out.add(p)
        }
        return out
    }
}

/** Réseau de voies construit à partir des points du tracé. */
private class TrackGraph(val points: List<Coordinate>) {
    private val edges: Array<MutableList<Pair<Int, Double>>> = Array(points.size) { ArrayList() }

    init {
        val n = points.size
        // 1. Points consécutifs d'un même morceau.
        val ends = sortedSetOf(0, n - 1)
        for (i in 0 until n - 1) {
            val d = points[i].distance(points[i + 1])
            if (d < PathCleaner.pieceGap) {
                connect(i, i + 1, d)
            } else {
                ends.add(i)
                ends.add(i + 1)
            }
        }
        // 2. Morceaux qui se touchent (grille d'environ 50 m pour aller vite).
        val grid = HashMap<Cell, MutableList<Int>>()
        points.forEachIndexed { i, p -> grid.getOrPut(Cell(p)) { ArrayList() }.add(i) }
        points.forEachIndexed { i, p ->
            val c = Cell(p)
            for (dx in -1..1) for (dy in -1..1) {
                for (j in grid[Cell(c.x + dx, c.y + dy)] ?: emptyList<Int>()) {
                    if (j <= i + 1) continue
                    val d = p.distance(points[j])
                    if (d < PathCleaner.snap) connect(i, j, d)
                }
            }
        }
        // 3. Ponts entre les bouts de morceaux proches (trous dans les données).
        val endList = ends.toList()
        for (x in endList.indices) for (y in endList.indices) {
            if (y <= x) continue
            val i = endList[x]
            val j = endList[y]
            val d = points[i].distance(points[j])
            if (d < PathCleaner.bridge) connect(i, j, d * PathCleaner.bridgePenalty)
        }
    }

    private fun connect(i: Int, j: Int, cost: Double) {
        edges[i].add(j to cost)
        edges[j].add(i to cost)
    }

    /** Chemin le long des voies entre deux arrêts, ou nil (on tracera alors une ligne droite). */
    fun route(a: Coordinate, b: Coordinate): List<Coordinate>? {
        val start = nearest(a) ?: return null
        val end = nearest(b) ?: return null
        if (start.second > PathCleaner.stopReach || end.second > PathCleaner.stopReach || start.first == end.first) return null
        val found = shortestPath(start.first, end.first) ?: return null
        // Un détour démesuré veut dire que les données ne relient pas vraiment ces arrêts.
        if (found.second > a.distance(b) * 3 + 1000) return null
        return found.first.map { points[it] }
    }

    /** Projection sur le morceau de voie le plus proche (segments entre points voisins d'un même morceau). */
    fun project(p: Coordinate): Coordinate? {
        if (points.size < 2) return null
        var bestPoint: Coordinate? = null
        var bestDistance = Double.POSITIVE_INFINITY
        for (i in 0 until points.size - 1) {
            if (points[i].distance(points[i + 1]) >= PathCleaner.pieceGap) continue
            val segment = listOf(points[i], points[i + 1])
            val cum = PolylineMath.cumulative(segment)
            val along = PolylineMath.project(p, segment, cum)
            val q = PolylineMath.point(segment, cum, along) ?: continue
            val d = p.distance(q)
            if (bestPoint == null || d < bestDistance) {
                bestPoint = q
                bestDistance = d
            }
        }
        if (bestPoint == null || bestDistance > PathCleaner.stopReach) return null
        return bestPoint
    }

    private fun nearest(p: Coordinate): Pair<Int, Double>? {
        var best: Pair<Int, Double>? = null
        points.forEachIndexed { i, q ->
            val d = p.distance(q)
            if (best == null || d < best!!.second) best = i to d
        }
        return best
    }

    /** Dijkstra avec un petit tas binaire. */
    private fun shortestPath(source: Int, target: Int): Pair<List<Int>, Double>? {
        val distance = DoubleArray(points.size) { Double.POSITIVE_INFINITY }
        val previous = IntArray(points.size) { -1 }
        val heap = MinHeap()
        distance[source] = 0.0
        heap.push(0.0, source)
        while (true) {
            val next = heap.pop() ?: break
            val (d, u) = next
            if (u == target) break
            if (d > distance[u]) continue
            for ((to, cost) in edges[u]) {
                val nd = d + cost
                if (nd < distance[to]) {
                    distance[to] = nd
                    previous[to] = u
                    heap.push(nd, to)
                }
            }
        }
        if (!distance[target].isFinite()) return null
        val path = arrayListOf(target)
        while (path.last() != source) path.add(previous[path.last()])
        return path.reversed() to distance[target]
    }
}

private class MinHeap {
    private val items = ArrayList<Pair<Double, Int>>()

    fun push(priority: Double, value: Int) {
        items.add(priority to value)
        var i = items.size - 1
        while (i > 0) {
            val parent = (i - 1) / 2
            if (items[i].first >= items[parent].first) break
            items[i] = items[parent].also { items[parent] = items[i] }
            i = parent
        }
    }

    fun pop(): Pair<Double, Int>? {
        if (items.isEmpty()) return null
        val top = items[0]
        val last = items.removeAt(items.size - 1)
        if (items.isNotEmpty()) {
            items[0] = last
            var i = 0
            while (true) {
                val l = 2 * i + 1
                val r = l + 1
                var smallest = i
                if (l < items.size && items[l].first < items[smallest].first) smallest = l
                if (r < items.size && items[r].first < items[smallest].first) smallest = r
                if (smallest == i) break
                items[i] = items[smallest].also { items[smallest] = items[i] }
                i = smallest
            }
        }
        return top
    }
}
