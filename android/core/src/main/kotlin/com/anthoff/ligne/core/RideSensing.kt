package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

// Suivre la rame sans GPS (sous terre) avec les capteurs du téléphone (port de RideSensing.swift).
//
// Les capteurs disent « à l'arrêt » ou « en marche » (TrainMotionDetector) ; on compte ensuite les stations en
// comparant la durée de chaque trajet entre deux arrêts aux horaires (un arrêt trop tôt est un arrêt en pleine voie).

// Recalage du trajet sur ce qu'on observe

/**
 * La rame est arrivée (ou arrivera au plus tôt) à l'arrêt `stopIndex` de la section `legIndex` à `at`.
 * Cet arrêt et les suivants sont décalés d'autant, ainsi que la marche qui suit ;
 * les arrêts précédents, déjà passés, ne peuvent pas être plus tardifs.
 */
fun Journey.arrived(legIndex: Int, stopIndex: Int, at: Date): Journey {
    if (legIndex !in legs.indices || legs[legIndex].kind != Leg.Kind.transit || stopIndex !in legs[legIndex].stops.indices) return this
    val delta = at.timeIntervalSince(legs[legIndex].stops[stopIndex].arrival)
    var copy = if (abs(delta) >= 1) delayed(delta, legIndex, stopIndex) else this
    copy = copy.withLeg(legIndex) { it.clampStops(stopIndex, at) }
    copy = copy.copy(departure = minOf2(copy.departure, copy.legs[legIndex].departure))
    return copy.pullEarlierLegs(legIndex, copy.legs[legIndex].departure)
}

/**
 * La rame a quitté (ou quittera au plus tôt) l'arrêt `stopIndex` à `at` :
 * la suite de la section garde ses temps de parcours prévus à partir de là.
 */
fun Journey.departed(legIndex: Int, stopIndex: Int, at: Date): Journey {
    if (legIndex !in legs.indices || legs[legIndex].kind != Leg.Kind.transit ||
        stopIndex !in legs[legIndex].stops.indices || stopIndex >= legs[legIndex].stops.size - 1
    ) return this
    val stop = legs[legIndex].stops[stopIndex]
    val delta = at.timeIntervalSince(stop.departure)
    var copy = if (abs(delta) >= 1) delayed(delta, legIndex, stopIndex + 1) else this
    copy = copy.withLeg(legIndex) { leg ->
        var l = leg.withStop(stopIndex) { it.copy(departure = at, arrival = minOf2(stop.arrival, at)) }
        l = l.clampStops(stopIndex, at)
        if (stopIndex == 0) l = l.copy(departure = at)
        l
    }
    copy = copy.copy(departure = minOf2(copy.departure, copy.legs[legIndex].departure))
    return copy.pullEarlierLegs(legIndex, copy.legs[legIndex].departure)
}

/** Les sections de transport d'avant `legIndex` qu'on croyait encore en cours à `at` sont finies. */
private fun Journey.finishEarlierRides(legIndex: Int, at: Date): Journey {
    var copy = this
    for (j in legs.indices) {
        if (j < legIndex && copy.legs[j].kind == Leg.Kind.transit && copy.legs[j].stops.isNotEmpty() && copy.legs[j].arrival > at) {
            copy = copy.arrived(j, copy.legs[j].stops.size - 1, at)
        }
    }
    return copy
}

/**
 * Bouton « Je suis dans le RER B » : les rames d'avant sont quittées, celle-ci est la nôtre.
 * Départ gardé s'il est proche ; sinon (train plus tôt ou plus tard que prévu) parti maintenant.
 */
fun Journey.boardedManually(legIndex: Int, at: Date): Journey {
    if (legIndex !in legs.indices || legs[legIndex].kind != Leg.Kind.transit || legs[legIndex].stops.size < 2) return this
    val copy = finishEarlierRides(legIndex, at)
    val departure = copy.legs[legIndex].departure
    // Une confirmation depuis le quai ne doit pas consommer les premières gares d'un train en retard.
    if (RailMission.supported(copy.legs[legIndex])) return copy.departed(legIndex, 0, at)
    val keep = departure <= at + 60.0 && departure >= at - 180.0
    if (keep) return copy.pullEarlierLegs(legIndex, departure)
    return copy.departed(legIndex, 0, at)
}

/**
 * Passe validé dans un bus qui n'est pas encore parti (terminus, bus en avance à l'arrêt) : ce qui précède est
 * fini (marche, attente, section d'avant), le bus part à son heure.
 */
fun Journey.boardedBeforeDeparture(legIndex: Int, at: Date): Journey {
    if (legIndex !in legs.indices || legs[legIndex].kind != Leg.Kind.transit || legs[legIndex].stops.size < 2 ||
        legs[legIndex].departure <= at
    ) return boardedManually(legIndex, at)
    var copy = finishEarlierRides(legIndex, at)
    copy = copy.withLeg(legIndex) { legs[legIndex] }
    copy = copy.pullEarlierLegs(legIndex, at)
    return copy.copy(departure = minOf2(copy.departure, copy.legs.firstOrNull()?.departure ?: at))
}

