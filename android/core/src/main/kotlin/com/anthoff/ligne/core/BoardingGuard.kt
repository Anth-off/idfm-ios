package com.anthoff.ligne.core

/** Retient le départ si le téléphone est encore à l'arrêt de montée, comme le guidage iPhone. */
class BoardingGuard {
    private var legID: String? = null
    private var planned = Date.distantPast
    private var heldSince: Date? = null
    private var lastHold = Date.distantPast
    private var lastRide = Date.distantPast
    private val fixes = mutableListOf<Stillness.Fix>()
    private var platformSince: Date? = null
    private var movingSince: Date? = null
    private var uncertainAt = Date.distantPast
    private var nearAt = Date.distantPast

    fun reset() {
        legID = null
        heldSince = null
        lastHold = Date.distantPast
        lastRide = Date.distantPast
        fixes.clear()
        clearPlatform()
    }

    private fun clearPlatform() {
        platformSince = null
        movingSince = null
        uncertainAt = Date.distantPast
        nearAt = Date.distantPast
    }

    /** Aucun recalage sans mesure fiable. Les mesures d'un quai ne passent pas à la correspondance. */
    fun adjust(
        journey: Journey, progress: TripProgress, now: Date, boarded: Set<String>,
        fix: Stillness.Fix?, speed: Double?, walkingSeconds: Double,
        motion: TrainMotionPhase, departures: List<Departure> = emptyList(),
        speedAccuracy: Double? = null, onBoarding: (String) -> Unit = {},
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
        val index = journey.legs.indexOfFirst { it.id == leg.id }
        val distance = recent?.let { f -> leg.boardingStop?.coordinate?.distance(f.coordinate) }
        // Une marche d'accès peut chevaucher un départ avancé. Une attente immobile et localisée
        // sur le quai met fin à la marche, sans présumer que le voyageur est monté.
        if (progress.phase == TripProgress.Phase.walking && !progress.afterTransit && !mode.sharesTheRoad &&
            leg.departure <= now && progress.legEnd <= now + 120 && distance != null && distance <= mode.atStopTolerance &&
            motion == TrainMotionPhase.stopped && walkingSeconds == 0.0 && (speed ?: 0.0) < 1 &&
            Stillness.isStill(fixes, now, window = 15.0)
        ) {
            heldSince = now
            lastHold = now
            return journey.departed(index, 0, now + 15).pullEarlierLegs(index, now)
        }

        // À la correspondance, un GPS qui se dégrade peut rester figé à zéro pendant le démarrage.
        // Il faut avoir vu l'attente, puis un mouvement continu, sans pas ni manipulation du téléphone.
        if (distance != null && distance <= mode.atStopTolerance + 35) nearAt = recent.at
        if (progress.phase == TripProgress.Phase.waiting && progress.afterTransit &&
            (mode == TransitMode.metro || mode == TransitMode.other) && leg.departure <= now + 180 &&
            walkingSeconds == 0.0 && now - nearAt <= 14 && (distance == null || distance <= mode.atStopTolerance + 35) &&
            motion != TrainMotionPhase.unknown
        ) {
            if (recent == null || recent.accuracy > 25 || (speedAccuracy ?: 0.0) > 2.5) uncertainAt = now
            if (motion == TrainMotionPhase.stopped) {
                if (movingSince != null) clearPlatform()
                if (platformSince == null) platformSince = now
            } else {
                val since = platformSince
                val movement = movingSince ?: now
                movingSince = movement
                if (since != null && movement - since >= 5 && now - movement >= 6 &&
                    uncertainAt >= movement - 12 && now - uncertainAt <= 20
                ) {
                    clearPlatform()
                    onBoarding(leg.id)
                    return journey.departed(index, 0, movement)
                }
            }
        } else clearPlatform()

        val holding = heldSince != null && now - lastHold < 60
        if (!riding && !(holding && progress.phase == TripProgress.Phase.waiting && leg.departure < now + 6)) return journey
        if (heldSince == null) planned = leg.departure
        val near = distance != null && distance <= mode.atStopTolerance + 60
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
        return journey.departed(index, 0, target)
    }
}
