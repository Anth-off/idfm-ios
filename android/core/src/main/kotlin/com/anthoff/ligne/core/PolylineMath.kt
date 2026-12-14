package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor

/**
 * Calculs sur des tracés (listes de points) à l'échelle d'une ville : une projection plane locale suffit largement en
 * Île-de-France.
 */
object PolylineMath {
    private fun planarX(c: Coordinate, refLatitude: Double) = c.longitude * cos(refLatitude * Math.PI / 180) * 111_320
    private fun planarY(c: Coordinate) = c.latitude * 110_540

    /** Distances cumulées (en mètres) depuis le premier point. */
    fun cumulative(points: List<Coordinate>): List<Double> {
        if (points.isEmpty()) return emptyList()
        val result = ArrayList<Double>(points.size)
        result.add(0.0)
        for (i in 1 until points.size) result.add(result[i - 1] + points[i - 1].distance(points[i]))
        return result
    }

    /** Distance le long du tracé du point le plus proche de `point`. */
    fun project(point: Coordinate, onto: List<Coordinate>, cumulative: List<Double>): Double {
        val points = onto
        if (points.size < 2) return 0.0
        val ref = points[0].latitude
        val px = planarX(point, ref)
        val py = planarY(point)
        var bestDistance = Double.POSITIVE_INFINITY
        var bestAlong = 0.0
        for (i in 0 until points.size - 1) {
            val ax = planarX(points[i], ref)
            val ay = planarY(points[i])
            val bx = planarX(points[i + 1], ref)
            val by = planarY(points[i + 1])
            val dx = bx - ax
            val dy = by - ay
            val lengthSquared = dx * dx + dy * dy
            var t = if (lengthSquared > 0) ((px - ax) * dx + (py - ay) * dy) / lengthSquared else 0.0
            t = minOf(1.0, maxOf(0.0, t))
            val qx = ax + t * dx
            val qy = ay + t * dy
            val d = (px - qx) * (px - qx) + (py - qy) * (py - qy)
            if (d < bestDistance) {
                bestDistance = d
                bestAlong = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            }
        }
        return bestAlong
    }

    /** Point situé à `distance` mètres du début du tracé. */
    fun point(on: List<Coordinate>, cumulative: List<Double>, at: Double): Coordinate? {
        val points = on
        val first = points.firstOrNull() ?: return null
        val total = cumulative.lastOrNull()
        if (points.size < 2 || total == null || total <= 0) return first
        val d = minOf(total, maxOf(0.0, at))
        var i = 0
        while (i < points.size - 2 && cumulative[i + 1] < d) i++
        val span = cumulative[i + 1] - cumulative[i]
        val t = if (span > 0) (d - cumulative[i]) / span else 0.0
        return Coordinate(
            latitude = points[i].latitude + (points[i + 1].latitude - points[i].latitude) * t,
            longitude = points[i].longitude + (points[i + 1].longitude - points[i].longitude) * t,
        )
    }

    /** Position entre deux arrêts, en suivant le tracé réel de la ligne quand il existe. */
    fun interpolate(path: List<Coordinate>, from: Coordinate?, to: Coordinate?, fraction: Double): Coordinate? {
        val f = minOf(1.0, maxOf(0.0, fraction))
        if (path.size >= 2 && from != null && to != null) {
            val cum = cumulative(path)
            val da = project(from, path, cum)
            val db = project(to, path, cum)
            return point(path, cum, da + (db - da) * f)
        }
        if (from == null) return to
        if (to == null) return from
        return Coordinate(
            latitude = from.latitude + (to.latitude - from.latitude) * f,
            longitude = from.longitude + (to.longitude - from.longitude) * f,
        )
    }

    /**
     * Sens du tracé là où se trouve `position` : deux points du tracé encadrant la position, distants de `span` mètres
     * (pour orienter la rame à l'écran). Nil sur un tracé trop court.
     */
    fun direction(position: Coordinate, path: List<Coordinate>, span: Double = 40.0): Pair<Coordinate, Coordinate>? {
        if (path.size < 2) return null
        val cum = cumulative(path)
        val total = cum.lastOrNull() ?: return null
        if (total < 2) return null
        val along = project(position, path, cum)
        val start = maxOf(0.0, minOf(total - span, along - span / 2))
        val end = minOf(total, start + span)
        if (end - start < 1) return null
        val a = point(path, cum, start) ?: return null
        val b = point(path, cum, end) ?: return null
        return a to b
    }

