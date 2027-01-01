package com.anthoff.ligne.core

/** En souterrain, des positions réseau concordantes peuvent lever le doute entre quai et pleine voie.
 * Les terminus et les positions ambiguës restent du ressort du suivi habituel. */
class RegionalPlatforms {
    private var legID: String? = null
    private var candidate = -1
    private var first = Date.distantPast
    private var latest = Date.distantPast
    private var seen = 0
    private var centered = false
    private var leaving: Date? = null
    private var departed = -1
    private var departure = Date.distantPast
    private var since = Date.distantPast
    private var dock = -1
    private var pushSince: Date? = null
    private var lastPush = Date.distantPast
    private var anchor: Stillness.Fix? = null
    private var stationary = false
    private var forward: Stillness.Fix? = null

    fun justLeft(now: Date) = departed >= 0 && now - departure in 0.0..75.0

    fun confirm(leg: Leg, stop: Int, now: Date) {
        legID = leg.id
        dock = stop
        since = now
        pushSince = null
        candidate = -1
        leaving = null
        anchor = null
        stationary = false
        forward = null
    }

    /** Dans une grande gare, le téléphone peut avancer le long du quai tout en restant
     * dans le rayon de la station. Exiger une pause puis deux mesures vers le prochain arrêt. */
    private fun movingForward(leg: Leg, point: Stillness.Fix, distance: Double): Boolean {
        if (point.accuracy > 35 || point.at < since) return false
        val next = leg.stops.getOrNull(dock + 1)?.coordinate ?: return false
        val start = anchor
        if (start == null) {
            if (distance <= 110) anchor = point
            return false
        }
        val advance = start.coordinate.distance(next) - point.coordinate.distance(next)
        if (advance < maxOf(40.0, start.accuracy + point.accuracy)) {
            if (point.at - start.at >= 10 && start.coordinate.distance(point.coordinate) <= 25) stationary = true
            forward = null
            return false
        }
        if (!stationary) return false
        val previous = forward
        if (previous == null || point.at - previous.at > 20) {
            forward = point
            return false
        }
        val elapsed = point.at - previous.at
        if (elapsed < 3) return false
        val gain = previous.coordinate.distance(next) - point.coordinate.distance(next)
        return advance >= 90 && gain >= maxOf(25.0, 3 * elapsed)
    }

    fun update(
        leg: Leg, now: Date, fix: Stillness.Fix?, motion: TrainMotionPhase, motionSince: Date?, push: Double? = null,
    ): StopState? {
        val mode = leg.line?.mode
        if (mode != TransitMode.rer && mode != TransitMode.train) return null
        if (legID != leg.id) {
            legID = leg.id
            candidate = -1
            dock = -1
            departed = -1
            departure = Date.distantPast
            latest = Date.distantPast
            leaving = null
        }
        val point = fix?.takeIf { now - it.at in 0.0..14.0 && it.accuracy in 0.0..200.0 }
        val station = point?.let { StationFixTracker.station(it.coordinate, it.accuracy, leg) }
        if (point != null && point.at > latest) {
            val distance = station?.let { leg.stops[it].coordinate?.distance(point.coordinate) }
            if (dock < 0 && station != null && station in 1 until leg.stops.lastIndex && station > departed &&
                kotlin.math.abs(now - leg.stops[station].arrival) < 180 &&
                distance != null && distance <= 110
            ) {
                if (candidate != station || point.at - latest > 20 || point.at - first > 45) {
                    candidate = station
                    first = point.at
                    seen = 0
                    centered = true
                }
                seen++
                centered = centered && distance <= 80
                // Deux positions espacées au centre du même quai suffisent près de l'heure attendue.
                // Les mesures très imprécises entre ces deux points ne comptent pas comme observations.
                val sparse = seen == 2 && centered && kotlin.math.abs(now - leg.stops[station].arrival) <= 45
                if ((seen >= 3 || sparse) && point.at - first >= 12) confirm(leg, station, now)
            } else if (station != candidate) candidate = -1
            latest = point.at
        }
        val at = leg.stops.getOrNull(dock)
        if (at != null && now - since < 150 && now - maxOf(latest, since) <= 30) {
            val distance = point?.let { at.coordinate?.distance(it.coordinate) }
            val away = distance != null && distance > point.accuracy + 130
            if (!away) leaving = null
            val left = if (away) {
                val began = leaving ?: point.at.also { leaving = it }
                point.at - began >= 5 || distance > point.accuracy + 600
            } else false
            val started = motion == TrainMotionPhase.moving && motionSince != null &&
                motionSince > since && now - motionSince >= 5 && now - since >= 12
            // Après une attente confirmée, la poussée peut être plus discrète que le freinage.
            val impulse = if (station == dock) 0.10 else 0.18
            if (now - since >= 20 && point != null && point.accuracy > 35 &&
                (station == dock || motion == TrainMotionPhase.moving && distance != null && distance <= point.accuracy) &&
                (push ?: 0.0) >= impulse
            ) {
                if (pushSince == null || now - lastPush > 2) pushSince = now
                lastPush = now
            } else pushSince = null
            val sustained = pushSince?.let { now - it >= 1.8 } == true
            val progressed = point != null && distance != null && movingForward(leg, point, distance)
            if (!left && !started && !sustained && !progressed) return StopState.Docked(at)
            departed = dock
            departure = now
        }
        dock = -1
        if (departed >= 0 && now - departure < 10) return StopState.Departing(leg.stops[departed])
        if (justLeft(now) && (station == departed || station == null)) return StopState.Moving
        // Un arrêt net des capteurs loin des quais n'autorise ni un recalage ni une alerte de descente.
        if (point != null && leg.stops.all {
                (it.coordinate?.distance(point.coordinate) ?: 0.0) > point.accuracy + 130
            }) return StopState.Moving
        return null
    }
}
