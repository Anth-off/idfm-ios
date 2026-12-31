package com.anthoff.ligne.core

/** Relie les positions réseau aux mouvements du métro lorsque le GPS se perd.
 * Une position d'antenne peut rester figée ou désigner la station d'après.
 * Elle autorise une recherche autour du prochain arrêt, jamais un saut de station. */
class MetroTunnel {
    data class Segment(val from: Int, val elapsed: Double, val duration: Double)

    var state: StopState? = null
        private set
    var segment: Segment? = null
        private set
    private var runningRatio = 1.0
    private var line: String? = null
    private var station = 0
    private var arrival: Date? = null
    private var departure: Date? = null
    private var lastQuiet = Date.distantPast
    private var lastSample = Date.distantPast
    private var lastPulse = Date.distantPast
    private var quietSince: Date? = null
    private var brakingAt: Date? = null
    private var peak = 0.0
    private var lastGPS = Date.distantPast
    private var lastFix = Date.distantPast
    private var nearby: Int? = null
    private var firstSeen = Date.distantPast
    private var sightings = 0
    private var clearAt = Date.distantPast
    private var firstDistance = Double.POSITIVE_INFINITY
    private var closeSince: Date? = null
    private var lastEvidence = Date.distantPast

    fun reset() {
        line = null
        state = null
        segment = null
        runningRatio = 1.0
        station = 0
        arrival = null
        departure = null
        lastQuiet = Date.distantPast
        lastSample = Date.distantPast
        lastPulse = Date.distantPast
        quietSince = null
        brakingAt = null
        peak = 0.0
        lastGPS = Date.distantPast
        lastFix = Date.distantPast
        nearby = null
        firstSeen = Date.distantPast
        sightings = 0
        clearAt = Date.distantPast
        firstDistance = Double.POSITIVE_INFINITY
        closeSince = null
        lastEvidence = Date.distantPast
    }

    fun confirm(leg: Leg, index: Int, now: Date) {
        reset()
        if (leg.line?.mode != TransitMode.metro || index !in 0 until leg.stops.lastIndex) return
        line = leg.id
        station = index
        arrival = now
        lastFix = now
    }

    /** Un geste ou la marche invalident la poussée. Une accélération prolongée ne compte qu'une fois. */
    private fun impulse(push: Double?, now: Date): Boolean {
        if (push == null || now - lastSample !in 0.0..2.5) {
            lastQuiet = Date.distantPast
            quietSince = null
            brakingAt = null
        }
        lastSample = now
        if (push == null) return false
        if (push <= 0.20 && quietSince == null) quietSince = now
        if (push < 0.16) lastQuiet = now
        if (brakingAt != null) peak = maxOf(peak, push)
        if (push < 0.24 || now - lastQuiet !in 0.0..4.0 || now - lastPulse < 5) return false
        brakingAt = now.takeIf { quietSince?.let { now - it >= 3 } == true }
        peak = push
        quietSince = null
        lastPulse = now
        lastQuiet = Date.distantPast
        return true
    }

    private fun observe(fix: Stillness.Fix, leg: Leg) {
        if (fix.at <= lastFix) return
        val k = StationFixTracker.station(fix.coordinate, fix.accuracy, leg)
        val distance = k?.let { leg.stops[it].coordinate?.distance(fix.coordinate) }
        if (nearby != k || fix.at - lastFix > 20) {
            firstSeen = fix.at
            firstDistance = distance ?: Double.POSITIVE_INFINITY
            sightings = 0
            closeSince = null
            clearAt = Date.distantPast
        }
        lastFix = fix.at
        nearby = k
        if (k == null) return
        sightings++
        if (k in station..station + 2) lastEvidence = fix.at
        if (fix.accuracy <= 120 && distance != null && distance <= 90) {
            if (closeSince == null) closeSince = fix.at
            clearAt = fix.at
        } else closeSince = null
    }

    /** Une position précise sert de relais au moment d'entrer en tunnel. */
    private fun surface(leg: Leg, fix: Stillness.Fix, speed: Double) {
        lastGPS = fix.at
        val k = nearby
        if (k != null && k >= station && k < leg.stops.lastIndex && speed < 1.8 &&
            (leg.stops[k].coordinate?.distance(fix.coordinate) ?: return) <= TransitMode.metro.atStopTolerance
        ) {
            if (k != station || arrival == null && departure == null) {
                station = k
                arrival = fix.at
                departure = null
            }
        }
        val at = arrival ?: return
        if (speed >= 4 && fix.at - at >= 10 &&
            (leg.stops[station].coordinate?.distance(fix.coordinate) ?: return) > 25) {
            departure = if (fix.at - lastPulse in 0.0..10.0 && lastPulse >= at + 10) lastPulse else fix.at
            arrival = null
        }
    }