    /** Distance (en mètres) entre un point et le tracé. */
    fun distance(from: Coordinate, to: List<Coordinate>): Double {
        val path = to
        if (path.size < 2) return path.firstOrNull()?.let { from.distance(it) } ?: Double.POSITIVE_INFINITY
        val cum = cumulative(path)
        val along = project(from, path, cum)
        val nearest = point(path, cum, along) ?: return Double.POSITIVE_INFINITY
        return from.distance(nearest)
    }

    /** Portion du tracé entre deux distances depuis le début (ex. : la longueur d'un quai). */
    fun slice(path: List<Coordinate>, from: Double, to: Double): List<Coordinate> {
        if (path.size < 2) return path
        val cum = cumulative(path)
        val a = maxOf(0.0, minOf(from, to))
        val b = minOf(cum.lastOrNull() ?: 0.0, maxOf(from, to))
        if (b <= a) return emptyList()
        val first = point(path, cum, a) ?: return emptyList()
        val last = point(path, cum, b) ?: return emptyList()
        val middle = path.zip(cum).filter { it.second > a && it.second < b }.map { it.first }
        return listOf(first) + middle + listOf(last)
    }

    /**
     * Le quai autour d'un arrêt, le long de la voie : `length` mètres centrés sur la projection de l'arrêt. Le tracé
     * d'une section commence à son premier arrêt : on le prolonge alors en ligne droite vers l'arrière.
     */
    fun platform(around: Coordinate, path: List<Coordinate>, length: Double): List<Coordinate> {
        if (path.size < 2 || length <= 0) return emptyList()
        val cum = cumulative(path)
        val total = cum.lastOrNull() ?: return emptyList()
        if (total <= 1) return emptyList()
        val center = project(around, path, cum)
        val half = length / 2
        val extended = path.toMutableList()
        var offset = 0.0
        if (center - half < 0) {
            val a = point(path, cum, 0.0)
            val b = point(path, cum, minOf(total, 80.0))
            if (a != null && b != null && a.distance(b) > 1) {
                offset = half - center + 1
                extended.add(0, extrapolate(b, a, offset))
            }
        }
        if (center + half > total) {
            val a = point(path, cum, total)
            val b = point(path, cum, maxOf(0.0, total - 80))
            if (a != null && b != null && a.distance(b) > 1) {
                extended.add(extrapolate(b, a, center + half - total + 1))
            }
        }
        return slice(extended, offset + center - half, offset + center + half)
    }

    /** Point à `distance` mètres au-delà de `b`, dans le prolongement de `a` → `b`. */
    fun extrapolate(from: Coordinate, through: Coordinate, by: Double): Coordinate {
        val a = from
        val b = through
        val d = a.distance(b)
        if (d <= 0) return b
        val f = by / d
        return Coordinate(b.latitude + (b.latitude - a.latitude) * f, b.longitude + (b.longitude - a.longitude) * f)
    }

    /** Point situé à une fraction de la longueur totale du tracé. */
    fun point(on: List<Coordinate>, fraction: Double): Coordinate? {
        val cum = cumulative(on)
        return point(on, cum, (cum.lastOrNull() ?: 0.0) * minOf(1.0, maxOf(0.0, fraction)))
    }

    // Tracé grossier

    /**
     * Un segment de tracé plus long que ça, sans aucun point entre ses deux bouts, n'est pas la voie : c'est une ligne
     * droite tirée d'une gare desservie à la suivante, faute de vraie géométrie (RER et trains SNCF chez PRIM).
     */
    const val coarseSegment = 1000.0

    /** Longueur du segment du tracé où tombe la distance `along` (le plus long des deux sur un sommet). */
    fun segmentLength(at: Double, cumulative: List<Double>): Double {
        val cum = cumulative
        if (cum.size < 2) return 0.0
        var longest = 0.0
        for (i in 0 until cum.size - 1) {
            if (cum[i] - 1 <= at && at <= cum[i + 1] + 1) longest = maxOf(longest, cum[i + 1] - cum[i])
        }
        return longest
    }

    /**
     * Où tombe une position par rapport à un tracé : `along`, sa projection (m depuis le début) ; `offset`, l'écart au
     * tracé ; `coarse`, vrai si la projection tombe sur une ligne droite tirée entre deux gares lointaines.
     */
    data class TrackFit(val along: Double, val offset: Double, val segmentLength: Double) {
        val coarse: Boolean get() = segmentLength >= coarseSegment

