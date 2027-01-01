package com.anthoff.ligne.core

import kotlin.math.ceil

/** Où en est le voyageur sur son trajet, à un instant donné. */
data class TripProgress(
    var phase: Phase,
    /** Index de la section en cours dans `journey.legs`. */
    var legIndex: Int?,
    var leg: Leg?,
    /** Prochaine section utile après celle en cours (pour la ligne « Ensuite »). */
    var nextLeg: Leg?,
    /** Prochaine section en transport en commun, en cours comprise si on attend. */
    var nextTransitLeg: Leg?,
    var stopsRemaining: Int?,
    var nextStop: StopTime?,
    var upcomingStops: List<StopTime>,
    /** Le lieu à rejoindre maintenant : arrêt de descente, quai, destination… */
    var targetName: String,
    var position: Coordinate?,
    /** Vrai quand la position vient des horaires et non du GPS (sous terre, en rame). */
    var positionIsEstimated: Boolean,
    var currentInstruction: String?,
    var journeyFraction: Double,
    var legFraction: Double,
    var legStart: Date,
    var legEnd: Date,
    var arrival: Date,
    var remaining: TimeInterval,
    /** Vitesse estimée de la rame (m/s) : accélération, croisière et freinage entre deux arrêts. */
    var speed: Double? = null,
    /** Une ligne a déjà été prise avant la section en cours : on marche vers une correspondance. */
    var afterTransit: Boolean = false,
    /** L'heure annoncée est passée, sans montée observée. */
    var awaitingBoarding: Boolean = false,
) {
    enum class Phase { notStarted, walking, transfer, waiting, riding, arrived }

    /** Changement visible pour l'utilisateur (sert à limiter les mises à jour de la notification). */
    val milestone: String get() = "${phase.name}-${legIndex ?: -1}-${stopsRemaining ?: -1}-${(remaining / 60).toInt()}"
}

/** Le dernier arrêt d'une section où l'on a vu passer la rame : le compte des arrêts restants n'y revient plus. */
data class PassedStop(val legID: String, val stopID: String)

object TripTracker {
    /** Écart maximal (en mètres) entre le GPS et le tracé pour croire le GPS dans une rame. */
    const val gpsOnTrackTolerance = 150.0

