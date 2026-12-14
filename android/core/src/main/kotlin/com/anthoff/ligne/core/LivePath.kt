package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Le tracé exact d'un véhicule (la route d'un bus, la voie d'une rame) et son avancement le long de ce tracé, envoyés
 * par le serveur (champs `g`, `k` et `kt`). La vitesse varie en douceur entre les instants donnés par le serveur
 * (interpolation monotone : le véhicule ne recule jamais, et freine jusqu'à l'arrêt en station).
 */
class LivePath private constructor(
    /** Les points du tracé. */
    val points: List<Coordinate>,
    /** La distance (m) du premier point à chacun. */
    internal val cumulative: List<Double>,
    /** Les instants donnés par le serveur (secondes depuis 1970), croissants. */
    internal val times: List<Double>,
    /** La distance parcourue le long du tracé (m) à chacun de ces instants, jamais décroissante. */
    internal val distances: List<Double>,
) {
    /** La vitesse (m/s) à chacun de ces instants. */
    internal val speeds: List<Double> = monotoneSpeeds(times, distances)

    companion object {
        /** Au-delà du dernier instant, la trajectoire tient encore 2 minutes, ensuite elle est périmée. */
        const val staleAfter: TimeInterval = 120.0

        fun of(vehicle: LiveVehicle): LivePath? {
            val g = vehicle.g ?: return null
            val k = vehicle.k ?: return null
            val kt = vehicle.kt ?: return null
            return of(g, k, kt)
        }

        /**
         * `geometry` : longitudes et latitudes en 1e-5 degré, chaque valeur relative à la précédente ; `keys` : paires
         * [secondes depuis `keyTime`, fraction du tracé parcourue (0 à 1)].
         */
        fun of(geometry: List<Int>, keys: List<Double>, keyTime: Int): LivePath? {
            val points = RailTrack.decode(geometry)
            if (points.size < 2 || keys.size < 4) return null
            val cumulative = ArrayList<Double>(points.size)
            cumulative.add(0.0)
            for (i in 1 until points.size) cumulative.add(cumulative[i - 1] + points[i - 1].distance(points[i]))
            val total = cumulative.last()
            if (!total.isFinite()) return null
            val times = ArrayList<Double>()
            val distances = ArrayList<Double>()
            var index = 0
            while (index + 1 < keys.size) {
                val time = keyTime + keys[index]
                val fraction = min(1.0, max(0.0, keys[index + 1]))
                index += 2
                if (!time.isFinite() || !fraction.isFinite()) continue
                val last = times.lastOrNull()
                if (last != null && time <= last) continue
                times.add(time)
                distances.add(max(distances.lastOrNull() ?: 0.0, fraction * total))
            }
            // Il faut au moins deux instants pour savoir comment il avance.
            if (times.size < 2) return null
            return LivePath(points, cumulative, times, distances)
        }

        /** Vitesses de Fritsch et Carlson : la courbe passe par chaque instant donné, sans jamais revenir en arrière. */
        fun monotoneSpeeds(times: List<Double>, distances: List<Double>): List<Double> {
            val n = times.size
            if (n < 2) return List(n) { 0.0 }
            val slopes = DoubleArray(n - 1) { (distances[it + 1] - distances[it]) / (times[it + 1] - times[it]) }
            val speeds = DoubleArray(n)
            speeds[0] = slopes[0]
            speeds[n - 1] = slopes[n - 2]
            for (i in 1 until n - 1) {
                val before = slopes[i - 1]
                val after = slopes[i]
                speeds[i] = if (before * after > 0) (before + after) / 2 else 0.0
            }
            for (i in 0 until n - 1) {
                if (slopes[i] == 0.0) {
                    speeds[i] = 0.0
                    speeds[i + 1] = 0.0
                    continue
                }
                val slope = slopes[i]
                val alpha = speeds[i] / slope
                val beta = speeds[i + 1] / slope
                val norm = alpha * alpha + beta * beta
                if (norm > 9) {
                    val tau = 3 / sqrt(norm)
                    speeds[i] = tau * alpha * slope
                    speeds[i + 1] = tau * beta * slope
                }
            }
            return speeds.toList()
        }
    }

    /**
     * Une nouvelle réponse met le véhicule derrière l'endroit où il était montré (`shown`) : plutôt que de le faire
     * reculer, la trajectoire le retient là jusqu'à ce qu'elle l'y rejoigne. null quand rien ne change.
     */
    fun holding(shown: Coordinate, time: TimeInterval, maxWait: TimeInterval = 150.0): LivePath? {
        val current = distance(time) ?: return null
        val last = distances.lastOrNull() ?: return null
        val along = PolylineMath.project(shown, points, cumulative)
        if (along <= current + 2 || along - current > 1500 || along > last) return null
        val nearest = PolylineMath.point(points, cumulative, along) ?: return null
        if (nearest.distance(shown) > 30) return null
        val reach = timeReaching(along) ?: return null
        if (reach <= time + 0.5 || reach - time > maxWait) return null
        val heldTimes = arrayListOf(time, reach)
        val heldDistances = arrayListOf(along, along)
        for (i in times.indices) {
            if (times[i] > reach + 0.5 && distances[i] >= along) {
                heldTimes.add(times[i])
                heldDistances.add(distances[i])
            }
        }
        return LivePath(points, cumulative, heldTimes, heldDistances)
    }

    /** Le premier instant où le véhicule a parcouru `target` mètres ; null s'il n'y arrive pas dans la trajectoire. */
    internal fun timeReaching(target: Double): TimeInterval? {
        val i = distances.indexOfFirst { it >= target }
        if (i < 0) return null
        if (i == 0) return times[0]
        var low = times[i - 1]
        var high = times[i]
        var iteration = 0
        while (iteration < 40 && high - low > 0.01) {
            val middle = (low + high) / 2
            if ((distance(middle) ?: 0.0) >= target) high = middle else low = middle
            iteration += 1
        }
        return high
    }

    /** La position à `time` (secondes depuis 1970) ; null quand la trajectoire est périmée. */
    fun position(time: TimeInterval): Coordinate? = distance(time)?.let { point(it) }

    /** Le cap (degrés, 0 = nord) du tracé là où se trouve le véhicule, dans son sens de marche ; à l'arrêt aussi. */
    fun heading(time: TimeInterval): Double? = distance(time)?.let { headingAtDistance(it) }

    /** Le cap du tracé au point le plus proche de `coordinate` ; null à plus de `within` mètres du tracé. */
    fun headingNear(coordinate: Coordinate, within: Double = 60.0): Double? {
        val along = PolylineMath.project(coordinate, points, cumulative)
        if (point(along).distance(coordinate) > within) return null
        return headingAtDistance(along)
    }

    private fun headingAtDistance(distance: Double): Double? {
        var i = segmentIndex(distance)
        while (i < points.size - 1) {
            val a = points[i]
            val b = points[i + 1]
            val dx = (b.longitude - a.longitude) * cos(a.latitude * Math.PI / 180)
            val dy = b.latitude - a.latitude
            if (abs(dx) + abs(dy) > 1e-7) return (atan2(dx, dy) * 180 / Math.PI + 360) % 360
            i += 1
        }
        return null
    }

    /** Vrai quand le véhicule a encore du chemin à faire d'ici la fin de la trajectoire ; faux au terminus. */
    fun moves(after: TimeInterval): Boolean {
        val distance = distance(after) ?: return false
        val last = distances.lastOrNull() ?: return false
        return last - distance > 1
    }

    /** La distance parcourue le long du tracé à `time` ; null quand la trajectoire est périmée. */
    internal fun distance(time: TimeInterval): Double? {
        val lastTime = times.lastOrNull() ?: return null
        if (time > lastTime + staleAfter) return null
        if (time <= times[0]) return distances[0]
        if (time >= lastTime) return distances.last()
        var low = 0
        var high = times.size - 1
        while (high - low > 1) {
            val middle = (low + high) / 2
            if (times[middle] <= time) low = middle else high = middle
        }
        val h = times[high] - times[low]
        val u = (time - times[low]) / h
        val u2 = u * u
        val u3 = u2 * u
        val h00 = 2 * u3 - 3 * u2 + 1
        val h10 = u3 - 2 * u2 + u
        val h01 = 3 * u2 - 2 * u3
        val h11 = u3 - u2
        val start = h00 * distances[low] + h10 * h * speeds[low]
        val end = h01 * distances[high] + h11 * h * speeds[high]
        return min(distances[high], max(distances[low], start + end))
    }

    /** Le point du tracé à `distance` mètres du début. */
    internal fun point(distance: Double): Coordinate {
        val i = segmentIndex(distance)
        if (i >= points.size - 1) return points.last()
        val length = cumulative[i + 1] - cumulative[i]
        val along = distance - cumulative[i]
        val fraction = if (length > 0) min(1.0, max(0.0, along / length)) else 0.0
        val a = points[i]
        val b = points[i + 1]
        return Coordinate(a.latitude + (b.latitude - a.latitude) * fraction, a.longitude + (b.longitude - a.longitude) * fraction)
    }

    private fun segmentIndex(distance: Double): Int {
        if (distance <= 0) return 0
        var low = 0
        var high = cumulative.size - 1
        if (distance >= cumulative[high]) return max(0, high - 1)
        while (high - low > 1) {
            val middle = (low + high) / 2
            if (cumulative[middle] <= distance) low = middle else high = middle
        }
        return low
    }
}
