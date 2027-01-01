package com.anthoff.ligne.core

/** Réunit les trois preuves d'arrêt du guidage. Les repères de calibrage restent indépendants. */
class StationGuidance {
    private data class Confirmation(val stop: String, val at: Date)
    private var manual: Confirmation? = null
    private var legID: String? = null
    private var lastDocked: String? = null
    private var dockedSince = Date.distantPast
    private var lastDockedAt = Date.distantPast
    private var lastSensedAt = Date.distantPast
    private var platformFix: Stillness.Fix? = null
    private var brakingFix: Stillness.Fix? = null
    private var passed: PassedStop? = null
    private var approaching: Confirmation? = null
    private var terminalSince: Date? = null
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
        lastSensedAt = Date.distantPast
        platformFix = null
        brakingFix = null
        passed = null
        approaching = null
        terminalSince = null
    }

    /** Le voyageur a choisi « Je suis à… ». Le dernier arrêt est traité comme une descente. */
    fun confirm(leg: Leg, index: Int, now: Date) {
        val sameDock = legID == leg.id && lastDocked == leg.stops.getOrNull(index)?.id &&
            now - lastDockedAt in 0.0..10.0 && index in 1 until leg.stops.lastIndex
        // Répéter une correction sur le même quai ne doit pas faire oublier la durée de l'arrêt.
        if (sameDock) hold.reset() else reset()
        brakingFix = null
        if (index !in 0 until leg.stops.lastIndex) return
        legID = leg.id
        manual = Confirmation(leg.stops[index].id, now)
        if (index > 0) passed = PassedStop(leg.id, leg.stops[index].id)
    }

    /** À quai, les capteurs peuvent sentir le voyageur bouger ou le GPS donner une pointe de vitesse isolée. */
    private fun stillOnPlatform(
        now: Date, point: Coordinate?, accuracy: Double?, velocity: Double?, motion: TrainMotionPhase, motionSince: Date?,
    ): Boolean {
        val anchor = platformFix ?: return false
        val prolonged = now - dockedSince >= 45
        val window = if (prolonged) 25.0 else 6.0
        if (now - anchor.at !in 0.0..window) return false
        if (point == null) return prolonged &&
            (motion != TrainMotionPhase.moving || motionSince == null || now - motionSince < 8)
        val radius = if (prolonged) (anchor.accuracy + (accuracy ?: 0.0)).coerceIn(35.0, 45.0) else 15.0
        if (point.distance(anchor.coordinate) > radius) return false
        // Une seule vitesse aberrante avec une position inchangée ne fait pas quitter le quai.
        val threshold = if (motion == TrainMotionPhase.stopped) 6.0 else 4.0
        if (now - anchor.at <= 3 && (velocity ?: 0.0) < threshold && point.distance(anchor.coordinate) < 10) return true
        if (prolonged) return (velocity ?: 0.0) < 3 || now - anchor.at <= 6 || point.distance(anchor.coordinate) < 15
        return (velocity ?: 0.0) < 3 && (motion != TrainMotionPhase.moving || motionSince == null || now - motionSince < 5)
    }

    /** En fin de freinage, le GPS peut dériver de côté ou vers l'arrière. Conserver brièvement
     * le quai jusqu'à une vitesse fiable ou une progression nette vers la gare suivante. */
    private fun brakingStop(
        leg: Leg, now: Date, position: Coordinate?, accuracy: Double?, fixAt: Date?,
        speed: Double?, speedAccuracy: Double?,
    ): StopTime? {
        val anchor = brakingFix ?: return null
        if (now - anchor.at !in 0.0..25.0 || fixAt == null || now - fixAt !in 0.0..5.0 ||
            position == null || accuracy == null || accuracy !in 0.0..120.0 ||
            speed != null && (GPSSpeed.lowest(speed, speedAccuracy) >= 2.0 ||
                speed < 0.8 && (speedAccuracy ?: 0.0) <= 1.5 && accuracy <= 25)
        ) return null
        val index = leg.stops.indexOfFirst { it.id == lastDocked }
        if (index !in 1 until leg.stops.lastIndex) return null
        val next = leg.stops[index + 1].coordinate ?: return null
        val advance = anchor.coordinate.distance(next) - position.distance(next)
        return leg.stops[index].takeIf {
            advance <= maxOf(25.0, accuracy) && anchor.coordinate.distance(position) <= 25 + 2 * accuracy
        }
    }

    fun update(
        progress: TripProgress, now: Date, position: Coordinate?, accuracy: Double?,
        speed: Double?, speedAccuracy: Double?, fixAt: Date?,
        motion: TrainMotionPhase, motionSince: Date?, observed: StopTime?, metro: StopState? = null,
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
        val mode = leg.line?.mode
        val braking = brakingStop(leg, now, position, accuracy, fixAt, speed, speedAccuracy)
        if (braking != null && (metro == null || metro == StopState.Moving)) {
            lastDockedAt = now
            align(progress, leg, braking, true)
            return StopState.Docked(braking)
        }
        brakingFix = null
        if (metro != null && (mode == TransitMode.metro || mode == TransitMode.rer || mode == TransitMode.train)) {
            approaching = null
            // Le suivi souterrain a lui aussi été recalé sur l'arrêt choisi manuellement.
            if (metro !is StopState.Docked || metro.s.id != correction?.stop) manual = null
            hold.reset()
            platformFix = null
            if (metro is StopState.Docked) {
                lastDocked = metro.s.id
                lastDockedAt = now
                passed = PassedStop(leg.id, metro.s.id)
                align(progress, leg, metro.s, true)
            }
            return metro
        }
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
            val early = if (point != null && now - motionSince >= 5) 90.0 else 30.0
            val candidate = nearby?.takeIf {
                it > 0 && it >= floor && it in next - 1..next && now - leg.stops[it].arrival in -early..90.0
            }
            if (candidate != null) leg.stops[candidate] else observed?.takeIf { s ->
                val index = leg.stops.indexOfFirst { it.id == s.id }
                index > 0 && index >= floor && (nearby == null || nearby == index)
            }
        } else null
        val sameObservation = velocity == null && motion == TrainMotionPhase.unknown &&
            now - lastSensedAt in 0.0..7.0 && (observed == null || observed.id == lastDocked)
        // À la sortie d'un quai, ignorer une pointe de vitesse imprécise tant que le point reste fixe.
        val noisySpeed = leg.line?.mode == TransitMode.metro && velocity != null && velocity < 4 &&
            (speedAccuracy ?: 0.0) >= 1.5 && point != null && platformFix?.let {
                now - it.at in 0.0..5.0 && point.distance(it.coordinate) < 12
            } == true
        val stable = if (sameObservation || noisySpeed || stillOnPlatform(now, point, accuracy, velocity, motion, motionSince)) {
            leg.stops.firstOrNull { it.id == lastDocked }
        } else null
        val state = when {
            confirmed && chosen != null -> StopState.Docked(chosen)
            stable != null -> StopState.Docked(stable)
            sensed != null -> StopState.Docked(sensed)
            raw is StopState.Docked && (leg.stops.indexOfFirst { it.id == raw.s.id } < floor ||
                velocity != null && GPSSpeed.isClearlyMoving(velocity, speedAccuracy)) -> StopState.Moving
            else -> raw
        }
        // Sur une seule interstation, le GPS peut sauter d'un quai à l'autre avec une vitesse
        // constamment nulle. Laisser le freinage se terminer avant d'afficher « À quai ».
        val end = leg.alightingStop
        if (mode == TransitMode.metro && leg.stops.size == 2 && state is StopState.Docked &&
            state.s.id == end?.id && state.s.id != lastDocked && motion != TrainMotionPhase.stopped
        ) {
            val began = terminalSince ?: now.also { terminalSince = it }
            if (now - began < 12) return StopState.Arriving(state.s)
        } else terminalSince = null
        val held = hold.apply(state, leg, now, point, accuracy, velocity, speedAccuracy,
            if (stable != null) TrainMotionPhase.stopped else motion, motionSince)
        if (held is StopState.Docked) {
            approaching = null
            if (held.s.id != lastDocked || now - lastDockedAt > 10) dockedSince = now
            if (held.s.id != lastDocked) platformFix = null
            if ((mode == TransitMode.rer || mode == TransitMode.train) && !confirmed &&
                point != null && accuracy != null && accuracy <= 35 && fixAt != null &&
                velocity != null && raw is StopState.Docked && raw.s.id == held.s.id
            ) brakingFix = Stillness.Fix(point, accuracy, fixAt)
            lastDocked = held.s.id
            lastDockedAt = now
            align(progress, leg, held.s, confirmed || sensed != null)
            // Le quai peut être reconnu avant que la projection sur le tracé ne franchisse l'arrêt.
            if (velocity != null && raw is StopState.Docked && held.s.id == raw.s.id) {
                if (!confirmed) passed = TripTracker.passedStop(progress, point, accuracy, passed) ?: passed
                if (velocity < 0.8 && point != null && accuracy != null && fixAt != null) {
                    platformFix = Stillness.Fix(point, accuracy, fixAt)
                }
            }
            if (sensed != null && held.s == sensed) {
                lastSensedAt = now
                if (point != null) passed = PassedStop(leg.id, held.s.id)
            }
            return held
        }
        lastSensedAt = Date.distantPast
        platformFix = null
        // Au redémarrage, l'horaire peut encore annoncer l'arrivée à la gare que l'on quitte.
        val previous = lastDocked
        // Le quai de descente n'est jamais un nouveau départ de cette section.
        if (end != null && previous == end.id && now - lastDockedAt in 0.0..12.0 &&
            (velocity ?: 0.0) < 3 && (held.stop == null || held.stop?.id == end.id)
        ) {
            progress.speed = 0.0
            return StopState.Docked(end)
        }
        if (end != null && held.stop?.id == end.id &&
            (held is StopState.Departing || previous == end.id)
        ) return StopState.Arriving(end)
        // Pendant le freinage, le signal peut disparaître brièvement ou dépasser le centre du quai.
        // Conserver l'approche déjà annoncée sans pour autant confirmer l'arrêt.
        if (mode == TransitMode.metro || mode == TransitMode.rer || mode == TransitMode.train) {
            val approach = approaching
            if (held is StopState.Arriving && held.s.id != previous) {
                approaching = Confirmation(held.s.id, now)
            } else if (approach != null && now - approach.at in 0.0..8.0 && recent && position != null &&
                (held == StopState.Moving || held is StopState.Departing && held.s.id == approach.stop)) {
                val stop = leg.stops.firstOrNull { it.id == approach.stop }
                if (stop?.coordinate != null && position.distance(stop.coordinate) <= mode.approachRadius) {
                    return StopState.Arriving(stop)
                }
            }
        }
        if (previous != null && held is StopState.Arriving && held.s.id == previous) {
            return StopState.Departing(held.s)
        }
        if (previous != null && now - lastDockedAt <= 10 && held == StopState.Moving && motion == TrainMotionPhase.moving &&
            motionSince != null && now - motionSince in 0.0..10.0
        ) {
            leg.stops.getOrNull(leg.stops.lastIndex - (progress.stopsRemaining ?: 0))
                ?.takeIf { it.id == previous }?.let { return StopState.Departing(it) }
        }
        if (held is StopState.Departing && (held.s.id != previous && velocity != null ||
                held.s.id == previous && now - lastDockedAt > 30)) return StopState.Moving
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