    /**
     * Sans suivi (aperçu, démonstration), les horaires suffisent. En guidage, même un ensemble
     * vide de montées confirmées est significatif. Une correspondance en train ou RER reste
     * à prendre tant qu'on n'a pas observé ou confirmé son départ, y compris au réveil.
     */
    fun progress(
        journey: Journey, now: Date, userLocation: Coordinate? = null, userAccuracy: Double? = null,
        boarded: Set<String>? = null,
    ): TripProgress {
        val legs = journey.legs
        val useful = legs.indices.filter { legs[it].kind == Leg.Kind.transit || legs[it].duration >= 1 }
        val pending = boarded?.let { confirmed ->
            val last = legs.indexOfLast { it.kind == Leg.Kind.transit && it.id in confirmed }
            useful.firstOrNull { i ->
                val leg = legs[i]
                i > last && leg.kind == Leg.Kind.transit && leg.departure <= now && leg.stops.size >= 2 &&
                    (leg.line?.mode == TransitMode.rer || leg.line?.mode == TransitMode.train)
            }
        }
        // Une position réseau très imprécise ne doit pas sauter d'une gare à l'autre sur la carte.
        val riderLocation = userLocation?.takeIf { (userAccuracy ?: 0.0) in 0.0..65.0 }
        val location = if ((userAccuracy ?: 0.0) <= 60) userLocation else null
        val firstTransit = legs.firstOrNull { it.kind == Leg.Kind.transit }

        val progress = TripProgress(
            phase = TripProgress.Phase.notStarted,
            legIndex = useful.firstOrNull(),
            leg = useful.firstOrNull()?.let { legs[it] },
            nextLeg = null,
            nextTransitLeg = firstTransit,
            stopsRemaining = null,
            nextStop = null,
            upcomingStops = emptyList(),
            targetName = firstTransit?.boardingStop?.name ?: journey.destination?.name ?: "",
            position = location ?: journey.origin?.coordinate ?: legs.firstOrNull()?.path?.firstOrNull(),
            positionIsEstimated = location == null,
            currentInstruction = null,
            journeyFraction = fraction(now, journey.departure, journey.arrival),
            legFraction = 0.0,
            legStart = journey.departure,
            legEnd = useful.firstOrNull()?.let { legs[it].arrival } ?: journey.arrival,
            arrival = journey.arrival,
            remaining = maxOf(0.0, journey.arrival.timeIntervalSince(now)),
        )

        if (now >= journey.arrival && pending == null) {
            progress.phase = TripProgress.Phase.arrived
            progress.legIndex = null
            progress.leg = null
            progress.nextTransitLeg = null
            progress.targetName = journey.destination?.name ?: ""
            // Une marche de durée nulle vers le centre de la gare n'est pas un déplacement.
            val lastRide = useful.lastOrNull()?.let { legs[it] }?.takeIf { it.kind == Leg.Kind.transit }
            progress.position = location ?: lastRide?.alightingStop?.coordinate ?: journey.destination?.coordinate
                ?: legs.lastOrNull()?.path?.lastOrNull()
            progress.journeyFraction = 1.0
            progress.legFraction = 1.0
            progress.legStart = journey.arrival
            progress.legEnd = journey.arrival
            return progress
        }

        if (now < journey.departure) {
            progress.nextLeg = useful.drop(1).firstOrNull()?.let { legs[it] }
            val leg = progress.leg
            if (leg != null && leg.kind == Leg.Kind.walk) progress.targetName = leg.to?.name ?: progress.targetName
            progress.legStart = now
            progress.legEnd = journey.departure
            return progress
        }

        val index = useful.firstOrNull { it == pending || legs[it].arrival > now }
        if (index == null) {
            progress.phase = TripProgress.Phase.arrived
            return progress
        }
        val leg = legs[index]
        progress.legIndex = index
        progress.leg = leg
        progress.afterTransit = legs.subList(0, index).any { it.kind == Leg.Kind.transit }
        progress.legStart = leg.departure
        progress.legEnd = leg.arrival
        progress.legFraction = fraction(now, leg.departure, leg.arrival)
        progress.nextLeg = useful.firstOrNull { it > index && legs[it].kind != Leg.Kind.wait }?.let { legs[it] }
        progress.nextTransitLeg = legs.subList(index, legs.size).firstOrNull { it.kind == Leg.Kind.transit }

        when {
            leg.kind == Leg.Kind.transit && now >= leg.departure && index != pending -> {
                progress.phase = TripProgress.Phase.riding
                fillRiding(progress, leg, now)
                // En surface (RER, train, tram), le vrai GPS est plus juste que l'horaire, s'il est sur le tracé.
                if (riderLocation != null) {
                    val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
                    val tolerance = gpsOnTrackTolerance
                    if (track.size >= 2) {
                        val cum = PolylineMath.cumulative(track)
                        val fit = PolylineMath.fit(riderLocation, track, cum)
                        if (fit != null) {
                            if (fit.offset <= tolerance) {
                                // La rame est sur la voie : on la dessine sur le tracé de la ligne.
                                progress.position = PolylineMath.point(track, cum, fit.along)
                                progress.positionIsEstimated = false
                                // Bon GPS : les arrêts restants se comptent là où est vraiment la rame.
                                alignStops(progress, leg, fit.along, track, cum)
                            } else if (fit.fits(tolerance)) {
                                // Tracé grossier (ligne droite d'une gare à l'autre) : c'est le tracé qui est faux.
                                progress.position = riderLocation
                                progress.positionIsEstimated = false
                                alignStops(progress, leg, fit.along, track, cum)
                            }
                        }
                    } else {
                        val point = track.firstOrNull()
                        if (point != null && riderLocation.distance(point) <= tolerance) {
                            progress.position = riderLocation
                            progress.positionIsEstimated = false
                        }
                    }
                }
            }
            leg.kind == Leg.Kind.transit || leg.kind == Leg.Kind.wait -> {
                progress.phase = TripProgress.Phase.waiting
                val boarding = progress.nextTransitLeg?.boardingStop
                progress.targetName = boarding?.name ?: leg.from?.name ?: ""
                progress.position = location ?: boarding?.coordinate ?: leg.from?.coordinate
                progress.positionIsEstimated = location == null
                if (leg.kind == Leg.Kind.transit) {
                    progress.legStart = previousArrival(index, legs) ?: now
                    progress.legEnd = leg.departure
                    if (index == pending) {
                        // L'heure d'arrivée affichée est au mieux celle d'un départ maintenant.
                        // Garder les horaires réels intacts pour reconnaître la mission et le retard.
                        progress.awaitingBoarding = true
                        progress.legEnd = now
                        progress.legFraction = 0.0
                        progress.journeyFraction = fraction(leg.departure, journey.departure, journey.arrival)
                        progress.remaining = maxOf(leg.duration, journey.arrival - leg.departure)
                        progress.arrival = now + progress.remaining
                    }
                }
            }
            else -> {
                progress.phase = if (leg.kind == Leg.Kind.walk) TripProgress.Phase.walking else TripProgress.Phase.transfer
                progress.targetName = leg.to?.name ?: ""
                if (location != null) {
                    progress.position = location
                    progress.positionIsEstimated = false
                } else {
                    progress.position = PolylineMath.point(leg.path, progress.legFraction) ?: leg.from?.coordinate
                    progress.positionIsEstimated = true
                }
                if (leg.instructions.isNotEmpty()) {
                    val i = minOf(leg.instructions.size - 1, (progress.legFraction * leg.instructions.size).toInt())
                    progress.currentInstruction = leg.instructions[i]
                }
            }
        }
        return progress
    }