    /** Null laisse la main au suivi GPS ou au détecteur général. Réservé à une montée déjà établie. */
    fun update(
        route: Journey, index: Int, now: Date, fix: Stillness.Fix?, speed: Double?,
        push: Double?, motion: TrainMotionPhase, walking: Boolean,
    ): Journey? {
        val leg = route.legs.getOrNull(index) ?: return null
        if (line != leg.id) {
            reset()
            line = leg.id
        }
        val stops = leg.stops
        val active = state != null
        state = null
        segment = null
        if (leg.line?.mode != TransitMode.metro || stops.size < 2 || station !in 0 until stops.lastIndex) return null
        val pulse = impulse(if (walking) null else push, now)
        val recent = fix?.takeIf { now - it.at in 0.0..14.0 && it.accuracy in 0.0..150.0 }
        if (recent != null) {
            observe(recent, leg)
            if (speed != null) {
                if (recent.accuracy <= 45) surface(leg, recent, speed) else lastGPS = recent.at
                return null
            }
        }
        if (now - lastGPS < 6 || now - lastEvidence > 90) return null
        val here = stops[station]
        val next = stops[station + 1]
        val final = station + 1 == stops.lastIndex
        val at = arrival
        if (at != null) {
            val elapsed = now - at
            if (elapsed > 90 || now - lastEvidence > 30) return null
            val ahead = nearby == station + 1 && sightings >= 2 && lastFix - firstSeen >= 5 && firstSeen > at
            val leaves = elapsed >= 12 && (pulse || ahead && now - lastFix < 15)
            if (!leaves) {
                state = StopState.Docked(here)
                return if (here.departure <= now + 1) route.departed(index, station, now + 6) else route
            }
            departure = now
            lastEvidence = now
            arrival = null
            state = StopState.Departing(here)
            return route.departed(index, station, now)
        }

        val left = departure ?: leg.departure.takeIf {
            station == 0 && now - it in 0.0..90.0 && nearby == 1
        } ?: return null
        val run = (if (next.baseArrival != null && here.baseDeparture != null) {
            next.baseArrival - here.baseDeparture
        } else next.arrival - here.departure).coerceAtLeast(15.0)
        val elapsed = now - left
        if (elapsed < 0 || elapsed > run + 55) return null
        val expected = left + run
        val near = now - lastFix <= 16 && nearby == station + 1
        val repeated = near && sightings >= 2 && lastFix - firstSeen >= 5
        val close = repeated && closeSince != null && now - clearAt <= 10
        // Une antenne en avance peut couvrir les deux quais. Ne valider que le premier,
        // uniquement après un temps de parcours crédible et un mouvement distinct.
        val ahead = !final && nearby == station + 2 && now - lastFix <= 16 && firstSeen > left
        val minimumRun = maxOf(run * 0.72, run - 22)
        val plausible = elapsed >= minimumRun
        if (departure == null && !plausible) return null
        val still = motion == TrainMotionPhase.stopped && now >= expected - 4
        // Si les antennes tardent, chercher une séquence calme, freinage net puis retour
        // au calme dans la fenêtre attendue. Jamais de fin de trajet sur cette seule base.
        val brake = brakingAt
        // La mesure réseau peut arriver après le pic, pendant le freinage.
        val braking = !final && departure != null && brake != null && brake - left >= minimumRun &&
            now - brake in 0.0..6.0 && peak >= 0.32
        val settled = braking && push != null && push < 0.18 && (nearby == station || now - lastFix > 20)
        val reached = if (final) {
            // Une antenne figée dès le départ ne prouve rien. Chercher une approche puis
            // plusieurs mesures proches si le mouvement du téléphone masque le freinage.
            val converged = firstSeen > left && firstDistance > 100 && closeSince?.let { clearAt - it >= 12 } == true
            close && sightings >= 3 && lastFix - firstSeen >= 12 && elapsed >= run * 0.88 &&
                (pulse || still || walking || converged && motion != TrainMotionPhase.moving)
        } else {
            plausible && ((near || ahead) && (pulse || braking) || repeated && still || settled)
        }
        if (reached) {
            // Adapter uniquement la projection des prochains tronçons. La validation d'un
            // arrêt garde ses propres bornes, même après un parcours exceptionnellement court.
            if (departure != null && !final) {
                runningRatio = (runningRatio + (elapsed / run).coerceIn(0.8, 1.2)) / 2
            }
            station++
            arrival = now
            lastEvidence = now
            brakingAt = null
            departure = null
            state = StopState.Docked(next)
            return route.arrived(index, station, now)
        }
        segment = Segment(station, elapsed, run * runningRatio)
        state = when {
            elapsed < 10 -> StopState.Departing(here)
            now >= expected - 25 -> StopState.Arriving(next)
            else -> StopState.Moving
        }
        if (!active && kotlin.math.abs(left - here.departure) > 1) return route.departed(index, station, left)
        return route
    }
}
