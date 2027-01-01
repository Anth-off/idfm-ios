package com.anthoff.ligne.core

import kotlin.math.abs

/**
 * Position rendue par la carte, le bandeau, les notifications et le partage.
 * La perte d'une mesure ne doit pas téléporter la rame à sa position théorique.
 */
class GuidanceProjection {
    private var reference: Journey? = null
    private var legID: String? = null
    private var lastTime = Date.distantPast
    private var lastAlong = 0.0
    private var lastPassed = 0
    private var lastSpeed = 0.0
    private var displayedSpeed = 0.0
    private var cruise = 0.0
    private var lastMeasured = Date.distantPast
    private var uncertainAt = Date.distantPast
    private var lastFraction = 0.0
    private var lastPosition: Coordinate? = null
    private var waiting: WaitingPosition? = null
    private var lastOnFoot: Stillness.Fix? = null
    private var track = emptyList<Coordinate>()
    private var cumulative = emptyList<Double>()
    private var marks = emptyList<Double>()
    private var forecastStop: String? = null
    private var forecastAt = Date.distantPast
    private var forecastArrival = Date.distantPast

    fun reset() {
        reference = null
        waiting = null
        lastOnFoot = null
        lastFraction = 0.0
        legID = null
        lastPosition = null
        lastMeasured = Date.distantPast
        lastTime = Date.distantPast
    }

    /** Repartir du point visible quand la desserte change sans déplacement du voyageur. */
    fun newMission(journey: Journey) {
        reference = journey
        legID = null
    }

    private fun startLeg(leg: Leg) {
        legID = leg.id
        uncertainAt = Date.distantPast
        lastMeasured = Date.distantPast
        lastPosition = null
        lastTime = Date.distantPast
        lastAlong = 0.0
        lastPassed = 0
        lastSpeed = 0.0
        displayedSpeed = 0.0
        cruise = 0.0
        forecastStop = null
        track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        cumulative = PolylineMath.cumulative(track)
        marks = leg.stops.mapNotNull { it.coordinate?.let { point -> PolylineMath.project(point, track, cumulative) } }
            .takeIf { it.size == leg.stops.size && it.zipWithNext().all { (a, b) -> b > a } }.orEmpty()
    }

    fun update(
        journey: Journey, p: TripProgress, state: StopState, now: Date, fix: Stillness.Fix?, speed: Double?,
        tunnel: MetroTunnel.Segment? = null, walking: Boolean = false,
    ) {
        if (reference?.id != journey.id) reset()
        val atPlatform = p.phase == TripProgress.Phase.waiting
        if (!atPlatform) {
            waiting = null
            lastOnFoot = fix?.takeIf {
                (p.phase == TripProgress.Phase.walking || p.phase == TripProgress.Phase.transfer) &&
                    now - it.at in 0.0..14.0 && it.accuracy in 0.0..25.0
            }
        }
        val plan = reference ?: journey.also { reference = it }
        val index = p.legIndex ?: return
        val leg = p.leg ?: return
        val before = lastPosition
        val interval = now - lastTime
        if (legID != leg.id) startLeg(leg)
        val elapsed = now - lastTime
        val fresh = fix?.takeIf { now - it.at in 0.0..14.0 && it.accuracy in 0.0..125.0 }
        if (p.phase == TripProgress.Phase.riding) {
            ride(p, leg, state, now, elapsed, fresh, speed, tunnel)
        } else {
            if (atPlatform) {
                val hold = waiting ?: WaitingPosition(
                    before?.takeIf { interval in 0.0..14.0 } ?: p.position,
                    lastOnFoot?.takeIf { now - it.at in 0.0..14.0 }
                ).also { waiting = it }
                hold.update(p, now, fix, speed, walking)
            } else {
                // En marchant, une mesure réseau imprécise ne renvoie pas au début de la marche.
                val previous = lastPosition
                if (previous != null && elapsed in 0.0..5.0 && p.positionIsEstimated && now - lastMeasured <= 30) {
                    p.position = previous
                }
                val target = p.position
                if (previous != null && elapsed in 0.0..5.0 && target != null) {
                    val distance = previous.distance(target)
                    if (distance > 4 * elapsed) {
                        p.position = PolylineMath.interpolate(emptyList(), previous, target, 4 * elapsed / distance)
                        if (distance > 25) p.positionIsEstimated = true
                    }
                }
            }
            if (!p.positionIsEstimated && fresh != null) lastMeasured = fresh.at
            if (p.phase == TripProgress.Phase.waiting && leg.kind == Leg.Kind.transit) {
                p.legFraction = 0.0
                // Un départ reporté peut avoir brièvement activé le suivi à bord.
                lastAlong = 0.0
                lastPassed = 0
                lastSpeed = 0.0
                displayedSpeed = 0.0
                cruise = 0.0
                forecastStop = null
            }
        }
        // La fin d'une section ne doit pas téléporter le point de la rame au début de la marche.
        val point = p.position
        if (!atPlatform && point != null && before != null && interval in 0.0..12.0) {
            val distance = before.distance(point)
            val limit = leg.line?.mode?.let(SensorStopCheck::highestSpeed) ?: 30.0
            if (distance > limit * interval) {
                p.position = PolylineMath.interpolate(emptyList(), before, point, limit * interval / distance)
                p.positionIsEstimated = true
            }
        }
        // Garder les poids initiaux des étapes, même quand les horaires changent pendant l'attente.
        val section = plan.legs.getOrNull(index)?.takeIf { it.id == leg.id }
        if (section != null) {
            val instant = section.departure + section.duration * p.legFraction
            val fraction = TripTracker.fraction(instant, plan.departure, plan.arrival)
            lastFraction = maxOf(lastFraction, fraction.coerceAtMost(0.999))
            p.journeyFraction = lastFraction
        }
        lastPosition = p.position
        lastTime = now
    }