    /** Recompte les arrêts d'après la position sur la voie (`along`, en mètres depuis le début du tracé). */
    fun alignStops(progress: TripProgress, leg: Leg, along: Double, track: List<Coordinate>, cumulative: List<Double>) {
        val stops = leg.stops
        if (stops.size < 2) return
        val marks = stops.map { s -> s.coordinate?.let { PolylineMath.project(it, track, cumulative) } }
        if (!marks.all { it != null }) return
        val positions = marks.filterNotNull()
        // Tracé en désordre (boucle) : on ne s'y fie pas.
        if (!positions.zipWithNext().all { (a, b) -> a <= b + 1 }) return
        val passed = positions.indexOfLast { it <= along + 30 }.let { if (it < 0) 0 else it }
        val k = minOf(passed, stops.size - 2)
        progress.nextStop = stops[k + 1]
        progress.stopsRemaining = stops.size - 1 - k
        progress.upcomingStops = stops.subList(k + 1, stops.size).toList()
    }

    /** Le compte des arrêts restants ne remonte jamais avant un arrêt vu passé. */
    fun keepPassed(progress: TripProgress, passed: PassedStop?) {
        if (passed == null || progress.phase != TripProgress.Phase.riding) return
        val leg = progress.leg ?: return
        if (leg.id != passed.legID) return
        val remaining = progress.stopsRemaining ?: return
        val stops = leg.stops
        val i = stops.indexOfFirst { it.id == passed.stopID }
        if (i < 0 || i > stops.size - 2 || stops.size - 1 - remaining >= i) return
        progress.nextStop = stops[i + 1]
        progress.stopsRemaining = stops.size - 1 - i
        progress.upcomingStops = stops.subList(i + 1, stops.size).toList()
    }

    /**
     * L'arrêt que la progression dit atteint, quand un GPS précis le confirme (la rame à moins d'un demi-quai et de la
     * marge GPS de l'arrêt) : il devient le plancher du compte.
     */
    fun passedStop(progress: TripProgress, position: Coordinate?, accuracy: Double?, current: PassedStop?): PassedStop? {
        if (progress.phase != TripProgress.Phase.riding) return null
        val leg = progress.leg ?: return null
        val mode = leg.line?.mode ?: return null
        val remaining = progress.stopsRemaining ?: return null
        if (position == null || accuracy == null || accuracy > 50) return null
        val stops = leg.stops
        val k = stops.size - 1 - remaining
        if (k <= 0 || k >= stops.size) return null
        val point = stops[k].coordinate ?: return null
        if (position.distance(point) > mode.atStopTolerance + accuracy) return null
        if (current != null && current.legID == leg.id) {
            val i = stops.indexOfFirst { it.id == current.stopID }
            if (i >= 0 && i >= k) return null
        }
        return PassedStop(leg.id, stops[k].id)
    }