        /** L'écart toléré pour croire la position sur la voie (élargi sur une ligne droite tirée faute de géométrie). */
        fun allowance(tolerance: Double): Double =
            if (coarse) maxOf(tolerance, minOf(5000.0, segmentLength * 0.25)) else tolerance

        /** La position est sur la voie, à `tolerance` près. */
        fun fits(tolerance: Double): Boolean = offset <= allowance(tolerance)
    }

    /** Projection d'une position sur un tracé (au moins deux points), avec ce qu'il faut pour juger si elle y est. */
    fun fit(position: Coordinate, onto: List<Coordinate>, cumulative: List<Double>): TrackFit? {
        if (onto.size < 2 || cumulative.size != onto.size) return null
        val along = project(position, onto, cumulative)
        val nearest = point(onto, cumulative, along) ?: return null
        return TrackFit(along, position.distance(nearest), segmentLength(along, cumulative))
    }
}

/**
 * Sous terre, le réseau mobile est lent ou absent : là où va la rame, la carte resterait grise. Ces points, le long des
 * lignes probablement souterraines du trajet, sont ceux où faire charger la carte au départ.
 */
object MapPrefetch {
    fun points(journey: Journey, spacing: Double = 400.0, limit: Int = 40): List<Coordinate> {
        val points = ArrayList<Coordinate>()
        for (leg in journey.legs) {
            if (leg.kind != Leg.Kind.transit) continue
            val mode = leg.line?.mode ?: continue
            if (mode == TransitMode.bus || mode == TransitMode.tram || mode == TransitMode.cable) continue
            val path = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
            if (path.size < 2) continue
            val cum = PolylineMath.cumulative(path)
            val length = cum.lastOrNull() ?: 0.0
            var distance = 0.0
            while (true) {
                val point = PolylineMath.point(path, cum, distance)
                if (point != null && (mode == TransitMode.other || Underground.isLikely(mode, point))) points.add(point)
                if (distance >= length) break
                distance = minOf(distance + spacing, length)
            }
        }
        if (points.size <= limit || limit <= 0) return points
        val step = points.size.toDouble() / limit
        return (0 until limit).map { points[(it * step).toInt()] }
    }
}

/** Plus de solutions qu'une seule recherche PRIM, fusionnées sans doublon. */
object JourneyVariety {
    /**
     * Les lignes à écarter tour à tour pour faire apparaître d'autres itinéraires : celle où l'on passe le plus de temps
     * dans la meilleure solution (la plus tôt arrivée), puis la première prise si elle est différente. Deux au plus.
     */
    fun linesToAvoid(journeys: List<Journey>, alreadyAvoided: List<String>): List<String> {
        val best = journeys.filter { it.transitLegs.isNotEmpty() }.minByOrNull { it.arrival.seconds } ?: return emptyList()
        val transit = best.transitLegs.filter { it.line?.id != null }
        val longest = transit.maxByOrNull { it.duration }?.line?.id
        val first = transit.firstOrNull()?.line?.id
        val lines = ArrayList<String>()
        for (id in listOfNotNull(longest, first)) {
            if (!lines.contains(id) && !alreadyAvoided.contains(id)) lines.add(id)
        }
        return lines
    }

    /**
     * Fusion sans doublon (mêmes lignes depuis les mêmes arrêts, départs et arrivée à moins d'une minute) : la première
     * vue reste, dans l'ordre des recherches. Identifiants rendus uniques (PRIM numérote chaque réponse depuis 0).
     */
    fun merge(groups: List<List<Journey>>, limit: Int = 16): List<Journey> {
        val kept = ArrayList<Journey>()
        groups.forEachIndexed { g, group ->
            for (journey in group) {
                if (kept.size >= limit) break
                val duplicate = kept.any {
                    it.isSameRoute(journey, tolerance = 59.0) && abs(it.arrival.timeIntervalSince(journey.arrival)) < 60
                }
                if (duplicate) continue
                var copy = journey
                if (kept.any { it.id == copy.id }) copy = copy.copy(id = copy.id + "-$g")
                kept.add(copy)
            }
        }
        return kept
    }
}

/** Case d'environ 50 m de côté en Île-de-France. */
internal data class Cell(val x: Int, val y: Int) {
    constructor(p: Coordinate) : this(floor(p.latitude * 2200).toInt(), floor(p.longitude * 1450).toInt())
}