/** Bouton « Je suis descendu » : la section se termine maintenant (si on la croyait plus longue). */
fun Journey.alightedManually(legIndex: Int, at: Date): Journey {
    if (legIndex !in legs.indices || legs[legIndex].kind != Leg.Kind.transit || legs[legIndex].stops.isEmpty() ||
        legs[legIndex].arrival <= at
    ) return this
    return arrived(legIndex, legs[legIndex].stops.size - 1, at)
}

/** Les sections avant `before` (marche, attente) se terminent au plus tard à `notAfter`. */
fun Journey.pullEarlierLegs(before: Int, notAfter: Date): Journey {
    if (legs.indices.none { it < before && legs[it].arrival > notAfter }) return this
    return copy(legs = legs.mapIndexed { j, leg ->
        if (j < before && leg.arrival > notAfter) leg.retimed(notAfter.timeIntervalSince(leg.arrival)) else leg
    })
}

/** Les arrêts avant `before` sont passés au plus tard à `notAfter`. */
fun Leg.clampStops(before: Int, notAfter: Date): Leg {
    val newStops = stops.mapIndexed { k, s ->
        if (k < before) s.copy(arrival = minOf2(s.arrival, notAfter), departure = minOf2(s.departure, notAfter)) else s
    }
    var leg = copy(stops = newStops)
    val first = newStops.firstOrNull()
    if (before > 0 && first != null) leg = leg.copy(departure = minOf2(leg.departure, first.departure))
    return leg
}

// Compter les stations

/**
 * Fusionne les arrêts et départs détectés avec les horaires de la section en cours :
 * à quai à quelle station, parti quand, et s'il faut retenir la rame (encore à quai,
 * ou encore en marche alors que l'horaire la voit déjà arrivée).
 */
class RideObserver {
    sealed class Update {
        abstract val legIndex: Int
        abstract val stopIndex: Int
        abstract val at: Date

        /** La rame est à quai à cet arrêt depuis `at`. */
        data class Docked(override val legIndex: Int, override val stopIndex: Int, override val at: Date) : Update()

        /** La rame a quitté cet arrêt à `at` (ou ne le quittera pas avant `at`). */
        data class Departed(override val legIndex: Int, override val stopIndex: Int, override val at: Date) : Update()

        /** La rame roule encore : pas d'arrivée à cet arrêt avant `at`. */
        data class NotBefore(override val legIndex: Int, override val stopIndex: Int, override val at: Date) : Update()
    }

    var legID: String? = null; private set
    /** Dernière station où la rame s'est arrêtée (ou qu'elle a quittée). */
    var station: Int? = null; private set
    var dockedSince: Date? = null; private set
    var departedAt: Date? = null; private set
    var movingSince: Date? = null; private set
    var stoppedSince: Date? = null; private set
    /** Départ du quai de montée détecté, à confirmer (un escalator vibre aussi quelques secondes). */
    var pendingBoarding: Date? = null; private set
    private var holdStarted: Date? = null
    private var holdLimit: Date? = null
    private var holdCap: Date? = null
    /** L'arrêt à quai vient d'une autre source (bouton, Wi-Fi de la station) : pas seulement des capteurs. */
    private var confirmed = false

    /** Où en était la rame avant l'arrêt en cours, vu par les seuls capteurs. */
    private data class Before(val station: Int? = null, val departedAt: Date? = null)

    private var beforeStop: Before? = null
    /** Station quittée d'après les seuls capteurs (départ senti après un arrêt à quai), jusqu'à l'arrêt suivant. */
    private var leftStation: Int? = null
    /** Un arrêt senti qui n'est pas une station, sans station connue : le départ qui suit n'est pas celui d'une station. */
    private var stopBetweenStations = false
    private var lastTick: Date? = null
    private var calmTime: TimeInterval = 0.0
    private var stopSuspected = false

    companion object {
        /** Un arrêt plus tôt que 65 % du temps prévu jusqu'à la station suivante est un arrêt en pleine voie. */
        const val inBetweenRatio = 0.65

        /** RER et trains : leurs horaires sont larges ; la limite descend à 50 %. */
        fun inBetweenRatio(mode: TransitMode?): Double =
            if (mode == TransitMode.rer || mode == TransitMode.train) 0.5 else inBetweenRatio

        /** Un départ du quai de montée est retenu après 25 s de marche continue. */
        const val boardingConfirmation: TimeInterval = 25.0

        /** Arrêt le plus court d'une rame à une station ; bus et tram : pas de règle. */
        fun minimumDwell(mode: TransitMode?): TimeInterval? = when (mode) {
            TransitMode.metro, TransitMode.rer, TransitMode.train, TransitMode.other -> 10.0
            else -> null
        }

        /** Calme (pas de poussée) au-delà duquel un arrêt a pu échapper aux capteurs. */
        const val calmBeforeMissedStop: TimeInterval = 15.0

        /** Avance maximale d'un départ détecté au quai de montée sur l'heure prévue. */
        fun earlyBoarding(mode: TransitMode?): TimeInterval = if (mode?.isFrequent == true) 180.0 else 45.0
    }