    private fun fillRiding(progress: TripProgress, leg: Leg, now: Date) {
        val stops = leg.stops
        progress.positionIsEstimated = true
        progress.targetName = leg.alightingStop?.name ?: leg.to?.name ?: ""
        if (stops.size < 2) {
            progress.stopsRemaining = if (stops.isEmpty()) null else 0
            progress.position = PolylineMath.point(leg.path, progress.legFraction)
            return
        }
        // Dernier arrêt déjà quitté (ou en cours de stationnement).
        var k = 0
        for (i in stops.indices) if (stops[i].arrival <= now) k = i
        k = minOf(k, stops.size - 2)
        val current = stops[k]
        val next = stops[k + 1]
        progress.nextStop = next
        progress.stopsRemaining = stops.size - 1 - k
        progress.upcomingStops = stops.subList(k + 1, stops.size).toList()

        if (now < current.departure) {
            // La rame est à quai : sur la voie, au droit de la gare.
            progress.position = onTrack(current.coordinate, leg.path)
            progress.speed = 0.0
        } else if (now >= next.arrival) {
            progress.position = onTrack(next.coordinate, leg.path)
            progress.speed = 0.0
        } else {
            val duration = next.arrival.timeIntervalSince(current.departure)
            val elapsed = now.timeIntervalSince(current.departure)
            val acceleration = leg.line?.mode?.typicalAcceleration ?: 0.8
            val a = current.coordinate
            val b = next.coordinate
            if (leg.path.size >= 2 && a != null && b != null) {
                val cum = PolylineMath.cumulative(leg.path)
                val da = PolylineMath.project(a, leg.path, cum)
                val db = PolylineMath.project(b, leg.path, cum)
                if (db > da) {
                    val run = RunProfile.state(elapsed, duration, db - da, acceleration)
                    progress.position = PolylineMath.point(leg.path, cum, da + run.distance)
                    progress.speed = run.speed
                    return
                }
            }
            val f = fraction(now, current.departure, next.arrival)
            progress.position = PolylineMath.interpolate(leg.path, current.coordinate, next.coordinate, f)
            if (a != null && b != null) {
                val run = RunProfile.state(elapsed, duration, a.distance(b), acceleration)
                progress.position = PolylineMath.interpolate(emptyList(), a, b, run.distance / maxOf(1.0, a.distance(b)))
                progress.speed = run.speed
            }
        }
    }

    /** Un arrêt ramené sur le tracé (le point PRIM d'une gare est parfois au milieu du bâtiment). */
    fun onTrack(coordinate: Coordinate?, path: List<Coordinate>): Coordinate? {
        if (coordinate == null || path.size < 2) return coordinate
        val cum = PolylineMath.cumulative(path)
        val along = PolylineMath.project(coordinate, path, cum)
        val point = PolylineMath.point(path, cum, along) ?: return coordinate
        return if (point.distance(coordinate) <= 300) point else coordinate
    }

    private fun previousArrival(index: Int, legs: List<Leg>): Date? =
        legs.subList(0, index).lastOrNull { it.duration > 0 }?.arrival

    fun fraction(now: Date, from: Date, to: Date): Double {
        val total = to.timeIntervalSince(from)
        if (total <= 0) return if (now >= to) 1.0 else 0.0
        return minOf(1.0, maxOf(0.0, now.timeIntervalSince(from) / total))
    }
}

/** Horloge du suivi : réelle en production, accélérée en démo pour voir le trajet avancer. */
data class TripClock(val realStart: Date = Date.now(), val tripStart: Date = Date.now(), val speed: Double = 1.0) {
    fun now(real: Date = Date.now()): Date = tripStart + real.timeIntervalSince(realStart) * speed

    companion object {
        val live get() = TripClock()
    }
}

/**
 * En marchant vers la ligne à prendre, pas encore au quai : ce que dit la carte du haut. Où aller, en combien de minutes
 * à pied, quelle ligne, à quelle heure, avec quelle marge.
 */
