package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * La carte du guidage pendant le trajet à bord : en 3D de côté entre deux arrêts, la caméra inclinée qui regarde la
 * rame par son flanc ; vue du dessus à l'approche de l'arrêt où descendre.
 */
object RideMapPolicy {
    enum class View { relief, approach }

    const val approachDistance = 600.0
    const val approachExitDistance = 900.0
    const val approachLead: TimeInterval = 45.0
    const val transitionDuration: TimeInterval = 2.4
    const val reliefPitch = 62.0
    const val threeQuarterPitch = 40.0
    const val approachZoomMin = 14.2
    const val approachZoomMax = 17.4
    private const val metersPerDegree = 111_195.0

    /** La vue de la carte à bord ; null hors d'une rame (marche, quai, correspondance : la carte à plat). */
    fun view(
        progress: TripProgress, stopState: StopState, position: Coordinate?, positionIsEstimated: Boolean,
        now: Date, current: View? = null,
    ): View? {
        val leg = progress.leg ?: return null
        if (progress.phase != TripProgress.Phase.riding || leg.kind != Leg.Kind.transit) return null
        return view(leg.alightingStop, progress.stopsRemaining, stopState, position, positionIsEstimated, now, current)
    }

    /** Vue du dessus quand la rame arrive à l'arrêt où descendre (ou y est) ; en 3D de côté sinon. */
    fun view(
        alighting: StopTime?, stopsRemaining: Int?, stopState: StopState, position: Coordinate?,
        positionIsEstimated: Boolean, now: Date, current: View? = null,
    ): View {
        if (alighting == null) return View.relief
        if (stopState.stop?.id == alighting.id) return View.approach
        if (stopsRemaining == null || stopsRemaining > 1) return View.relief
        val stop = alighting.coordinate
        if (position != null && stop != null) {
            val limit = if (current == View.approach) approachExitDistance else approachDistance
            if (position.distance(stop) <= limit) return View.approach
            if (!positionIsEstimated) return View.relief
        }
        return if (alighting.arrival.timeIntervalSince(now) <= approachLead) View.approach else View.relief
    }

    /** Dégager l'avant du bus ou de la rame en gardant le mouvement vers la droite. */
    fun sideBearing(heading: Double, threeQuarter: Boolean = false): Double =
        normalized(heading - if (threeQuarter) 108.0 else 90.0)

    /** Le zoom en 3D de côté : la rame entière à l'écran. */
    fun reliefZoom(mode: TransitMode): Double = when (mode) {
        TransitMode.rer, TransitMode.train -> 15.6
        TransitMode.metro -> 16.1
        TransitMode.tram, TransitMode.cable -> 16.5
        TransitMode.bus, TransitMode.other -> 16.7
    }

    private fun log2(x: Double) = ln(x) / ln(2.0)

    /** Le zoom de la vue du dessus, centrée entre la rame et l'arrêt où descendre. */
    fun approachZoom(vehicle: Coordinate, stop: Coordinate, bearing: Double, visibleWidth: Double, visibleHeight: Double): Double {
        val latitude = (vehicle.latitude + stop.latitude) / 2
        val east = (stop.longitude - vehicle.longitude) * metersPerDegree * cos(latitude * Math.PI / 180)
        val north = (stop.latitude - vehicle.latitude) * metersPerDegree
        val b = bearing * Math.PI / 180
        val across = abs(east * cos(b) - north * sin(b))
        val along = abs(east * sin(b) + north * cos(b))
        val width = max(80.0, visibleWidth - 112)
        val height = max(80.0, visibleHeight - 150)
        val needed = max(across / width, along / height)
        if (needed <= 0) return approachZoomMax
        val zoom = log2(40_075_016.686 * cos(latitude * Math.PI / 180) / (512 * needed))
        return min(approachZoomMax, max(approachZoomMin, zoom))
    }

    /** La vue du dessus : son zoom et son centre, qui garde la rame à l'écran. */
    fun approachFrame(vehicle: Coordinate, stop: Coordinate, bearing: Double, visibleWidth: Double, visibleHeight: Double): Pair<Coordinate, Double> {
        val zoom = approachZoom(vehicle, stop, bearing, visibleWidth, visibleHeight)
        val latitude = (vehicle.latitude + stop.latitude) / 2
        val metersPerPoint = 40_075_016.686 * cos(latitude * Math.PI / 180) / (512 * 2.0.pow(zoom))
        val east = (stop.longitude - vehicle.longitude) * metersPerDegree * cos(latitude * Math.PI / 180)
        val north = (stop.latitude - vehicle.latitude) * metersPerDegree
        val b = bearing * Math.PI / 180
        val across = abs(east * cos(b) - north * sin(b))
        val along = abs(east * sin(b) + north * cos(b))
        val halfWidth = max(20.0, visibleWidth / 2 - 56) * metersPerPoint
        val halfHeight = max(20.0, visibleHeight / 2 - 75) * metersPerPoint
        var t = 0.5
        if (across > 0) t = min(t, halfWidth / across)
        if (along > 0) t = min(t, halfHeight / along)
        val center = Coordinate(
            vehicle.latitude + (stop.latitude - vehicle.latitude) * t,
            vehicle.longitude + (stop.longitude - vehicle.longitude) * t,
        )
        return center to zoom
    }

    fun midpoint(a: Coordinate, b: Coordinate) = Coordinate((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2)

    /** En attendant, le point peut avancer de quelques pas sans changer le zoom de toute la carte.
     * Mesurer depuis le dernier cadrage, pour ne pas ignorer une vraie marche à petits pas. */
    fun reframeWaiting(centeredOn: Coordinate?, position: Coordinate, platform: Coordinate?): Boolean {
        if (centeredOn == null) return true
        val distance = platform?.let { centeredOn.distance(it) } ?: 0.0
        return centeredOn.distance(position) >= (distance * 0.06).coerceIn(8.0, 20.0)
    }

    /** Le cap de la caméra rejoint en douceur celui de la rame, par le plus court chemin. */
    fun smoothedBearing(current: Double, target: Double, elapsed: TimeInterval, timeConstant: TimeInterval = 1.4): Double {
        if (elapsed <= 0) return normalized(current)
        val k = 1 - exp(-elapsed / max(0.01, timeConstant))
        return normalized(current + shortestTurn(current, target) * k)
    }

    /** L'angle (degrés, entre −180 et 180) pour tourner de `from` à `to` par le plus court chemin. */
    fun shortestTurn(from: Double, to: Double): Double {
        var delta = (to - from) % 360
        if (delta > 180) delta -= 360
        if (delta < -180) delta += 360
        return delta
    }

    /** Un cap ramené entre 0 et 360 degrés. */
    fun normalized(bearing: Double): Double {
        val value = bearing % 360
        return if (value < 0) value + 360 else value
    }

    /** L'avancement adouci d'une transition (0 au début, 1 à la fin). */
    fun ease(t: Double): Double {
        val x = min(1.0, max(0.0, t))
        return if (x < 0.5) 4 * x * x * x else 1 - (-2 * x + 2).pow(3) / 2
    }
}