    private fun reset() {
        legID = null; station = null; dockedSince = null; departedAt = null; movingSince = null; stoppedSince = null
        pendingBoarding = null; holdStarted = null; holdLimit = null; holdCap = null; confirmed = false
        beforeStop = null; leftStation = null; stopBetweenStations = false; lastTick = null; calmTime = 0.0
        stopSuspected = false
    }

    /**
     * Une autre source (baromètre, Wi-Fi des stations, recalage à la main) sait où est la rame :
     * partie de `stopIndex` à `departedAt`, ou à quai à `stopIndex` depuis `dockedAt`.
     */
    fun sync(legID: String, stopIndex: Int, departedAt: Date?, dockedAt: Date? = null) {
        if (this.legID != legID) {
            reset()
            this.legID = legID
        }
        station = stopIndex
        this.departedAt = departedAt
        dockedSince = dockedAt
        pendingBoarding = null
        holdStarted = null
        holdLimit = null
        holdCap = null
        confirmed = dockedAt != null
        beforeStop = null
        leftStation = null
        stopBetweenStations = false
        calmTime = 0.0
        stopSuspected = false
    }

    /** Un arrêt senti par les capteurs a été écarté (le GPS voyait la rame lancée, loin de toute station). */
    fun noteIgnoredStop(leg: Leg) {
        follow(leg)
        if (station == null) stopBetweenStations = true
    }

    /** À quai, d'après les capteurs, à cet arrêt de la section en cours. */
    fun dockedStop(leg: Leg): StopTime? {
        val s = station ?: return null
        if (leg.id != legID || dockedSince == null || s !in leg.stops.indices) return null
        return leg.stops[s]
    }

    private fun follow(leg: Leg) {
        if (leg.id == legID) return
        reset()
        legID = leg.id
    }

