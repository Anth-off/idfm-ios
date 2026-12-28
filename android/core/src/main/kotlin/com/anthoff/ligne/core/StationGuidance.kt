package com.anthoff.ligne.core

/** Réunit les trois preuves d'arrêt du guidage. Les repères de calibrage restent indépendants. */
class StationGuidance {
    private data class Confirmation(val stop: String, val at: Date)
    private var manual: Confirmation? = null
    private var legID: String? = null
    private var lastDocked: String? = null
    private var passed: PassedStop? = null
    private val hold = DockHold()

    companion object {
        /** Après une correction, écarter la dernière position et les premières vitesses très bruitées.
         * Une bonne mesure ou un départ senti par les capteurs restent utilisables tout de suite. */
        fun afterCorrection(at: Date, accuracy: Double, speedAccuracy: Double?, correctedAt: Date): Boolean =
            at > correctedAt && (at - correctedAt >= 8 || (accuracy <= 25 && (speedAccuracy ?: 0.0) <= 1.5))
    }

    fun reset() {
        hold.reset()
        manual = null
        legID = null
        lastDocked = null
        passed = null
    }

    /** Le voyageur a choisi « Je suis à… ». Le dernier arrêt est traité comme une descente. */
    fun confirm(leg: Leg, index: Int, now: Date) {
        reset()
        if (index !in 0 until leg.stops.lastIndex) return
        legID = leg.id
        manual = Confirmation(leg.stops[index].id, now)
        if (index > 0) passed = PassedStop(leg.id, leg.stops[index].id)
    }

    fun update(
        progress: TripProgress, now: Date, position: Coordinate?, accuracy: Double?,
        speed: Double?, speedAccuracy: Double?, fixAt: Date?,
        motion: TrainMotionPhase, motionSince: Date?, observed: StopTime?,
    ): StopState {
        val leg = progress.leg
        if (progress.phase != TripProgress.Phase.riding || leg == null) {
            reset()
            return StopState.Moving
        }
        if (legID != leg.id) {
            reset()
            legID = leg.id
        }
        val correction = manual
        val recent = fixAt != null && now - fixAt in 0.0..14.0 && accuracy != null &&
            (correction == null || afterCorrection(fixAt, accuracy, speedAccuracy, correction.at))
        val point = position?.takeIf { recent && accuracy in 0.0..50.0 }
        val velocity = speed?.takeIf { point != null && (speedAccuracy ?: 0.0) <= 5 }
        val chosen = correction?.let { c -> leg.stops.firstOrNull { it.id == c.stop } }
        val confirmed = if (correction != null && chosen != null) {
            val age = now - correction.at
            val left = DockHold.departureFelt(correction.at, motion, motionSince) ||
                (velocity != null && GPSSpeed.isClearlyMoving(velocity, speedAccuracy)) ||
                (velocity != null && point != null && accuracy != null && chosen.coordinate?.let {
                    point.distance(it) > (leg.line?.mode?.atStopTolerance ?: 60.0) + accuracy + 30
                } == true)
            !left && age in 0.0..<180.0 && (age < 60 || motion == TrainMotionPhase.stopped)
        } else false
        if (!confirmed) manual = null

        if (!confirmed && velocity != null) {
            passed = TripTracker.passedStop(progress, point, accuracy, passed) ?: passed
        }
        TripTracker.keepPassed(progress, passed)
        val floor = leg.stops.indexOfFirst { it.id == passed?.stopID }
        val raw = TripTracker.stopState(progress, now, point, velocity, speedAccuracy)
        // Une position réseau seule ne suffit pas. À l'arrêt, elle peut départager deux gares.
        val sensed = if (velocity == null && motion == TrainMotionPhase.stopped && motionSince != null &&
            now - motionSince in 0.0..<180.0 && leg.line?.mode?.sharesTheRoad == false
        ) {
            val nearby = if (recent && position != null && now - motionSince >= 2)
                StationFixTracker.station(position, accuracy, leg) else null
            val next = leg.stops.size - (progress.stopsRemaining ?: 0)
            val candidate = nearby?.takeIf {
                it > 0 && it >= floor && it in next - 1..next && now - leg.stops[it].arrival in -30.0..90.0
            }
            if (candidate != null) leg.stops[candidate] else observed?.takeIf { s ->
                val index = leg.stops.indexOfFirst { it.id == s.id }
                index > 0 && index >= floor && (nearby == null || nearby == index)
            }
        } else null
        val state = when {
            confirmed && chosen != null -> StopState.Docked(chosen)
            sensed != null -> StopState.Docked(sensed)
            raw is StopState.Docked && (leg.stops.indexOfFirst { it.id == raw.s.id } < floor ||
                velocity != null && GPSSpeed.isClearlyMoving(velocity, speedAccuracy)) -> StopState.Moving
            else -> raw
        }
        val held = hold.apply(state, leg, now, point, accuracy, velocity, speedAccuracy, motion, motionSince)
        if (held is StopState.Docked) {
            lastDocked = held.s.id
            align(progress, leg, held.s, confirmed || sensed != null)
            return held
        }
        // Au redémarrage, l'horaire peut encore annoncer l'arrivée à la gare que l'on quitte.
        val previous = lastDocked
        if (previous != null && held is StopState.Arriving && held.s.id == previous) {
            return StopState.Departing(held.s)
        }
        if (previous != null && held == StopState.Moving && motion == TrainMotionPhase.moving &&
            motionSince != null && now - motionSince in 0.0..10.0
        ) {
            leg.stops.getOrNull(leg.stops.lastIndex - (progress.stopsRemaining ?: 0))
                ?.takeIf { it.id == previous }?.let { return StopState.Departing(it) }
        }
        if (held is StopState.Departing && held.s.id != previous && velocity != null) return StopState.Moving
        return held
    }

    /** Le bandeau, le compteur et la carte décrivent le même arrêt, même si l'horaire a déjà avancé. */
    private fun align(progress: TripProgress, leg: Leg, stop: StopTime, estimated: Boolean) {
        val index = leg.stops.indexOfFirst { it.id == stop.id }
        if (index !in 0 until leg.stops.lastIndex) return
        progress.speed = 0.0
        if (estimated || progress.positionIsEstimated) {
            TripTracker.onTrack(stop.coordinate, leg.path)?.let { progress.position = it }
            progress.positionIsEstimated = true
        }
        progress.upcomingStops = leg.stops.drop(index + 1)
        progress.nextStop = progress.upcomingStops.first()
        progress.stopsRemaining = progress.upcomingStops.size
    }
}