    private fun ride(
        p: TripProgress, leg: Leg, state: StopState, now: Date, dt: Double, fix: Stillness.Fix?, speed: Double?,
        tunnel: MetroTunnel.Segment?,
    ) {
        val mode = leg.line?.mode ?: TransitMode.other
        val limit = SensorStopCheck.highestSpeed(mode)
        val docked = state is StopState.Docked
        val measured = speed?.takeIf { fix != null && !p.positionIsEstimated && it in 0.0..limit }
        p.speed = if (docked) 0.0 else measured ?: p.speed?.coerceIn(0.0, limit)
        if (mode.sharesTheRoad) {
            road(p, leg, state, fix, speed?.takeIf { it in 0.0..limit }, now, dt)
            return
        }
        val target = p.position ?: return
        val length = cumulative.lastOrNull() ?: return
        if (length <= 0) return
        val proposed = PolylineMath.project(target, track, cumulative)
        val anchor = (state as? StopState.Docked)?.s?.coordinate
        var along = if (anchor != null) PolylineMath.project(anchor, track, cumulative) else proposed
        val segment = tunnel?.takeIf { mode == TransitMode.metro && !docked && it.from in 0 until marks.lastIndex }
        if (segment != null) {
            // Le réseau donne une zone, jamais la position de la rame entre les deux quais.
            val start = marks[segment.from]
            val span = marks[segment.from + 1] - start
            val run = RunProfile.state(segment.elapsed, segment.duration, span, mode.typicalAcceleration)
            along = start + minOf(run.distance, (span - 6).coerceAtLeast(0.0))
            p.speed = run.speed
            p.positionIsEstimated = true
        } else if (measured != null && fix != null && !docked) {
            along += measured * (now - fix.at).coerceIn(0.0, 7.0)
            lastMeasured = fix.at
            cruise = measured
        }
        val requested = along
        val continuous = lastPosition != null && dt in 0.0..12.0
        if (continuous) {
            if (p.positionIsEstimated && !docked && segment == null) {
                // Sans vitesse mesurée, utiliser une position réseau seulement si elle suit réellement la ligne.
                val nearby = fix?.let { PolylineMath.fit(it.coordinate, track, cumulative) }
                val estimate = lastAlong + lastSpeed * dt
                val weight = ((now - lastMeasured - 15) / 45).coerceIn(0.0, 1.0)
                // Entre deux quais, la dernière vitesse de croisière mesurée vaut mieux que
                // l'horaire seul. L'influence disparaît à l'approche ou après deux minutes.
                val toNext = (marks.getOrNull(lastPassed + 1) ?: length) - lastAlong
                val inertia = if (cruise >= 8 && toNext > 800 && state !is StopState.Arriving)
                    ((135 - (now - lastMeasured)) / 120).coerceIn(0.0, 0.9) else 0.0
                val model = ((p.speed ?: lastSpeed) * (1 - inertia) + cruise * inertia).coerceIn(0.0, limit)
                val catchup = ((proposed - estimate) / 90.0).coerceIn(-model * 0.08, limit * 0.12)
                val velocity = lastSpeed + (model + catchup - lastSpeed) * weight * 0.2
                along = when {
                    nearby != null && nearby.offset <= 100 && nearby.along > lastAlong + 10 ->
                        if (fix.accuracy <= 70 && state is StopState.Arriving) nearby.along
                        else minOf(nearby.along, lastAlong + (velocity + 3.0).coerceIn(4.0, limit) * dt)
                    nearby != null && nearby.offset <= 100 && nearby.along < lastAlong - 100 &&
                        fix.accuracy <= 60 && nearby.along > (marks.getOrNull(lastPassed) ?: 0.0) + 150 ->
                        lastAlong + velocity * dt * 0.6
                    else -> lastAlong + velocity * dt
                }
                // Ne pas dépasser le prochain quai sur la seule inertie de la rame en tunnel.
                val next = (state as? StopState.Arriving)?.s ?: p.nextStop
                val k = leg.stops.indexOfFirst { it.id == next?.id }
                marks.getOrNull(k)?.let { mark ->
                    val regional = mode == TransitMode.rer || mode == TransitMode.train
                    val gap = if (regional && k == marks.lastIndex && leg.arrival <= now + 45 &&
                        fix != null && nearby != null && nearby.offset <= fix.accuracy + mode.atStopTolerance &&
                        nearby.along in (marks.getOrNull(k - 1) ?: 0.0)..mark
                    ) (mark - nearby.along - fix.accuracy - (now - fix.at) * limit).coerceAtLeast(6.0) else 6.0
                    along = minOf(along, mark - gap)
                }
            }
            // Une correction explicite remet le filtre à zéro. Un point isolé ne peut pas faire reculer la rame.
            along = along.coerceIn(lastAlong, lastAlong + limit * dt)
            if (abs(requested - along) > maxOf(20.0, fix?.accuracy ?: 0.0)) p.positionIsEstimated = true
            if (docked && lastSpeed == 0.0 && abs(along - lastAlong) < 3) along = lastAlong
            if (!docked && measured == null && dt > 0) {
                // Le rattrapage de la position sur la carte n'est pas une accélération du véhicule.
                val next = (state as? StopState.Arriving)?.s ?: p.nextStop
                val remaining = next?.let { s -> marks.getOrNull(leg.stops.indexOfFirst { it.id == s.id }) }?.minus(along)
                val measuredDistance = fix?.let { next?.coordinate?.distance(it.coordinate) }
                val toBrake = listOfNotNull(remaining, measuredDistance).minOrNull()
                val braking = toBrake?.let { kotlin.math.sqrt(2 * maxOf(0.0, it)) } ?: limit
                p.speed = ((along - lastAlong) / dt).coerceIn(0.0, minOf(limit, braking, lastSpeed + 2.0 * dt))
            }
        }
        along = along.coerceIn(0.0, length)
        if (p.positionIsEstimated) uncertainAt = now
        if (!docked && now - uncertainAt < 4) p.positionIsEstimated = true
        if (docked) {
            forecastStop = null
            lastMeasured = now
            cruise = 0.0
        }
        lastSpeed = p.speed ?: 0.0
        // Le filtrage de la vitesse affichée ne doit pas retarder la position lors du retour du GPS.
        if (continuous && measured == null && (mode == TransitMode.rer || mode == TransitMode.train)) {
            p.speed = p.speed?.coerceAtMost(displayedSpeed + mode.typicalAcceleration * dt)
        }
        displayedSpeed = p.speed ?: 0.0
        lastAlong = along
        val point = PolylineMath.point(track, cumulative, along)
        p.position = point
        p.legFraction = along / length
        if (state is StopState.Docked) {
            val index = leg.stops.indexOfFirst { it.id == state.s.id }
            lastPassed = maxOf(lastPassed, index)
            // Afficher le nouvel horaire dès l'entrée à quai, avant le prochain recalage de la section.
            if (mode == TransitMode.metro && index in 1 until leg.stops.lastIndex && leg.stops[index].arrival > now + 5) {
                val shift = now - leg.stops[index].arrival
                p.upcomingStops = p.upcomingStops.map { it.retimed(shift) }
                p.nextStop = p.upcomingStops.firstOrNull()
            }
        }
        if (!docked && marks.size >= 2) {
            // Franchir le milieu du quai en freinant ne doit ni décrémenter le compteur
            // ni déclencher l'alerte de la station suivante.
            val passed = (segment?.from ?: marks.indexOfLast { it + mode.atStopTolerance < along })
                .coerceIn(0, marks.lastIndex - 1).coerceAtLeast(lastPassed.coerceAtMost(marks.lastIndex - 1))
            lastPassed = passed
            p.upcomingStops = leg.stops.drop(passed + 1)
            // Une heure de passage dépassée reste une prévision, jamais une preuve d'arrivée.
            // Recaler le décompte local entre deux quais sans déplacer les correspondances.
            val distance = (marks[passed + 1] - along).coerceAtLeast(0.0)
            val forecast = p.upcomingStops.first().arrival - now
            val earliest = maxOf(1.0, distance / limit)
            val predicted = if (measured != null && measured >= 5 && !p.positionIsEstimated && distance <= 1500) {
                (distance / measured + measured / 2).coerceIn(earliest, maxOf(earliest, 180.0))
            } else null
            var remaining = when {
                segment != null && segment.from == passed -> segment.duration - segment.elapsed
                predicted != null && abs(predicted - forecast) > 30 -> predicted
                else -> forecast
            }
            if (mode == TransitMode.metro && segment == null) {
                val next = p.upcomingStops.first().id
                if (forecastStop == next && dt in 0.0..5.0) {
                    // Freiner ou perdre la vitesse quelques secondes ne rétablit pas l'heure théorique.
                    val prior = forecastArrival - now
                    if (predicted == null && now - forecastAt <= 12) remaining = prior
                    remaining = remaining.coerceIn(prior - 4 * dt, prior + 4 * dt)
                }
                if (forecastStop != next || predicted != null) forecastAt = now
                forecastStop = next
                forecastArrival = now + maxOf(earliest, remaining)
            }
            val delay = maxOf(earliest, remaining) - forecast
            if (delay != 0.0) p.upcomingStops = p.upcomingStops.map { it.retimed(delay) }
            p.stopsRemaining = p.upcomingStops.size
            p.nextStop = p.upcomingStops.first()
        }
    }