    /** `riding` : vrai à bord de la section `legIndex`, faux tant qu'on l'attend sur le quai. */
    fun handle(event: TrainMotionEvent, journey: Journey, legIndex: Int, riding: Boolean): Update? {
        if (legIndex !in journey.legs.indices) return null
        val leg = journey.legs[legIndex]
        if (leg.kind != Leg.Kind.transit || leg.stops.size < 2) return null
        follow(leg)
        val last = leg.stops.size - 1
        val t = event.at
        val gapStart = event.gapStart
        if (gapStart != null) {
            // Mesures interrompues (téléphone en main, marche) : ce qu'on savait de la rame est périmé.
            station = null
            dockedSince = null
            departedAt = null
            pendingBoarding = null
            confirmed = false
            beforeStop = null
            leftStation = null
            stopBetweenStations = false
        }
        calmTime = 0.0
        stopSuspected = false

        when (event.kind) {
            TrainMotionEvent.Kind.moving -> {
                movingSince = t
                stoppedSince = null
                holdStarted = null
                holdLimit = null
                holdCap = null
                // Reparti d'un arrêt en pleine voie (ou écarté par le GPS) : pas d'une station.
                val betweenStations = stopBetweenStations
                stopBetweenStations = false
                if (!riding) {
                    // Sur le quai : la rame part-elle avec nous ? À confirmer dans `tick`.
                    var boarding = t
                    if (gapStart != null && leg.departure >= gapStart - 30.0 && leg.departure <= t) boarding = leg.departure
                    val gap = boarding.timeIntervalSince(leg.departure)
                    if (gap >= -earlyBoarding(leg.line?.mode) && gap <= 600) pendingBoarding = boarding
                    return null
                }
                // Repartie pendant l'interruption : on ne sait pas quand. L'horaire reste tel quel.
                if (gapStart != null) return null
                val s = station
                val since = dockedSince
                if (s != null && since != null) {
                    dockedSince = null
                    // Arrêt trop court pour une station, vu par les seuls capteurs : arrêtée au signal avant la gare.
                    val back = beforeStop
                    val shortest = minimumDwell(leg.line?.mode)
                    if (!confirmed && back != null && shortest != null && t.timeIntervalSince(since) < shortest) {
                        station = back.station
                        departedAt = back.departedAt
                        beforeStop = null
                        return Update.NotBefore(legIndex, s, t + 10.0)
                    }
                    beforeStop = null
                    departedAt = t
                    leftStation = s
                    return if (s < last) Update.Departed(legIndex, s, t) else null
                }
                if (station != null || betweenStations) return null
                // Premier départ observé : à quelle station étions-nous d'après les horaires ?
                val candidates = leg.stops.indices.filter { k ->
                    k < last && t >= leg.stops[k].arrival - 90.0 &&
                        t <= TripTracker.dwellEnd(leg.stops[k]) + 120.0 &&
                        (k > 0 || t >= leg.stops[0].departure - earlyBoarding(leg.line?.mode))
                }
                val k = candidates.minByOrNull { abs(t.timeIntervalSince(leg.stops[it].departure)) } ?: return null
                station = k
                departedAt = t
                return Update.Departed(legIndex, k, t)
            }

            TrainMotionEvent.Kind.stopped -> {
                stoppedSince = t
                movingSince = null
                pendingBoarding = null
                holdStarted = null
                holdLimit = null
                holdCap = null
                if (!riding) return null
                val left = leftStation
                leftStation = null
                val st = station
                val dep = departedAt
                val known = st != null && dep != null
                val from: Int
                val leftAt: Date
                if (st != null && dep != null) {
                    from = st
                    leftAt = dep
                } else {
                    from = leg.stops.indexOfLast { it.departure <= t }.let { if (it < 0) 0 else it }
                    leftAt = leg.stops[from].departure
                }
                if (from >= last) return null
                val elapsed = t.timeIntervalSince(leftAt)
                val before = if (known) Before(from, leftAt) else Before()
                if (elapsed < 20) {
                    // Départ vu en retard : si l'arrêt tombe à l'heure prévue de la station suivante, c'est elle.
                    val j = from + 1
                    if (!(j <= last && abs(t.timeIntervalSince(leg.stops[j].arrival)) <= 20)) {
                        // RER et trains : repartie il y a quelques secondes d'après les seuls capteurs, et déjà
                        // arrêtée, la rame n'en était pas partie. Pas au métro (stations proches).
                        val mode = leg.line?.mode
                        if (left != from || elapsed !in 0.0..<10.0 ||
                            (mode != TransitMode.rer && mode != TransitMode.train)) return null
                        beforeStop = null
                        stopBetweenStations = false
                        dockedSince = t
                        departedAt = null
                        // Même quai, même arrivée. La durée déjà passée à quai ne doit pas être ajoutée une seconde fois.
                        return Update.Departed(legIndex, from, t + 10)
                    }
                    beforeStop = before
                    confirmed = false
                    stopBetweenStations = false
                    station = j
                    dockedSince = t
                    departedAt = null
                    return Update.Docked(legIndex, j, t)
                }
                val plannedStart = leg.stops[from].departure
                var bestIndex: Int? = null
                var bestScore = 0.0
                for (j in (from + 1)..last) {
                    val expected = max(30.0, leg.stops[j].arrival.timeIntervalSince(plannedStart))
                    val ratio = elapsed / expected
                    if (ratio < inBetweenRatio(leg.line?.mode)) continue
                    // Un arrêt ressenti à mi-parcours ne suffit pas à gagner plus d'une minute sur un long tronçon.
                    if (ratio < inBetweenRatio && expected - elapsed > 60) continue
                    val score = abs(ln(ratio))
                    if (bestIndex == null || score < bestScore) {
                        bestIndex = j
                        bestScore = score
                    }
                }
                val j = bestIndex
                if (j == null) {
                    // Arrêt en pleine voie.
                    if (station == null) stopBetweenStations = true
                    return null
                }
                beforeStop = before
                confirmed = false
                stopBetweenStations = false
                station = j
                dockedSince = t
                departedAt = null
                // Arrêtée pendant l'interruption : l'heure prévue d'arrivée, si elle y tombe ; sinon la reprise.
                var arrival = t
                if (gapStart != null && leg.stops[j].arrival >= gapStart && leg.stops[j].arrival <= t) arrival = leg.stops[j].arrival
                return Update.Docked(legIndex, j, arrival)
            }
        }
    }

    /**
     * Appelé régulièrement : confirme un départ du quai de montée, retient la rame à quai tant qu'elle ne repart pas,
     * et en marche tant qu'elle n'est pas arrivée. `pushing` : les capteurs sentent la rame accélérer ou freiner (vrai),
     * rien (faux), ou ne mesurent pas (null).
     */
    fun tick(now: Date, journey: Journey, legIndex: Int, riding: Boolean, phase: TrainMotionPhase, pushing: Boolean? = null): Update? {
        if (legIndex !in journey.legs.indices) return null
        val leg = journey.legs[legIndex]
        if (leg.kind != Leg.Kind.transit || leg.stops.size < 2) return null
        follow(leg)
        val last = leg.stops.size - 1
        val dt = lastTick?.let { min(5.0, max(0.0, now.timeIntervalSince(it))) } ?: 0.0
        lastTick = now
        if (pushing == true) {
            calmTime = 0.0
        } else {
            // Calme, ou rien de mesuré : 15 s sans poussée, un arrêt a pu échapper aux capteurs.
            calmTime += dt
            if (calmTime >= calmBeforeMissedStop) stopSuspected = true
        }

        // Départ du quai de montée confirmé : c'est l'heure vue qui compte.
        val boarding = pendingBoarding
        if (boarding != null && phase == TrainMotionPhase.moving && station == null &&
            now.timeIntervalSince(boarding) >= boardingConfirmation
        ) {
            pendingBoarding = null
            station = 0
            departedAt = boarding
            dockedSince = null
            return Update.Departed(legIndex, 0, boarding)
        }
        if (!riding) return null

        // Toujours à quai alors que l'horaire la fait repartir (jusqu'à 5 min), par pas de 10 s.
        val s = station
        val since = dockedSince
        if (phase == TrainMotionPhase.stopped && s != null && since != null && s < last &&
            now >= leg.stops[s].departure - 2.0 && now.timeIntervalSince(since) <= 300
        ) {
            return Update.Departed(legIndex, s, now + 10.0)
        }

        // Toujours en marche alors que l'horaire la voit arrivée : on attend l'arrêt,
        // dans la limite de 60 % du temps de parcours prévu (un arrêt a pu nous échapper).
        val left = departedAt
        if (phase == TrainMotionPhase.moving && s != null && left != null && s < last) {
            val next = leg.stops[s + 1]
            if (now < next.arrival - 2.0) return null
            if (holdStarted == null) {
                holdStarted = now
                val run = max(30.0, next.arrival.timeIntervalSince(left))
                holdLimit = now + max(45.0, run * 0.6)
                holdCap = now + max(120.0, run * 1.5)
            }
            // La rame accélère ou freine encore : elle roule, on l'attend plus longtemps.
            val limit0 = holdLimit
            val cap = holdCap
            if (pushing == true && !stopSuspected && limit0 != null && cap != null) {
                holdLimit = minOf2(cap, maxOf2(limit0, now + 20.0))
            }
            val limit = holdLimit
            if (limit == null || now >= limit) return null
            return Update.NotBefore(legIndex, s + 1, now + 10.0)
        }
        return null
    }
}