data class TransferGuide(
    /** « À pied jusqu'au quai », « À pied jusqu'à l'arrêt », « Partez dans ». */
    val caption: String,
    /** En correspondance : « RER B · voie 2 », « Bus 27 ». Vers la première ligne : l'arrêt ou la gare à rejoindre. */
    val headline: String,
    val line: LineInfo,
    /** Le grand nombre de la carte : les minutes de marche ; avant l'heure de partir, les minutes qui restent. */
    val minutes: Int,
    val walkMinutes: Int,
    /** « Départ 19:17 · 7 min d'avance », « Bus 27 à 18:05 · pressez le pas »… */
    val departure: String,
    val urgency: Urgency,
    /** Pas encore l'heure de partir : la carte dit « Partez dans », le temps de marche passe en dessous. */
    val isCountdown: Boolean = false,
) {
    enum class Urgency { relaxed, hurry, compromised }

    companion object {
        /** Marche à 1,25 m/s sur un chemin 20 % plus long qu'à vol d'oiseau. */
        fun walkSeconds(toEdge: Double): TimeInterval = maxOf(0.0, toEdge) * 1.2 / 1.25

        /** Plus d'une minute avant l'heure de partir : « Partez dans » ; ensuite, la marche. */
        const val countdownThreshold: TimeInterval = 60.0

        fun make(progress: TripProgress, distanceToQuay: Double?, atQuay: Boolean, platform: String?, now: Date): TransferGuide? {
            val p = progress
            if (atQuay) return null
            val next = p.nextTransitLeg ?: return null
            val line = next.line ?: return null
            if (next.departure <= now - 60) return null
            val approach = when {
                p.phase == TripProgress.Phase.transfer -> false
                // L'horaire dit « sur le quai » mais le GPS nous en voit loin : on marche encore.
                p.phase == TripProgress.Phase.waiting && distanceToQuay != null -> !p.afterTransit
                p.phase == TripProgress.Phase.walking -> true
                // Sans GPS, un trajet qui commence par la ligne elle-même : la carte « Départ dans » dit déjà tout.
                p.phase == TripProgress.Phase.notStarted && (distanceToQuay != null || p.leg?.kind == Leg.Kind.walk) -> true
                else -> return null
            }
            val walk = when {
                distanceToQuay != null -> walkSeconds(distanceToQuay)
                p.phase == TripProgress.Phase.notStarted -> p.leg?.duration ?: 0.0
                else -> maxOf(0.0, p.legEnd.timeIntervalSince(now))
            }
            val walkMinutes = maxOf(1, ceil(walk / 60).toInt())
            val time = LigneFormat.time(next.departure)
            val margin = next.departure.timeIntervalSince(now) - walk
            val urgency = if (margin >= 60) Urgency.relaxed else if (margin >= -60) Urgency.hurry else Urgency.compromised

            if (!approach) {
                val caption = if (line.mode.sharesTheRoad) tr("À pied jusqu'à l'arrêt") else tr("À pied jusqu'au quai")
                val headline = platform?.takeIf { it.isNotEmpty() }?.let { tr("%@ · voie %@", line.displayName, it) } ?: line.displayName
                val departure = when (urgency) {
                    Urgency.relaxed -> tr("Départ %@ · %@ min d'avance", time, LigneFormat.minutes(margin))
                    Urgency.hurry -> tr("Départ %@ · pressez le pas", time)
                    Urgency.compromised -> tr("Départ %@ · correspondance compromise", time)
                }
                return TransferGuide(caption, headline, line, walkMinutes, walkMinutes, departure, urgency)
            }

            val place = LigneFormat.shortName(next.boardingStop?.name ?: p.targetName)
            val headline = place.ifEmpty { line.displayName }
            if (p.phase == TripProgress.Phase.notStarted) {
                // L'heure de partir prévue, avancée si le GPS nous voit plus loin de l'arrêt que prévu.
                var leaveIn = p.legEnd.timeIntervalSince(now)
                if (distanceToQuay != null) leaveIn = minOf(leaveIn, margin)
                if (leaveIn > countdownThreshold) {
                    return TransferGuide(
                        tr("Partez dans"), headline, line, maxOf(1, (leaveIn / 60).toInt()), walkMinutes,
                        tr("%@ min à pied · %@ à %@", walkMinutes, line.displayName, time), Urgency.relaxed, isCountdown = true,
                    )
                }
            }
            val caption = when (line.mode) {
                TransitMode.bus, TransitMode.tram -> tr("À pied jusqu'à l'arrêt")
                TransitMode.rer, TransitMode.train -> tr("À pied jusqu'à la gare")
                else -> tr("À pied jusqu'à la station")
            }
            val departure = when (urgency) {
                Urgency.relaxed -> tr("%@ à %@ · %@ min d'avance", line.displayName, time, LigneFormat.minutes(margin))
                Urgency.hurry -> tr("%@ à %@ · pressez le pas", line.displayName, time)
                Urgency.compromised -> tr("%@ à %@ · vous risquez de le manquer", line.displayName, time)
            }
            return TransferGuide(caption, headline, line, walkMinutes, walkMinutes, departure, urgency)
        }
    }
}
