package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.max

// Récapitulatif d'un trajet : distances, arrêts, retards, étapes déjà faites.

/** « 80 m », « 450 m », « 1,2 km », « 12 km ». */
fun LigneFormat.distance(meters: Double): String {
    val m = max(0.0, meters)
    if (m < 1000) return tr("%@ m", ((m / 10).roundedSwift() * 10).toInt())
    if (m < 10_000) return posix("%.1f km", m / 1000).replace(".", ",")
    return tr("%@ km", (m / 1000).roundToIntSwift())
}

/** « +3 min », « −2 min », nil à moins d'une minute. */
fun LigneFormat.delay(seconds: TimeInterval): String? {
    val minutes = (seconds / 60).roundToIntSwift()
    if (minutes == 0) return null
    return if (minutes > 0) tr("+%@ min", minutes) else tr("−%@ min", -minutes)
}

/** Longueur parcourue (m) : le tracé s'il existe, sinon d'arrêt en arrêt, sinon la ligne droite entre les extrémités. */
val Leg.distance: Double
    get() {
        if (path.size >= 2) return PolylineMath.cumulative(path).lastOrNull() ?: 0.0
        val points = stops.mapNotNull { it.coordinate }
        if (points.size >= 2) return PolylineMath.cumulative(points).lastOrNull() ?: 0.0
        val a = from?.coordinate ?: return 0.0
        val b = to?.coordinate ?: return 0.0
        return a.distance(b)
    }

/** Arrêts entre la montée et la descente. */
val Leg.intermediateStops: List<StopTime> get() = if (stops.size > 2) stops.subList(1, stops.size - 1) else emptyList()

/** Nombre d'arrêts parcourus jusqu'à la descente. */
val Leg.stopCount: Int get() = max(0, stops.size - 1)

/** Retard au départ par rapport à l'horaire théorique (positif : en retard). */
val Leg.departureDelay: TimeInterval
    get() {
        val first = stops.firstOrNull() ?: return 0.0
        val base = first.baseDeparture ?: return 0.0
        return first.departure.timeIntervalSince(base)
    }

val Leg.arrivalDelay: TimeInterval
    get() {
        val last = stops.lastOrNull() ?: return 0.0
        val base = last.baseArrival ?: last.baseDeparture ?: return 0.0
        return last.arrival.timeIntervalSince(base)
    }

/** Retard à l'arrivée sur l'horaire théorique. */
val StopTime.arrivalDelay: TimeInterval
    get() {
        val base = baseArrival ?: baseDeparture ?: return 0.0
        return arrival.timeIntervalSince(base)
    }

val Journey.walkingDistance: Double
    get() = legs.filter { it.kind == Leg.Kind.walk || it.kind == Leg.Kind.transfer }.sumOf { it.distance }

val Journey.transitDistance: Double get() = transitLegs.sumOf { it.distance }

/** Temps passé à attendre sur les quais. */
val Journey.waitingDuration: TimeInterval
    get() {
        var total = 0.0
        for ((index, leg) in legs.withIndex()) {
            if (leg.kind != Leg.Kind.transit) continue
            val previous = legs.subList(0, index).lastOrNull { it.kind != Leg.Kind.wait && it.duration > 0 }
            if (previous != null) total += max(0.0, leg.departure.timeIntervalSince(previous.arrival))
        }
        return total
    }

/** Où en est chaque étape pendant le guidage. */
enum class LegStatus { done, current, upcoming }

/** Étape faite, en cours ou à venir (sans guidage : tout est à venir). */
fun TripProgress.status(ofLeg: Int): LegStatus {
    if (phase == TripProgress.Phase.arrived) return LegStatus.done
    if (phase == TripProgress.Phase.notStarted) return LegStatus.upcoming
    val current = legIndex ?: return LegStatus.upcoming
    if (ofLeg < current) return LegStatus.done
    return if (ofLeg == current) LegStatus.current else LegStatus.upcoming
}

// Étapes en phrases

/**
 * Une étape du trajet, dite en clair : « Prenez le RER C direction Musée d'Orsay », « Changez à Saint-Michel »,
 * « Marchez jusqu'à … ».
 */
data class RouteStep(
    val id: String,
    val kind: Kind,
    /** Section du trajet concernée (la rame pour `ride`, la marche sinon). */
    val legIndex: Int?,
    /** Heure du début de l'étape (heure d'arrivée pour `arrive`). */
    val time: Date,
    /** Heure prévue avant les retards, quand elle diffère d'au moins une minute. */
    val plannedTime: Date?,
    val title: String,
    /** Phrases de détail, dans l'ordre. */
    val details: List<String>,
    val line: LineInfo?,
    val duration: TimeInterval,
) {
    enum class Kind { walk, ride, change, arrive }
}