// Arrêt senti alors que le GPS voyait la rame lancée

object SensorStopCheck {
    /**
     * Le GPS voyait la rame lancée (`speed` m/s à `fixAt`) peu avant un arrêt senti par les capteurs (commencé à
     * `stopAt`) : cet arrêt peut-il être une station ? Oui si une station de la section est à portée dans le temps écoulé,
     * et pas trop près pour freiner.
     */
    fun gpsAllowsStop(leg: Leg, position: Coordinate, accuracy: Double, speed: Double, fixAt: Date, stopAt: Date): Boolean {
        if (speed < 3 || leg.kind != Leg.Kind.transit) return true
        val elapsed = stopAt.timeIntervalSince(fixAt)
        // Le GPS la voyait rouler quand l'arrêt aurait commencé.
        if (elapsed < -3) return false
        if (elapsed > 120) return true
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return true
        val mode = leg.line?.mode ?: TransitMode.other
        val cum = PolylineMath.cumulative(track)
        val here = PolylineMath.project(position, track, cum)
        val t = max(0.0, elapsed)
        val reach = min(speed * t + 0.5 * mode.typicalAcceleration * t * t, max(speed, highestSpeed(mode)) * t)
        // Freinage d'urgence (1,5 m/s²) : plus près, la rame ne peut pas s'y arrêter.
        val braking = speed * speed / 3
        val margin = max(0.0, accuracy) + mode.platformLength / 2 + 30
        return leg.stops.any { stop ->
            val c = stop.coordinate ?: return@any false
            val ahead = PolylineMath.project(c, track, cum) - here
            ahead >= braking - margin && ahead <= reach + margin
        }
    }

    /** Vitesse la plus haute d'une rame (m/s), large. */
    fun highestSpeed(mode: TransitMode): Double = when (mode) {
        TransitMode.rer, TransitMode.train -> 40.0
        TransitMode.metro, TransitMode.other, TransitMode.bus -> 25.0
        TransitMode.tram -> 20.0
        TransitMode.cable -> 10.0
    }
}

// Sur le quai : les capteurs ont-ils senti la rame partir ?

/**
 * Sur le quai sans GPS (sous terre) : les capteurs écoutaient-ils quand la rame devait partir, sans rien sentir partir ?
 * 15 s d'écoute d'affilée dès l'heure de départ sans départ senti, c'est qu'on est resté sur le quai.
 */
class PlatformListening {
    data class Span(var from: Date, var to: Date)

    val spans = mutableListOf<Span>()
    /** Dernier départ senti (début de la poussée). */
    var lastDeparture: Date? = null; private set

    companion object {
        /** Écoute nécessaire, d'affilée, à partir de l'heure de départ. */
        const val needed: TimeInterval = 15.0
    }

    /** Les capteurs mesurent-ils (pas de geste, pas de marche) en ce moment ? Appelé environ chaque seconde. */
    fun note(listening: Boolean, at: Date) {
        spans.removeAll { at.timeIntervalSince(it.to) > 900 }
        if (!listening) return
        val last = spans.lastOrNull()
        if (last != null && at.timeIntervalSince(last.to) <= 2.5 && at >= last.to) last.to = at
        else spans.add(Span(at, at))
    }

    /** Un départ de rame senti par les capteurs, commencé à `at`. */
    fun noteDeparture(at: Date) {
        lastDeparture = maxOf2(lastDeparture ?: at, at)
    }