    /** En déviation, garder le point mesuré. Le tracé reste utile pour les arrêts une fois rejoint. */
    private fun road(
        p: TripProgress, leg: Leg, state: StopState, fix: Stillness.Fix?, speed: Double?, now: Date, dt: Double,
    ) {
        val precise = fix?.takeIf { it.accuracy <= 35 && now - it.at <= 8 }
        if (precise != null) {
            p.position = precise.coordinate
            p.positionIsEstimated = speed == null
            if (state !is StopState.Docked) p.speed = speed
            lastMeasured = precise.at
        } else if (p.positionIsEstimated && now - lastMeasured <= 12 && lastPosition != null) {
            p.position = lastPosition
            p.speed = null
        }
        val length = cumulative.lastOrNull() ?: return
        if (length <= 0 || marks.size < 2) return
        val dock = (state as? StopState.Docked)?.let { s -> leg.stops.indexOfFirst { it.id == s.s.id } } ?: -1
        val fit = precise?.let { PolylineMath.fit(it.coordinate, track, cumulative) }
        val along = when {
            dock in marks.indices -> marks[dock]
            fit != null && fit.offset <= 60 -> fit.along
            precise != null || now - lastMeasured <= 12 -> lastAlong
            else -> length * p.legFraction
        }
        // Une seule projection en avance (virage, voies parallèles) ne valide pas tout un tronçon.
        val limit = SensorStopCheck.highestSpeed(leg.line?.mode ?: TransitMode.other)
        lastAlong = maxOf(lastAlong, if (lastPosition != null && dt in 0.0..12.0)
            minOf(along, lastAlong + limit * dt) else along)
        p.legFraction = lastAlong / length
        val passed = when {
            dock >= 0 -> dock
            fit != null && fit.offset <= 60 -> marks.indexOfLast { it + 12 < minOf(lastAlong, fit.along) }
            precise != null || now - lastMeasured <= 12 -> lastPassed
            else -> leg.stops.size - p.upcomingStops.size - 1
        }
        lastPassed = maxOf(lastPassed, passed).coerceAtMost(marks.lastIndex - 1)
        val upcoming = leg.stops.drop(lastPassed + 1)
        if (p.upcomingStops.size != upcoming.size) {
            p.upcomingStops = upcoming
            p.stopsRemaining = upcoming.size
            p.nextStop = upcoming.first()
        }
    }
}