object RouteSteps {
    private val missionPattern = Regex("^[A-Z]{4}$")

    internal fun place(name: String?): String = LigneFormat.shortName(name ?: "")

    fun make(journey: Journey): List<RouteStep> {
        val legs = journey.legs
        val transitIndices = legs.indices.filter { legs[it].kind == Leg.Kind.transit }
        val steps = ArrayList<RouteStep>()

        for (index in legs.indices) {
            val leg = legs[index]
            val previousTransit = transitIndices.lastOrNull { it < index }
            val nextTransit = transitIndices.firstOrNull { it > index }

            when (leg.kind) {
                Leg.Kind.transit -> {
                    // Deux rames de suite sans marche : on change sur place.
                    val wait = waitBefore(index, legs)
                    val line = leg.line
                    if (previousTransit != null && legs.subList(previousTransit + 1, index)
                            .none { (it.kind == Leg.Kind.walk || it.kind == Leg.Kind.transfer) && it.duration >= 30 }
                    ) {
                        steps.add(change(legs[previousTransit], null, leg, journey, index))
                    } else if (previousTransit == null && wait != null && wait >= 60 && line != null) {
                        steps.add(
                            RouteStep(
                                "wait-$index", RouteStep.Kind.change, index, leg.departure - wait, null,
                                tr("Attendez %@ sur le quai", article(line)),
                                listOf(tr("Départ dans %@, à %@", LigneFormat.duration(wait), LigneFormat.time(leg.departure))),
                                line, wait,
                            ),
                        )
                    }
                    steps.add(ride(leg, index, journey))
                }
                Leg.Kind.walk, Leg.Kind.transfer -> {
                    if (leg.duration < 30) continue
                    if (previousTransit != null && nextTransit != null) {
                        steps.add(change(legs[previousTransit], leg, legs[nextTransit], journey, index))
                    } else if (nextTransit != null) {
                        val target = place(legs[nextTransit].boardingStop?.name ?: leg.to?.name)
                        val details = mutableListOf(tr("%@ à pied · %@", LigneFormat.duration(leg.duration), LigneFormat.distance(leg.distance)))
                        leg.access?.let { details.add(tr("Entrez par l'%@", it.label(tr("accès")))) }
                        steps.add(
                            RouteStep(
                                "walk-$index", RouteStep.Kind.walk, index, leg.departure, null,
                                tr("Marchez jusqu'à %@", target), details, null, leg.duration,
                            ),
                        )
                    } else {
                        val target = place(leg.to?.name ?: journey.destination?.name)
                        val details = mutableListOf(tr("%@ à pied · %@", LigneFormat.duration(leg.duration), LigneFormat.distance(leg.distance)))
                        val access = leg.access
                        if (previousTransit != null && access != null) details.add(0, tr("Prenez la %@", access.label(tr("sortie"))))
                        steps.add(
                            RouteStep(
                                "walk-$index", RouteStep.Kind.walk, index, leg.departure, null,
                                tr("Marchez jusqu'à %@", target), details, null, leg.duration,
                            ),
                        )
                    }
                }
                Leg.Kind.wait -> continue
            }
        }

        steps.add(
            RouteStep(
                "arrive", RouteStep.Kind.arrive, null, journey.arrival, null,
                tr("Arrivée à %@", place(journey.destination?.name ?: "destination")), emptyList(), null, 0.0,
            ),
        )
        return steps
    }

    /** « le RER B », « le métro 9 », « le bus 20 ». */
    internal fun article(line: LineInfo): String = VoiceScript.line(line)