    /** La rame devait partir à `departure` : les capteurs écoutaient à ce moment-là et encore 15 s après, sans départ. */
    fun stayedOnPlatform(departure: Date, now: Date): Boolean {
        val felt = lastDeparture
        if (felt != null && felt >= departure - 30.0) return false
        val last = spans.lastOrNull() ?: return false
        if (now.timeIntervalSince(last.to) > 30) return false
        return spans.any { span ->
            span.from <= departure + 5.0 && span.to.timeIntervalSince(maxOf2(span.from, departure)) >= needed
        }
    }
}

/** Applique une observation des capteurs au trajet. */
fun Journey.applying(update: RideObserver.Update): Journey = when (update) {
    is RideObserver.Update.Docked -> arrived(update.legIndex, update.stopIndex, update.at)
    is RideObserver.Update.NotBefore -> {
        val leg = legs.getOrNull(update.legIndex)
        if (leg == null || update.stopIndex !in leg.stops.indices || leg.stops[update.stopIndex].arrival >= update.at) this
        else arrived(update.legIndex, update.stopIndex, update.at)
    }
    is RideObserver.Update.Departed -> departed(update.legIndex, update.stopIndex, update.at)
}

// Vitesse entre deux arrêts

/** Trajet entre deux arrêts : accélération, vitesse de croisière, freinage. */
object RunProfile {
    data class State(val distance: Double, val speed: Double)

    /** Distance parcourue (m) et vitesse (m/s) après `elapsed` secondes d'un trajet de `length` mètres en `duration` secondes. */
    fun state(elapsed: TimeInterval, duration: TimeInterval, length: Double, acceleration: Double): State {
        if (duration <= 0 || length <= 0) return State(if (elapsed >= duration) length else 0.0, 0.0)
        val t = min(duration, max(0.0, elapsed))
        var a = max(0.1, acceleration)
        // Trajet trop court pour atteindre une vitesse de croisière : accélérer puis freiner aussitôt.
        if (a * duration * duration / 4 <= length) a = 4 * length / (duration * duration)
        val disc = max(0.0, a * a * duration * duration - 4 * a * length)
        val cruise = (a * duration - sqrt(disc)) / 2
        val t1 = cruise / a
        if (t < t1) return State(0.5 * a * t * t, a * t)
        if (t <= duration - t1) return State(0.5 * a * t1 * t1 + cruise * (t - t1), cruise)
        val remaining = duration - t
        return State(length - 0.5 * a * remaining * remaining, a * remaining)
    }
}

/** Accélération et freinage typiques (m/s²). */
val TransitMode.typicalAcceleration: Double
    get() = when (this) {
        TransitMode.metro -> 1.0
        TransitMode.rer, TransitMode.train -> 0.7
        TransitMode.tram -> 0.9
        TransitMode.bus -> 0.9
        TransitMode.cable -> 0.5
        TransitMode.other -> 0.8
    }

// Sous terre ?

object Underground {
    /**
     * Le tronçon est-il probablement souterrain ? Le métro, presque partout ; le RER et le train, dans Paris et sous
     * La Défense ; le tram, le bus et le câble, jamais.
     */
    fun isLikely(mode: TransitMode?, at: Coordinate?): Boolean = when (mode) {
        TransitMode.metro -> true
        TransitMode.rer, TransitMode.train -> at != null && (contains(paris, at) || at.distance(laDefense) < 900)
        else -> false
    }

    val laDefense = Coordinate(48.8919, 2.2384)

    /** Le boulevard périphérique, à grands traits. */
    val paris: List<Coordinate> = listOf(
        48.8781 to 2.2825, 48.8946 to 2.3133, 48.8983 to 2.3593, 48.8977 to 2.3860,
        48.8885 to 2.3925, 48.8645 to 2.4085, 48.8470 to 2.4105, 48.8337 to 2.4024,
        48.8215 to 2.3693, 48.8190 to 2.3595, 48.8233 to 2.3254, 48.8323 to 2.2877,
        48.8379 to 2.2570, 48.8478 to 2.2585, 48.8605 to 2.2690,
    ).map { Coordinate(it.first, it.second) }

    fun contains(polygon: List<Coordinate>, point: Coordinate): Boolean {
        var inside = false
        var j = polygon.size - 1
        for (i in polygon.indices) {
            val a = polygon[i]
            val b = polygon[j]
            if ((a.latitude > point.latitude) != (b.latitude > point.latitude)) {
                val x = (b.longitude - a.longitude) * (point.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude
                if (point.longitude < x) inside = !inside
            }
            j = i
        }
        return inside
    }
}

// Descente

object Alighting {
    /**
     * Le GPS revient (sortie de la gare) et montre qu'on est descendu : au quai d'arrivée sans rouler,
     * ou déjà sur le chemin à pied qui suit, loin de la voie.
     */
    fun byGPS(leg: Leg, next: Leg?, position: Coordinate, speed: Double?, now: Date): Boolean {
        val alight = leg.alightingStop ?: return false
        val mode = leg.line?.mode ?: return false
        if (leg.kind != Leg.Kind.transit || (speed ?: 0.0) >= 3 || now < alight.arrival - 600.0) return false
        // Pendant le freinage final la rame est déjà dans le rayon du quai.
        val stopped = speed != null && speed < 1
        val stop = alight.coordinate
        if (stopped && stop != null && position.distance(stop) <= mode.atStopTolerance + 30) return true
        if (next == null || next.kind == Leg.Kind.transit || next.path.size < 2 || stop == null || position.distance(stop) > 800) return false
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        return PolylineMath.distance(position, next.path) <= 40 && PolylineMath.distance(position, track) >= 120
    }

