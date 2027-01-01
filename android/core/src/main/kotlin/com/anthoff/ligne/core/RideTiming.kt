package com.anthoff.ligne.core

import kotlin.math.abs

/** Un horaire aussitôt remplacé par le prochain passage ne mérite pas d'annonce vocale. */
class ArrivalChange(private var announced: Date) {
    private var candidate: Date? = null
    private var since = Date.distantPast

    fun reset(arrival: Date) {
        announced = arrival
        candidate = null
    }

    fun update(arrival: Date, now: Date): Double? {
        val delta = arrival - announced
        val pending = candidate
        if (abs(delta) < 180) candidate = null
        else if (pending == null || abs(arrival - pending) > 60) {
            candidate = arrival
            since = now
        } else if (now - since >= 15) {
            reset(arrival)
            return delta
        }
        return null
    }
}

/** Sortie sous abri. Une position sans vitesse isolée ne suffit jamais à terminer la section. */
class PlatformArrival {
    private var legID: String? = null
    private val fixes = mutableListOf<Stillness.Fix>()

    fun reset() {
        legID = null
        fixes.clear()
    }

    fun reached(p: TripProgress, now: Date, fix: Stillness.Fix?, speed: Double?, motion: TrainMotionPhase): Boolean {
        val leg = p.leg
        if (leg?.id != legID) reset()
        val end = leg?.alightingStop?.coordinate
        val mode = leg?.line?.mode
        if (leg == null || end == null || mode == null || mode.sharesTheRoad ||
            p.phase != TripProgress.Phase.riding || p.stopsRemaining != 1 || leg.arrival > now + 90 ||
            speed != null && speed >= 1.0
        ) {
            reset()
            return false
        }
        legID = leg.id
        fixes.removeAll { now - it.at > 35 }
        if (fix == null || fix.accuracy !in 0.0..45.0 || now - fix.at !in 0.0..10.0) return false
        if (fix.coordinate.distance(end) > mode.atStopTolerance + 20) {
            fixes.clear()
            return false
        }
        if (fixes.lastOrNull()?.at != fix.at) fixes += fix
        val first = fixes.first()
        return fixes.size >= 3 && fix.at - first.at >= 12 && fixes.all { it.coordinate.distance(first.coordinate) < 20 } &&
            (motion != TrainMotionPhase.moving || fix.at - first.at >= 20)
    }
}

/**
 * Avant de choisir la section par l'heure, reporter le retard mesuré sur les arrêts à venir.
 * La section précédente ne fait plus foi après une descente manuelle ou un changement de trajet.
 */
fun Journey.holdingRide(
    previous: TripProgress, state: StopState, now: Date, fix: Stillness.Fix?, speed: Double?,
    motion: TrainMotionPhase, walking: Boolean,
): Journey {
    val index = previous.legIndex ?: return this
    val leg = legs.getOrNull(index) ?: return this
    val mode = leg.line?.mode ?: return this
    if (previous.phase != TripProgress.Phase.riding || leg != previous.leg || leg.stops.size < 2) return this
    if (fix == null || fix.accuracy < 0 || now - fix.at !in 0.0..14.0) return this
    if (fix.accuracy > 50) {
        if ((mode == TransitMode.rer || mode == TransitMode.train) && !walking && fix.accuracy <= 350 &&
            leg.arrival <= now + 8 && now - (leg.stops.last().baseArrival ?: leg.arrival) < 300 &&
            leg.path.size >= 2 && PolylineMath.distance(fix.coordinate, leg.path) <= fix.accuracy + mode.atStopTolerance &&
            (leg.alightingStop?.coordinate?.distance(fix.coordinate) ?: 0.0) > fix.accuracy + 90
        ) {
            val last = leg.stops.last()
            val bounded = if (last.baseArrival != null) this else withLeg(index) { ride ->
                ride.withStop(ride.stops.lastIndex) { it.copy(baseArrival = last.arrival) }
            }
            return bounded.arrived(index, leg.stops.lastIndex, now + 25)
        }
        return this
    }

    // Un quai intermédiaire toujours observé conserve les temps de parcours entre les gares.
    // Ne jamais prolonger le trajet à partir d'une simple heure de passage.
    val dock = (state as? StopState.Docked)?.s
    if (dock != null && (speed?.let { it < 1.5 } ?: (motion == TrainMotionPhase.stopped))) {
        val k = leg.stops.indexOfFirst { it.id == dock.id }
        val distance = dock.coordinate?.distance(fix.coordinate) ?: Double.POSITIVE_INFINITY
        if (k in 1 until leg.stops.lastIndex && distance <= mode.atStopTolerance + fix.accuracy) {
            if (dock.arrival > now + 5) return arrived(index, k, now)
            if (dock.departure <= now) return departed(index, k, now + 10)
        }
    }

    // Le GPS peut aussi contredire la fin de section entre deux gares ou en pleine voie.
    if (leg.arrival > now + 20 || walking) return this
    val earliest = Alighting.earliestArrival(leg, fix.coordinate, fix.accuracy, speed, now)
        ?: Alighting.stillBefore(leg, fix.coordinate, fix.accuracy, now)
        ?: return this
    // À faible vitesse, ne pas extrapoler une vitesse de démarrage sur toute la ligne.
    val until = minOf(earliest, now + 90)
    return if (until > leg.arrival + 5) arrived(index, leg.stops.lastIndex, until) else this
}

/** Un passage annoncé en avance ne peut ni réécrire les arrêts franchis ni effacer le trajet entre deux quais. */
fun Journey.withRideForecast(
    progress: TripProgress, state: StopState, delta: TimeInterval, now: Date, fix: Stillness.Fix?,
): Journey {
    val index = progress.legIndex ?: return this
    val leg = legs.getOrNull(index) ?: return this
    val stops = leg.stops
    if (progress.phase != TripProgress.Phase.riding || leg.id != progress.leg?.id || stops.size < 2 || abs(delta) < 30) return this
    val eta = stops.last().arrival + delta
    val recent = fix?.takeIf { now - it.at in 0.0..14.0 && it.accuracy in 0.0..50.0 }
    if (recent != null && !Realtime.isPlausibleOnTheRoad(eta, leg, recent.coordinate, recent.accuracy, now)) return this
    val next = stops.indexOfFirst { it.id == progress.nextStop?.id }.takeIf { it > 0 }
        ?: stops.indexOfFirst { it.arrival > now }.takeIf { it > 0 } ?: stops.lastIndex
    val from = leg.realtimeShiftStart(next, delta, now)
    if (delta < 0) {
        if (eta < now + 30 || state is StopState.Docked) return this
        if (recent != null) {
            val earliest = Alighting.stillBefore(leg, recent.coordinate, recent.accuracy, now)
            if (earliest != null && eta < earliest) return this
        }
        // Seule la jonction entre la partie inchangée et la partie décalée peut être comprimée.
        val before = stops[from - 1]
        val after = stops[from]
        val run = (after.baseArrival ?: after.arrival) - (before.baseDeparture ?: before.departure)
        val distance = before.coordinate?.let { a -> after.coordinate?.let { b -> a.distance(b) } } ?: 0.0
        val minimum = maxOf(1.0, run * 0.5, distance / Alighting.topSpeed(leg.line?.mode ?: TransitMode.other))
        if (after.arrival + delta < before.departure + minimum) return this
    }
    return delayed(delta, index, from)
}