    internal fun ride(leg: Leg, index: Int, journey: Journey): RouteStep {
        val line = leg.line
        val first = leg.boardingStop
        val last = leg.alightingStop
        val details = ArrayList<String>()
        if (first != null) details.add(tr("Montez à %@ · %@", place(first.name), LigneFormat.time(first.departure)))
        if (last != null) details.add(tr("Descendez à %@ · %@", place(last.name), LigneFormat.time(last.arrival)))
        // La ponctualité habituelle de cette ligne à cet arrêt, à cette heure.
        leg.reliability?.let { details.add(it.label) }
        // Le bus le soir : descendre entre deux arrêts, sur demande.
        if (NightBus.offersStopOnRequest(leg)) {
            details.add(tr("Après 22 h : descente à la demande entre deux arrêts, prévenez le conducteur"))
        }
        // La sortie à prendre, et la voiture où monter pour en être au plus près.
        val exit = StationExits.exit(index, journey)
        if (exit != null) {
            var text = exit.label(tr("Sortie"))
            val position = StationExits.boardingPosition(leg, exit)
            if (position != null && position != BoardingPosition.partout) text += " · ${position.advice.lowercase()}"
            details.add(text)
        }
        val facts = mutableListOf(LigneFormat.stops(leg.stopCount), LigneFormat.duration(leg.duration))
        val mission = line?.headsign
        if (mission != null && (line.mode == TransitMode.rer || line.mode == TransitMode.train) && missionPattern.matches(mission)) {
            facts.add(tr("mission %@", mission))
        }
        details.add(facts.joinToString(" · "))
        val planned = first?.baseDeparture?.takeIf { abs(it.timeIntervalSince(leg.departure)) >= 60 }
        val title = line?.let { tr("Prenez %@ direction %@", article(it), place(it.shortDirection)) } ?: tr("Prenez le transport")
        return RouteStep("ride-$index", RouteStep.Kind.ride, index, leg.departure, planned, title, details, line, leg.duration)
    }

    internal fun change(previous: Leg, walk: Leg?, next: Leg, journey: Journey, index: Int): RouteStep {
        val station = place(previous.alightingStop?.name ?: previous.to?.name)
        val details = ArrayList<String>()
        val line = next.line
        if (walk != null && line != null) {
            val target = place(next.boardingStop?.name)
            val towards = if (target.isEmpty() || target == station) tr("vers %@", article(line)) else tr("vers %@ à %@", article(line), target)
            details.add(tr("%@ à pied %@", LigneFormat.duration(walk.duration), towards))
        } else if (line != null) {
            details.add(tr("Même gare : prenez %@", article(line)))
        }
        val ready = walk?.arrival ?: previous.arrival
        val wait = next.departure.timeIntervalSince(ready)
        if (wait >= 60) details.add(tr("Attente %@ · départ à %@", LigneFormat.duration(wait), LigneFormat.time(next.departure)))
        return RouteStep(
            "change-$index", RouteStep.Kind.change, if (walk == null) null else index, walk?.departure ?: previous.arrival,
            null, tr("Changez à %@", station), details, next.line,
            next.departure.timeIntervalSince(walk?.departure ?: previous.arrival),
        )
    }

    internal fun waitBefore(index: Int, legs: List<Leg>): TimeInterval? {
        val previous = legs.subList(0, index).lastOrNull { it.kind != Leg.Kind.wait && it.duration > 0 } ?: return null
        return legs[index].departure.timeIntervalSince(previous.arrival)
    }

    /** Le trajet en une ligne : « RER C jusqu'à Saint-Michel Notre-Dame, puis RER B jusqu'à Aéroport CDG 2 ». */
    fun oneLine(journey: Journey): String {
        val parts = journey.transitLegs.mapNotNull { leg ->
            val line = leg.line ?: return@mapNotNull null
            val last = leg.alightingStop ?: return@mapNotNull null
            tr("%@ jusqu'à %@", line.displayName, place(last.name))
        }
        if (parts.isEmpty()) return tr("À pied, %@", LigneFormat.duration(journey.duration))
        return parts.joinToString(tr(", puis "))
    }
}

/** Le prochain quai, y compris pendant le trajet précédent. Une marche d'avant la rame
 * actuelle ne doit pas se retrouver dans la correspondance qui suit. */
data class Connection(val target: Leg, val walk: Leg?, val previous: Leg?) {
    companion object {
        fun next(journey: Journey, progress: TripProgress): Connection? {
            val legs = journey.legs
            val index = when (progress.phase) {
                TripProgress.Phase.arrived -> return null
                TripProgress.Phase.riding -> {
                    val current = progress.legIndex ?: return null
                    (current + 1 until legs.size).firstOrNull { legs[it].kind == Leg.Kind.transit } ?: return null
                }
                else -> legs.indexOfFirst { it.id == progress.nextTransitLeg?.id }.takeIf { it >= 0 } ?: return null
            }
            val previous = legs.take(index).indexOfLast { it.kind == Leg.Kind.transit }
            val walk = legs.subList(previous + 1, index).lastOrNull {
                it.kind == Leg.Kind.transfer || (it.kind == Leg.Kind.walk && it.duration > 0)
            }
            return Connection(legs[index], walk, legs.getOrNull(previous))
        }
    }
}