    /**
     * Passe validé alors qu'on croit être dans ce bus ou ce tram : est-ce la sortie (descendu, entrée de la ligne
     * suivante) ? Il faut que le GPS montre qu'on n'y est plus ; sans GPS, tout près de l'arrivée seulement.
     */
    fun validationLeavesRide(
        leg: Leg, next: Leg?, position: Coordinate?, accuracy: Double?, speed: Double?,
        stopsRemaining: Int?, now: Date,
    ): Boolean {
        if (position != null && accuracy != null && accuracy >= 0 && accuracy <= 65) {
            // À la vitesse d'un véhicule : on y est encore.
            if ((speed ?: 0.0) >= 3) return false
            val mode = leg.line?.mode ?: TransitMode.bus
            val stop = leg.alightingStop?.coordinate
            if (stop != null && position.distance(stop) <= mode.atStopTolerance + 200) return true
            val boarding = next?.boardingStop?.coordinate
            if (next != null && boarding != null &&
                position.distance(boarding) <= (next.line?.mode ?: TransitMode.bus).atStopTolerance + 150
            ) return true
            return false
        }
        return (stopsRemaining ?: 99) <= 1 || leg.arrival.timeIntervalSince(now) < 120
    }

    /**
     * En surface, le GPS voit la rame encore lancée avant l'arrêt de descente : elle n'y sera pas avant l'heure renvoyée
     * (vitesse actuelle, puis freinage). `null` si elle est à quai ou presque, trop lente, loin de la ligne, GPS imprécis.
     */
    fun earliestArrival(leg: Leg, position: Coordinate, accuracy: Double, speed: Double?, now: Date): Date? {
        val stop = leg.alightingStop?.coordinate
        if (leg.kind != Leg.Kind.transit || speed == null || speed < 3 || accuracy > 65 || stop == null) return null
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return null
        val cum = PolylineMath.cumulative(track)
        val fit = PolylineMath.fit(position, track, cum) ?: return null
        if (!fit.fits(max(80.0, accuracy + 30))) return null
        // En queue de rame, on s'arrête jusqu'à 0,4 longueur de rame avant le point de l'arrêt.
        val rear = 0.4 * (leg.line?.mode ?: TransitMode.other).platformLength
        val remaining = PolylineMath.project(stop, track, cum) - fit.along - rear
        if (remaining <= 40) return null
        val a = max(0.5, (leg.line?.mode ?: TransitMode.other).typicalAcceleration)
        return now + (remaining / speed + speed / (2 * a))
    }

    /**
     * Arrêtée ou lente, la rame est encore nettement avant l'arrêt de descente d'après un GPS précis : elle n'y sera pas
     * avant l'heure renvoyée, même à sa vitesse la plus haute. `null` près de l'arrêt, loin de la ligne, ou GPS imprécis.
     */
    fun stillBefore(leg: Leg, position: Coordinate, accuracy: Double, now: Date): Date? {
        val mode = leg.line?.mode
        val stop = leg.alightingStop?.coordinate
        if (leg.kind != Leg.Kind.transit || accuracy > 50 || mode == null || stop == null) return null
        val margin = if (mode.sharesTheRoad) max(60.0, mode.atStopTolerance + 30) else max(150.0, mode.atStopTolerance + 100)
        // À vol d'oiseau aussi : une ligne qui repasse près de l'arrêt ne fait pas croire qu'on en est loin.
        if (position.distance(stop) <= margin * 0.8) return null
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return null
        val cum = PolylineMath.cumulative(track)
        val fit = PolylineMath.fit(position, track, cum) ?: return null
        if (!fit.fits(max(60.0, accuracy + 25))) return null
        val remaining = PolylineMath.project(stop, track, cum) - fit.along
        if (remaining <= margin) return null
        return now + max(10.0, remaining / topSpeed(mode))
    }

    /** La vitesse la plus haute d'une rame de ce mode (m/s) : pour une arrivée « au plus tôt ». */
    fun topSpeed(mode: TransitMode): Double = when (mode) {
        TransitMode.rer, TransitMode.train -> 36.0
        TransitMode.metro -> 22.0
        TransitMode.tram -> 17.0
        TransitMode.cable -> 8.0
        TransitMode.bus, TransitMode.other -> 14.0
    }

