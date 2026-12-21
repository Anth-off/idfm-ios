package com.anthoff.ligne.core

/** Retient le départ si le téléphone est encore à l'arrêt de montée, comme le guidage iPhone. */
class BoardingGuard {
    private var legID: String? = null
    private var planned = Date.distantPast
    private var heldSince: Date? = null
    private var lastHold = Date.distantPast
    private var lastRide = Date.distantPast
    private val fixes = mutableListOf<Stillness.Fix>()

    fun reset() {
        legID = null
        heldSince = null
        lastHold = Date.distantPast
        lastRide = Date.distantPast
        fixes.clear()
    }

    /** Aucun recalage sans mesure fiable. Les mesures d'un quai ne passent pas à la correspondance. */
    fun adjust(
        journey: Journey, progress: TripProgress, now: Date, boarded: Set<String>,
        fix: Stillness.Fix?, speed: Double?, walkingSeconds: Double,
        motion: TrainMotionPhase, departures: List<Departure> = emptyList(),
    ): Journey {
        val riding = progress.phase == TripProgress.Phase.riding
        val leg = (if (riding) progress.leg else progress.nextTransitLeg) ?: return journey
        if (leg.stops.size < 2 || leg.id in boarded) return journey
        if (leg.id != legID) {
            reset()
            legID = leg.id
            planned = leg.departure
        }
        val mode = leg.line?.mode ?: TransitMode.other
        val recent = fix?.takeIf { it.accuracy <= 50 && now - it.at in 0.0..14.0 }
        if (recent != null && recent.at != fixes.lastOrNull()?.at) {
            fixes.removeAll { now - it.at > 45 }
            fixes += recent
            if (speed != null && speed >= 3) lastRide = recent.at
        }
        val holding = heldSince != null && now - lastHold < 60
        if (!riding && !(holding && progress.phase == TripProgress.Phase.waiting && leg.departure < now + 6)) return journey
        if (heldSince == null) planned = leg.departure
        val near = recent != null && leg.stops.first().coordinate?.let {
            recent.coordinate.distance(it) <= mode.atStopTolerance + 60
        } == true
        val gps = speed?.takeIf { recent != null }
        val still = if (gps != null) gps < 1 else Stillness.isStill(fixes, now)
        val standing = mode.sharesTheRoad && recent != null && still && lastRide < planned - 60
        if (now >= maxOf(leg.stops[1].arrival, planned + 60) && !standing) return journey
        val waiting = when {
            walkingSeconds >= 6 -> true
            near && still || standing -> true
            motion == TrainMotionPhase.moving || (gps ?: 0.0) >= 2.5 -> false
            near && gps != null -> true
            else -> motion == TrainMotionPhase.stopped
        }
        if (!waiting) return journey
        if (now - lastHold > 90) heldSince = now
        lastHold = now
        val maxWait = when {
            mode.isFrequent -> 360.0
            mode.sharesTheRoad && (near || standing) -> 900.0
            else -> 120.0
        }
        val until = (heldSince ?: now) + maxWait
        if (now >= until) return journey
        val next = departures.filter {
            it.time >= now - 30 && Realtime.sameDirection(leg.line, it) && (it.isRealtime || !mode.sharesTheRoad)
        }.minOfOrNull { it.time }
        val target = minOf(until, maxOf(next ?: now, now + 15), now + if (mode.isFrequent) 600 else 300)
        if (target <= leg.departure) return journey
        return journey.departed(journey.legs.indexOfFirst { it.id == leg.id }, 0, target)
    }
}
