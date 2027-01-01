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

    fun justLeft(now: Date) = departed >= 0 && now - departure in 0.0..75.0

    fun confirm(leg: Leg, stop: Int, now: Date) {
        legID = leg.id
        dock = stop
        since = now
        pushSince = null
        candidate = -1
        leaving = null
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
            if (!left && !started && !sustained) return StopState.Docked(at)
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