    /**
     * Des pas après un arrêt vu : la rame est à quai à l'arrêt de descente (ou arrêtée tout près de l'heure
     * d'arrivée), on marche, on est descendu. Sans arrêt vu, il faut une vraie marche.
     */
    fun byWalking(leg: Leg, dockedStop: Int?, motion: TrainMotionPhase, walkingFor: TimeInterval = 0.0, now: Date): Boolean {
        if (leg.kind != Leg.Kind.transit || leg.stops.size < 2) return false
        val last = leg.stops.size - 1
        if (dockedStop == last) return true
        if (dockedStop != null && dockedStop < last - 1) return false
        val arrival = leg.stops[last].arrival
        if (motion == TrainMotionPhase.stopped) {
            val window = if (dockedStop == last - 1) 60.0 else 150.0
            return now >= arrival - window
        }
        return walkingFor >= walkOff && now >= arrival - 60.0
    }

    /** Marche continue qui dit, sans arrêt vu, qu'on est descendu. */
    const val walkOff: TimeInterval = 20.0
}

// Station repérée par le Wi-Fi ou les antennes

/**
 * Sous terre, le téléphone se place souvent grâce au Wi-Fi et aux antennes des stations : quand la rame entre dans une
 * station, la position saute dessus. On ne réagit qu'à un saut de position vers une nouvelle station, plus loin sur la
 * ligne ; un grand écart avec l'horaire doit être confirmé par une deuxième position.
 */
class StationFixTracker {
    var legID: String? = null; private set
    /** Dernière station reconnue, et quand. */
    var station: Int? = null; private set
    var seenAt: Date? = null; private set
    private var lastFix: Coordinate? = null
    private var lastFixAt: Date? = null
    /** Station vue une fois, en attente de confirmation (grand recalage). */
    private var pending: Pair<Int, Date>? = null

    private fun reset() {
        legID = null; station = null; seenAt = null; lastFix = null; lastFixAt = null; pending = null
    }

    companion object {
        /** La station de la section où se trouve une position Wi-Fi ou antennes, s'il n'y a pas de doute. */
        fun station(near: Coordinate, accuracy: Double, leg: Leg): Int? {
            if (accuracy < 0 || accuracy > 150) return null
            val distances = leg.stops.mapIndexedNotNull { k, stop -> stop.coordinate?.let { k to near.distance(it) } }
            val best = distances.minByOrNull { it.second } ?: return null
            if (best.second > max(150.0, accuracy + 50)) return null
            // Une autre station presque aussi proche : on ne sait pas laquelle.
            val second = distances.filter { it.first != best.first }.minOfOrNull { it.second }
            if (second != null && second < max(best.second * 2, best.second + 250)) return null
            return best.first
        }
    }

    /** La station repérée est désormais `k` (recalage à la main, par exemple). */
    fun set(station: Int, legID: String, at: Date) {
        if (this.legID != legID) reset()
        this.legID = legID
        this.station = station
        seenAt = at
        pending = null
    }

    /**
     * Une position (Wi-Fi ou antennes, `accuracy` en mètres, datée `at`) pendant la section `legIndex`, à bord ou sur le
     * quai : à une nouvelle station, la rame y est.
     */
    fun observe(fix: Coordinate, accuracy: Double, at: Date, journey: Journey, legIndex: Int, now: Date): RideObserver.Update? {
        if (legIndex !in journey.legs.indices) return null
        val leg = journey.legs[legIndex]
        if (leg.kind != Leg.Kind.transit || leg.stops.size < 2) return null
        if (legID != leg.id) {
            reset()
            legID = leg.id
        }
        // Une position déjà vue, ou trop vieille.
        val previousAt = lastFixAt
        if (now.timeIntervalSince(at) > 15 || (previousAt != null && at <= previousAt)) return null
        val previous = lastFix
        lastFix = fix
        lastFixAt = at
        // La station de montée ne dit rien (la position y reste souvent collée après le départ).
        val k = StationFixTracker.station(fix, accuracy, leg) ?: return null
        if (k <= 0) return null
        // Jamais en arrière, ni deux fois la même station.
        val current = station
        if (current != null && k <= current) return null
        // Il faut un saut de position vers cette station, ou la confirmation d'un saut déjà vu.
        val jumped = previous?.let { it.distance(fix) >= 80 } ?: false
        val p = pending
        val confirming = p != null && p.first == k && at.timeIntervalSince(p.second) >= 5 && at.timeIntervalSince(p.second) <= 45
        if (!jumped && !confirming) return null
        val gap = at.timeIntervalSince(leg.stops[k].arrival)
        // Plus de 6 min d'écart avec l'horaire : une position fausse plutôt qu'une rame si décalée.
        if (abs(gap) > 360) return null
        // Gros recalage (plus de 2 min 30) : confirmé par une deuxième position sur la même station.
        if (abs(gap) > 150 && !confirming) {
            pending = k to at
            return null
        }
        pending = null
        station = k
        seenAt = at
        // Déjà à l'heure à cette station : rien à recaler.
        if (abs(gap) <= 30) return null
        return RideObserver.Update.Docked(legIndex, k, at)
    }
}
