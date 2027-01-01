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
    private var platformFix: Stillness.Fix? = null
    private var underway: Stillness.Fix? = null
    private data class TrackObservation(val fix: Stillness.Fix, val passage: Date)
    private var alongTrack: TrackObservation? = null
    private var railMoving: Date? = null
    private var speedStart: Stillness.Fix? = null
    private var speedEnd: Stillness.Fix? = null
    private var railSpeeds = 0
    private var pushStart: Date? = null
    private var lastPush = Date.distantPast
    private var pushSamples = 0

    /** Un métro peut disparaître du tableau dès son entrée en station. Laisser le temps de
     * détecter le départ avant d'adopter l'horaire de la rame suivante. */
    fun awaitingDeparture(leg: Leg, now: Date, candidate: Date): Boolean {
        val seen = platformFix ?: return false
        return leg.line?.mode == TransitMode.metro && legID == leg.id &&
            now - seen.at in 0.0..35.0 && now - planned in -15.0..45.0 && candidate > now + 60
    }

    fun reset() {
        legID = null
        heldSince = null
        lastHold = Date.distantPast
        lastRide = Date.distantPast
        fixes.clear()
        platformFix = null
        underway = null
        alongTrack = null
        railMoving = null
        speedStart = null
        speedEnd = null
        railSpeeds = 0
        pushStart = null
        lastPush = Date.distantPast
        clearPlatform()
    }

    private fun clearPlatform() {
        platformSince = null
        movingSince = null
        uncertainAt = Date.distantPast
        nearAt = Date.distantPast
    }

    /** En tunnel, deux mesures réseau distinctes dans le sens du trajet peuvent précéder le retour du GPS. */
    private fun railDeparture(leg: Leg, now: Date, fix: Stillness.Fix?, walking: Boolean): Date? {
        val mode = leg.line?.mode ?: return null
        if (mode != TransitMode.rer && mode != TransitMode.train && mode != TransitMode.metro) return null
        val origin = leg.stops.first().coordinate ?: return null
        val next = leg.stops[1].coordinate ?: return null
        if (walking) {
            underway = null
            platformFix = null
            return null
        }
        if (fix == null || fix.accuracy !in 0.0..125.0 || now - fix.at !in 0.0..14.0) return null
        val distance = origin.distance(fix.coordinate)
        if (distance <= mode.atStopTolerance + 35) {
            underway = null
            if (fix.accuracy <= 50 || platformFix?.let { it.coordinate.distance(fix.coordinate) < 30 } == true)
                platformFix = fix
            return null
        }
        val platform = platformFix ?: return null
        val span = origin.distance(next)
        val left = next.distance(fix.coordinate)
        val early = if (mode == TransitMode.metro) 180 else 900
        if (fix.at - platform.at !in 10.0..150.0 || leg.departure > now + early ||
            distance < maxOf(400.0, 4 * fix.accuracy) || span - left < 300 ||
            distance + left > span * 1.15 + 100
        ) {
            underway = null
            return null
        }
        val first = underway
        if (first == null || fix.at - first.at > 25) {
            underway = fix
            return null
        }
        if (fix.at - first.at < 5) return null
        val run = (leg.stops[1].arrival - leg.departure).coerceIn(30.0, 300.0)
        return maxOf(platform.at, first.at - run * (distance / span).coerceAtMost(1.0))
    }

    /** Sortie d'une gare couverte. La vitesse peut être utilisable avant que la position ne soit précise.
     * Il faut avoir attendu sur ce quai et observer plusieurs mesures distinctes dans le sens du trajet. */
    private fun regionalDeparture(
        leg: Leg, now: Date, fix: Stillness.Fix?, speed: Double?, uncertainty: Double?, walking: Boolean,
    ): Date? {
        val from = leg.boardingStop?.coordinate ?: return null
        val next = leg.stops[1].coordinate ?: return null
        if (walking || fix == null || speed == null || speed !in 7.0..40.0 || uncertainty == null ||
            uncertainty !in 0.0..2.5 || fix.accuracy !in 0.0..80.0 || now - fix.at !in 0.0..5.0
        ) {
            speedStart = null
            return null
        }
        val last = speedEnd
        if (last != null && fix.at <= last.at) return null
        if (speedStart == null || last == null || fix.at - last.at > 4) {
            speedStart = fix
            railSpeeds = 0
        }
        speedEnd = fix
        railSpeeds++
        val first = speedStart ?: return null
        if (railSpeeds < 3 || fix.at - first.at < 1.5 || first.coordinate.distance(from) > 160 ||
            from.distance(fix.coordinate) < first.coordinate.distance(from) + 25 ||
            next.distance(fix.coordinate) >= next.distance(first.coordinate) ||
            fixes.count { first.at - it.at in 5.0..45.0 && it.accuracy <= 30 && it.coordinate.distance(from) <= 90 } < 3
        ) return null
        return first.at - (speed / TransitMode.rer.typicalAcceleration).coerceIn(5.0, 30.0)
    }

    /** À la sortie d'un tunnel, le premier point peut être décalé ou provenir de l'ancienne
     * ligne. Deux positions successives doivent progresser sur le tracé de la nouvelle rame. */
    private fun trackDeparture(
        journey: Journey, index: Int, now: Date, fix: Stillness.Fix?, speed: Double?, course: Double?, walking: Boolean,
    ): Date? {
        val mode = journey.legs[index].line?.mode ?: return null
        val limit = SensorStopCheck.highestSpeed(mode)
        if (walking || fix == null || now - fix.at !in 0.0..5.0 || speed == null || speed !in 5.0..limit) {
            alongTrack = null
            return null
        }
        val first = alongTrack
        if (first != null && fix.at <= first.fix.at) return null
        val detected = OnBoard.detect(journey, fix.coordinate, course, speed, fix.at, index)
        if (detected?.legIndex != index) {
            alongTrack = null
            return null
        }
        val passage = fix.at - detected.delta
        if (first != null) {
            val dt = fix.at - first.fix.at
            if (dt < 1.5) return null
            val distance = fix.coordinate.distance(first.fix.coordinate)
            if (dt <= 12 && passage > first.passage &&
                distance >= maxOf(12.0, first.fix.accuracy, fix.accuracy) &&
                distance <= limit * dt + fix.accuracy
            ) return journey.legs[index].departure + detected.delta
        }
        alongTrack = TrackObservation(fix, passage)
        return null
    }

    /** Aucun recalage sans mesure fiable. Les mesures d'un quai ne passent pas à la correspondance. */
    fun adjust(
        journey: Journey, progress: TripProgress, now: Date, boarded: Set<String>,
        fix: Stillness.Fix?, speed: Double?, walkingSeconds: Double,
        motion: TrainMotionPhase, departures: List<Departure> = emptyList(),
        speedAccuracy: Double? = null, push: Double? = null, course: Double? = null, onBoarding: (String) -> Unit = {},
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
        // Une navette peut partir pendant la marche prévue. Le GPS reste parfois figé sur le quai.
        // Exiger une attente localisée puis une poussée soutenue, sans pas ni vitesse incompatible.
        val shortRide = mode == TransitMode.other || mode == TransitMode.metro && leg.stops.size == 2
        if (shortRide && index >= 0 && distance != null && distance <= mode.atStopTolerance + 35 &&
            now - planned in -240.0..180.0 && walkingSeconds == 0.0 && (speed ?: 0.0) < 1 &&
            fixes.count { now - it.at in 5.0..45.0 && it.coordinate.distance(recent.coordinate) <= 25 } >= 3
        ) {
            if ((push ?: 0.0) >= 0.24) {
                if (pushStart == null || now - lastPush > 4 || now - (pushStart ?: now) > 18) {
                    pushStart = now
                    pushSamples = 0
                }
                if (now - lastPush >= 0.5) pushSamples++
                lastPush = now
            }
            val began = pushStart
            if (began != null && pushSamples >= 3 && motion == TrainMotionPhase.moving && now - lastPush <= 1.5 &&
                lastPush - began in 3.0..18.0
            ) {
                onBoarding(leg.id)
                return journey.departed(index, 0, began)
            }
        } else {
            pushStart = null
            lastPush = Date.distantPast
        }
        val regional = mode == TransitMode.rer || mode == TransitMode.train
        val earlyRail = regional && now - planned >= -900.0
        if (riding || progress.phase == TripProgress.Phase.waiting || earlyRail) {
            val departure = railDeparture(leg, now, fix, walkingSeconds > 0)
                ?: if (earlyRail) regionalDeparture(leg, now, fix, speed, speedAccuracy, walkingSeconds > 0) else null
            val detected = departure ?: if (earlyRail && index >= 0)
                trackDeparture(journey, index, now, recent, speed, course, walkingSeconds > 0) else null
            if (detected != null) {
                onBoarding(leg.id)
                return journey.departed(index, 0, detected)
            }
            // À la sortie d'un quai couvert, la dernière vitesse GPS peut rester à zéro.
            // Exiger une attente localisée, un mouvement durable et une perte effective de précision.
            val platform = platformFix
            if (regional && platform != null &&
                now - platform.at <= 35 && walkingSeconds == 0.0 && motion == TrainMotionPhase.moving &&
                now - planned >= -45.0
            ) {
                val since = railMoving ?: now
                railMoving = since
                val wasStill = fixes.count { it.at <= since && since - it.at <= 35 &&
                    it.coordinate.distance(platform.coordinate) < 30 } >= 3
                if (now - since >= 10 && wasStill && fix != null && fix.accuracy > 50 &&
                    now - fix.at <= 12 && fix.at > since && fix.coordinate.distance(platform.coordinate) <= 150
                ) {
                    onBoarding(leg.id)
                    return journey.departed(index, 0, since)
                }
            } else railMoving = null
        }
        // Une marche d'accès peut chevaucher un départ avancé. Une attente immobile et localisée
        // sur le quai met fin à la marche, sans présumer que le voyageur est monté.
        if (progress.phase == TripProgress.Phase.walking && !progress.afterTransit && !mode.sharesTheRoad &&
            progress.legEnd <= now + 120 && distance != null && distance <= mode.atStopTolerance &&
            motion == TrainMotionPhase.stopped && walkingSeconds == 0.0 && (speed ?: 0.0) < 1 &&
            Stillness.isStill(fixes, now, window = 15.0)
        ) {
            heldSince = now
            lastHold = now
            return journey.departed(index, 0, maxOf(leg.departure, now + 15)).pullEarlierLegs(index, now)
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
        val stillOnPlatform = holding && platformFix?.let { last ->
            now - last.at <= 45 && fix != null && now - fix.at in 0.0..14.0 && fix.accuracy <= 80 &&
                last.coordinate.distance(fix.coordinate) <= 35 && motion != TrainMotionPhase.moving
        } == true
        val near = distance != null && distance <= mode.atStopTolerance + 60
        val gps = speed?.takeIf { recent != null }
        val still = if (gps != null) gps < 1 else Stillness.isStill(fixes, now)
        val weakAtStop = recent == null && fix != null && now - fix.at in 0.0..14.0 &&
            fix.accuracy in 50.0..180.0 && (speed ?: 0.0) < 2 && motion != TrainMotionPhase.moving &&
            fixes.any { now - it.at in 0.0..60.0 && it.coordinate.distance(fix.coordinate) < 110 &&
                (leg.boardingStop?.coordinate?.distance(it.coordinate) ?: Double.MAX_VALUE) <= mode.atStopTolerance + 30 }
        val standing = mode.sharesTheRoad && (recent != null && still && lastRide < planned - 60 ||
            weakAtStop && holding && now - lastRide > 5)
        if (now >= maxOf(leg.stops[1].arrival, planned + 60) && !standing) return journey
        val waiting = when {
            walkingSeconds >= 6 -> true
            near && still || standing || stillOnPlatform && gps == null -> true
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
        }.minOfOrNull { it.time }?.takeUnless { awaitingDeparture(leg, now, it) }
        val target = minOf(until, maxOf(next ?: now, now + 15), now + if (mode.isFrequent) 600 else 300)
        if (target <= leg.departure) return journey
        return journey.departed(index, 0, target)
    }
}
