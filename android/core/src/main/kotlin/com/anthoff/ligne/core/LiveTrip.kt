package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlin.math.abs

// Retards en temps réel

object Realtime {
    /**
     * Écart entre l'heure en temps réel du véhicule prévu et l'heure actuellement retenue. Le véhicule est retrouvé
     * parmi les passages par son horaire théorique (± `tolerance`), pour ne jamais confondre la rame prévue avec la
     * suivante.
     */
    fun delta(plannedBase: Date?, current: Date, passages: List<Departure>, tolerance: TimeInterval = 90.0): TimeInterval? {
        val reference = plannedBase ?: return null
        val match = passages
            .filter { it.baseTime != null && abs(it.baseTime.timeIntervalSince(reference)) <= tolerance }
            .minByOrNull { abs(it.baseTime!!.timeIntervalSince(reference)) } ?: return null
        return match.time.timeIntervalSince(current)
    }

    /**
     * Notre rame parmi les prochains passages à l'arrêt `stopIndex` de `leg`. Dans l'ordre : même rame (identifiant
     * Navitia), même numéro de train, puis même horaire théorique (± 90 s) **et** même direction.
     */
    fun passage(leg: Leg, stopIndex: Int, arrival: Boolean = true, passages: List<Departure>, tolerance: TimeInterval = 90.0): Departure? {
        if (stopIndex !in leg.stops.indices) return null
        val stop = leg.stops[stopIndex]
        val reference = if (arrival) stop.baseArrival ?: stop.baseDeparture ?: stop.arrival
        else stop.baseDeparture ?: stop.baseArrival ?: stop.departure
        fun gap(p: Departure): TimeInterval = abs((p.baseTime ?: p.time).timeIntervalSince(reference))
        // Deux rames identifiées différemment ne sont pas la même rame.
        fun otherVehicle(p: Departure): Boolean {
            val ours = leg.vehicleJourneyID ?: return false
            val theirs = p.vehicleJourneyID ?: return false
            return baseVehicleJourney(ours) != baseVehicleJourney(theirs)
        }

        val ours = leg.vehicleJourneyID?.let(::baseVehicleJourney)
        if (ours != null) {
            passages.filter { it.vehicleJourneyID?.let(::baseVehicleJourney) == ours }.minByOrNull(::gap)?.let { return it }
        }
        val trip = leg.tripName
        if (trip != null && identifiesTrip(trip, leg.line, passages)) {
            // Bus, tram : jamais plus de 10 min d'écart sur l'horaire théorique (au-delà, c'est la course suivante).
            val window: TimeInterval = if (leg.line?.mode?.sharesTheRoad == true) 600.0 else 1800.0
            passages.filter { it.tripName == trip && gap(it) <= window && !otherVehicle(it) }.minByOrNull(::gap)?.let { return it }
        }
        val candidates = passages.filter { p ->
            val base = p.baseTime ?: return@filter false
            if (abs(base.timeIntervalSince(reference)) > tolerance || otherVehicle(p)) return@filter false
            val theirs = p.tripName
            if (trip != null && theirs != null && trip != theirs) return@filter false
            sameDirection(leg.line, p)
        }
        return candidates.minByOrNull(::gap)
    }

    /**
     * Le « numéro de course » désigne-t-il une seule course ? Pour un bus ou un tram, Navitia y met souvent le nom de la
     * ligne, commun à toutes ses courses : porté par des passages à plus de 10 min l'un de l'autre, il ne désigne pas la
     * nôtre.
     */
    fun identifiesTrip(trip: String, line: LineInfo?, passages: List<Departure>): Boolean {
        if (line?.mode?.sharesTheRoad != true) return true
        val times = passages.filter { it.tripName == trip }.map { it.baseTime ?: it.time }
        val first = times.minOrNull() ?: return true
        val last = times.maxOrNull() ?: return true
        return last.timeIntervalSince(first) <= 600
    }

    /**
     * Écart (en secondes) entre l'heure en temps réel de notre rame à l'arrêt `stopIndex` et l'heure retenue. `nil` si
     * la rame n'est pas retrouvée ou si l'écart est invraisemblable. `realtimeOnly` : seulement d'après une heure suivie
     * en temps réel.
     */
    fun delta(leg: Leg, stopIndex: Int, arrival: Boolean = true, passages: List<Departure>, realtimeOnly: Boolean = false): TimeInterval? {
        val match = passage(leg, stopIndex, arrival, passages) ?: return null
        if (realtimeOnly && !match.isRealtime) return null
        val stop = leg.stops[stopIndex]
        val delta = match.time.timeIntervalSince(if (arrival) stop.arrival else stop.departure)
        // Rame reconnue avec certitude (même rame, ou même numéro de train hors bus et tram) : on accepte un gros retard.
        val sameVehicle = leg.vehicleJourneyID?.let(::baseVehicleJourney)?.let { it == match.vehicleJourneyID?.let(::baseVehicleJourney) } ?: false
        val sameTrip = leg.tripName != null && match.tripName == leg.tripName && leg.line?.mode?.sharesTheRoad != true
        return if (abs(delta) <= (if (sameVehicle || sameTrip) 3600 else 900)) delta else null
    }

    /**
     * Notre rame n'apparaît plus aux prochaines arrivées alors que les suivantes y sont, et elle devait arriver d'un
     * instant à l'autre : elle est déjà arrivée (ou repartie).
     */
    fun hasPassed(leg: Leg, stopIndex: Int, passages: List<Departure>, now: Date, horizon: TimeInterval = 240.0): Boolean {
        if (stopIndex !in leg.stops.indices || passage(leg, stopIndex, passages = passages) != null) return false
        val stop = leg.stops[stopIndex]
        if (stop.arrival > now + horizon) return false
        val reference = stop.baseArrival ?: stop.arrival
        // Une rame plus tardive, dans notre sens, prouve que la liste couvre bien notre horaire.
        return passages.any { p -> sameDirection(leg.line, p) && (p.baseTime ?: p.time) > reference + 30 }
    }

    /**
     * Le temps réel prouve-t-il que notre véhicule a quitté l'arrêt de montée ? Annoncé parti (en temps réel), ou absent
     * alors que les suivants, en temps réel, le sont. Des horaires seuls ne prouvent rien.
     */
    fun hasLeft(leg: Leg, passages: List<Departure>, now: Date): Boolean {
        if (!passages.any { it.isRealtime }) return false
        val ours = passage(leg, 0, false, passages)
        if (ours != null) return ours.isRealtime && ours.time < now - 20
        return hasPassed(leg, 0, passages, now)
    }

    /**
     * Bus, tram : l'arrivée annoncée par le temps réel tient-elle debout, vu où le GPS place le véhicule ? `true` quand on
     * ne peut pas juger (pas de GPS précis, loin de la ligne, rail).
     */
    fun isPlausibleOnTheRoad(arrival: Date, leg: Leg, position: Coordinate, accuracy: Double, now: Date): Boolean {
        if (leg.kind != Leg.Kind.transit || leg.line?.mode?.sharesTheRoad != true || accuracy > 50) return true
        val remaining = leg.plannedTimeRemaining(position, accuracy) ?: return true
        return abs(arrival.timeIntervalSince(now + remaining)) <= maxOf(300.0, 0.6 * remaining)
    }

    /**
     * Métro, tram, navettes : notre rame est le passage annoncé (même ligne, même sens) le plus proche de l'heure
     * estimée, à condition d'en être assez près pour ne pas la confondre avec la précédente ou la suivante.
     */
    fun nearestPassage(estimate: Date, line: LineInfo?, passages: List<Departure>, window: TimeInterval = 150.0): Departure? {
        val ours = passages.filter { sameDirection(line, it) }.sortedBy { it.time.seconds }
        if (ours.isEmpty()) return null
        val index = ours.indices.minByOrNull { abs(ours[it].time.timeIntervalSince(estimate)) } ?: return null
        val match = ours[index]
        var limit = window
        // Deux annonces à moins de 20 s d'écart sont la même rame (deux sources) : pas une voisine.
        ours.subList(0, index).lastOrNull { match.time.timeIntervalSince(it.time) >= 20 }?.let { before ->
            limit = minOf(limit, 0.4 * match.time.timeIntervalSince(before.time))
        }
        ours.subList(index + 1, ours.size).firstOrNull { it.time.timeIntervalSince(match.time) >= 20 }?.let { after ->
            limit = minOf(limit, 0.4 * after.time.timeIntervalSince(match.time))
        }
        return if (abs(match.time.timeIntervalSince(estimate)) <= limit) match else null
    }

    /** Métro, tram, navettes : la première rame annoncée (même ligne, même sens) qui part après `readyAt`. */
    fun firstCatchable(after: Date, line: LineInfo?, passages: List<Departure>): Departure? =
        passages.filter { it.time >= after && sameDirection(line, it) }.minByOrNull { it.time.seconds }

    /**
     * La rame qu'on prendra : la première qui part une fois sur le quai (`readyAt`, à 20 s près), mais jamais plus de
     * 2 min 30 avant celle de l'itinéraire (`planned`).
     */
    fun catchableTrain(
        planned: Date, readyAt: Date, line: LineInfo?, passages: List<Departure>,
        margin: TimeInterval = 20.0, maxAdvance: TimeInterval = 150.0,
    ): Departure? {
        val earliest = maxOf2(readyAt - margin, planned - maxAdvance)
        return firstCatchable(earliest, line, passages)
    }

    /** « vehicle_journey:IDFM:…:RealTime:123 » → « vehicle_journey:IDFM:… ». */
    fun baseVehicleJourney(id: String): String {
        for (marker in listOf(":RealTime:", ":modified:", ":Adapted:", ":adapted:")) {
            val index = id.indexOf(marker)
            if (index >= 0) return id.substring(0, index)
        }
        return id
    }

    fun sameDirection(line: LineInfo?, passage: Departure): Boolean {
        if (line == null) return true
        val id = line.id
        val other = passage.line.id
        if (id != null && other != null && id != other) return false
        val ours = listOf(line.shortDirection, line.headsign ?: "").map(::fold).filter { it.isNotEmpty() }
        val theirs = listOf(passage.direction, passage.line.shortDirection, passage.line.headsign ?: "").map(::fold).filter { it.isNotEmpty() }
        if (ours.isEmpty() || theirs.isEmpty()) return true
        return ours.any { a -> theirs.any { b -> a == b || (minOf(a.length, b.length) >= 4 && (a.contains(b) || b.contains(a))) } }
    }

    fun fold(text: String): String {
        val index = text.indexOf(" (")
        val short = if (index >= 0) text.substring(0, index) else text
        return short.folded().trim()
    }
}

/**
 * Applique un retard à partir de l'arrêt `stop` de la section `legIndex`. La marche et l'attente qui suivent sont
 * remises bout à bout derrière (`relayConnection`), mais pas la prochaine ligne : elle ne nous attend pas.
 */
fun Journey.delayed(by: TimeInterval, fromLeg: Int, stop: Int = 0): Journey {
    if (abs(by) < 1 || fromLeg !in legs.indices) return this
    val newLegs = legs.toMutableList()
    newLegs[fromLeg] = legs[fromLeg].retimed(by, stop)
    // En avance : les arrêts d'avant ne peuvent pas être plus tardifs que celui-ci (horaires dans l'ordre).
    if (by < 0 && stop > 0 && stop in newLegs[fromLeg].stops.indices) {
        newLegs[fromLeg] = newLegs[fromLeg].clampStops(stop, newLegs[fromLeg].stops[stop].arrival)
    }
    var copy = copy(legs = newLegs)
    val (relayed, next) = copy.relayConnection(fromLeg)
    copy = relayed
    if (next >= legs.size) {
        val before = legs.lastOrNull()?.arrival
        val after = copy.legs.lastOrNull()?.arrival
        if (before != null && after != null) copy = copy.copy(arrival = copy.arrival + after.timeIntervalSince(before))
    }
    if (fromLeg == 0 && stop == 0) copy = copy.copy(departure = copy.departure + by)
    return copy
}

/**
 * Remet bout à bout ce qui suit la section `legIndex` jusqu'à la prochaine ligne : la marche (ou la correspondance) part
 * à l'arrivée de la section d'avant et garde sa durée prévue ; l'attente au quai va de là au départ de la ligne suivante.
 * Renvoie le trajet et l'index de la prochaine ligne (`legs.size` sans).
 */
fun Journey.relayConnection(after: Int): Pair<Journey, Int> {
    if (after !in legs.indices) return this to legs.size
    val newLegs = legs.toMutableList()
    var end = newLegs[after].arrival
    var index = after + 1
    while (index < newLegs.size && newLegs[index].kind != Leg.Kind.transit) {
        val leg = newLegs[index]
        newLegs[index] = leg.retimed(end.timeIntervalSince(leg.departure))
        if (leg.kind == Leg.Kind.wait && index + 1 < newLegs.size && newLegs[index + 1].kind == Leg.Kind.transit) {
            newLegs[index] = newLegs[index].copy(arrival = maxOf2(end, newLegs[index + 1].departure))
        }
        end = newLegs[index].arrival
        index++
    }
    return copy(legs = newLegs) to index
}

/**
 * Avant de monter : la rame à prendre part à `time`, plus tôt ou plus tard que prévu. Une rame plus tôt écourte l'attente
 * au quai. Ce n'est qu'une annonce, pas une montée : la marche et la ligne d'avant gardent leurs heures.
 */
fun Journey.boardingRetimed(legIndex: Int, departingAt: Date): Journey {
    if (legIndex !in legs.indices) return this
    var copy = delayed(departingAt.timeIntervalSince(legs[legIndex].departure), legIndex)
    copy = copy.shortenWait(legIndex)
    return copy.copy(departure = minOf2(copy.departure, copy.legs[legIndex].departure))
}

/** L'attente au quai juste avant la section `index` finit au plus tard à son départ (jamais avant son début). */
fun Journey.shortenWait(before: Int): Journey {
    if (before !in legs.indices || before <= 0 || legs[before - 1].kind != Leg.Kind.wait) return this
    val wait = legs[before - 1]
    val newLegs = legs.toMutableList()
    newLegs[before - 1] = wait.copy(arrival = maxOf2(wait.departure, minOf2(wait.arrival, legs[before].departure)))
    return copy(legs = newLegs)
}

/**
 * Même itinéraire (mêmes lignes, mêmes arrêts de montée, départs à 2 min près) : un recalcul qui retombe dessus ne doit
 * ni notifier ni prévenir les proches.
 */
fun Journey.isSameRoute(other: Journey, tolerance: TimeInterval = 120.0): Boolean {
    val a = transitLegs
    val b = other.transitLegs
    if (a.size != b.size) return false
    return a.zip(b).all { (x, y) ->
        x.line?.id == y.line?.id && x.line?.code == y.line?.code &&
            LigneFormat.shortName(x.boardingStop?.name ?: "") == LigneFormat.shortName(y.boardingStop?.name ?: "") &&
            abs(x.departure.timeIntervalSince(y.departure)) <= tolerance
    }
}

/** Heure à partir de laquelle on peut monter dans la section `index` d'après l'horaire (jamais avant `now`). */
fun Journey.readyTime(forLeg: Int, now: Date): Date {
    if (forLeg !in legs.indices) return now
    val previous = legs.subList(0, forLeg).lastOrNull { it.kind != Leg.Kind.wait && it.duration > 0 } ?: return now
    return maxOf2(now, previous.arrival)
}

/** Index de la première ligne à prendre qu'on ne peut plus attraper. */
fun Journey.firstBrokenConnection(after: Date, margin: TimeInterval = 20.0): Int? {
    for (index in legs.indices) {
        if (legs[index].kind != Leg.Kind.transit || legs[index].departure <= after) continue
        val previous = legs.subList(0, index).lastOrNull { it.kind != Leg.Kind.wait && it.duration > 0 } ?: continue
        if (previous.arrival > legs[index].departure + margin) return index
    }
    return null
}

// Textes du guidage (notification, partage)

/** Textes courts décrivant l'étape en cours, communs à la notification et à la page partagée. */
data class TripTexts(
    var phase: String,
    var line: LineInfo?,
    var caption: String,
    var headline: String,
    var bigValue: String,
    var bigUnit: String,
    var next: String?,
) {
    companion object {
        fun make(progress: TripProgress, journey: Journey, now: Date): TripTexts {
            val p = progress
            val line = if (p.phase == TripProgress.Phase.riding) p.leg?.line else p.nextTransitLeg?.line
            val target = LigneFormat.shortName(p.targetName)
            val texts = TripTexts(p.phase.name, line, "", target, "", "min", null)
            // En marche vers la première ligne, ou avant l'heure de partir : « Partez dans », puis « À pied jusqu'à l'arrêt ».
            var approach: TransferGuide? = null

            when (p.phase) {
                TripProgress.Phase.riding -> {
                    val stops = p.stopsRemaining ?: 0
                    texts.caption = tr("Descendez à")
                    texts.bigValue = "$stops"
                    texts.bigUnit = if (stops <= 1) tr("arrêt") else tr("arrêts")
                }
                TripProgress.Phase.walking -> {
                    texts.caption = tr("Marchez jusqu'à")
                    texts.bigValue = "${maxOf(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now)))}"
                    approach = TransferGuide.make(p, null, false, null, now)
                }
                TripProgress.Phase.transfer -> {
                    texts.caption = tr("Correspondance · %@", line?.displayName ?: tr("à pied"))
                    texts.bigValue = "${maxOf(1, LigneFormat.minutes(p.legEnd.timeIntervalSince(now)))}"
                }
                TripProgress.Phase.waiting -> {
                    if (p.awaitingBoarding) {
                        texts.caption = tr("En attente du prochain départ")
                        texts.bigUnit = ""
                        return texts
                    }
                    texts.caption = tr("Prochain départ · %@", line?.displayName ?: "")
                    val departure = p.nextTransitLeg?.departure ?: p.legEnd
                    val remaining = departure - now
                    texts.bigValue = when {
                        remaining <= 0 -> "—"
                        remaining < 60 -> "<1"
                        else -> LigneFormat.minutes(remaining).toString()
                    }
                    if (remaining <= 0) texts.bigUnit = ""
                }
                TripProgress.Phase.notStarted -> {
                    texts.caption = tr("Départ dans")
                    texts.headline = if (target.isEmpty()) tr("Votre trajet") else target
                    texts.bigValue = "${LigneFormat.minutes(journey.departure.timeIntervalSince(now))}"
                    approach = TransferGuide.make(p, null, false, null, now)
                }
                TripProgress.Phase.arrived -> {
                    texts.caption = tr("Arrivé")
                    texts.headline = journey.destination?.let { LigneFormat.shortName(it.name) } ?: tr("Destination")
                    texts.bigUnit = ""
                }
            }

            val nextLeg = p.nextLeg
            if (approach != null) {
                texts.caption = approach.caption
                texts.headline = approach.headline
                texts.bigValue = "${approach.minutes}"
                texts.next = approach.departure
            } else if (nextLeg != null && p.phase != TripProgress.Phase.arrived &&
                !(p.phase == TripProgress.Phase.waiting && p.nextTransitLeg?.id == nextLeg.id)) {
                val nextLine = nextLeg.line
                texts.next = if (nextLine != null) {
                    val stop = nextLeg.boardingStop?.let { " · ${LigneFormat.shortName(it.name)}" } ?: ""
                    tr("Ensuite %@%@", nextLine.displayName, stop)
                } else {
                    tr("Ensuite %@ à pied", LigneFormat.duration(nextLeg.duration))
                }
            }
            return texts
        }
    }
}

// Alertes programmées

data class PlannedAlert(val id: String, val date: Date, val title: String, val body: String)

/** Une perte momentanée de la vitesse ou une pause en pleine voie ne masque pas la descente. */
class ExitReminder {
    private var activeLeg: String? = null

    fun reset() { activeLeg = null }

    fun update(p: TripProgress, state: StopState, moving: Boolean): Boolean {
        val leg = p.leg
        val keep = leg != null && leg.id == activeLeg && p.phase == TripProgress.Phase.riding &&
            p.stopsRemaining == 1 && p.nextStop?.id == leg.alightingStop?.id && state !is StopState.Docked
        activeLeg = if (keep || TripAlerts.approachingExit(p, state, moving)) leg?.id else null
        return activeLeg != null
    }
}

object TripAlerts {
    /** Même déclencheur pour la voix, la vibration et le bandeau. La rame doit avoir quitté le quai. */
    fun approachingExit(p: TripProgress, state: StopState, moving: Boolean): Boolean {
        val leg = p.leg ?: return false
        if (p.phase != TripProgress.Phase.riding || p.stopsRemaining != 1 || leg.stops.size < 2) return false
        val end = leg.stops.last()
        if (p.nextStop?.id != end.id) return false
        return when (state) {
            is StopState.Docked -> false
            is StopState.Arriving -> state.s.id == end.id
            is StopState.Departing -> state.s.id == leg.stops[leg.stops.lastIndex - 1].id && moving
            StopState.Moving -> moving
        }
    }

    const val alightPrefix = "ligne.alight."
    const val leavePrefix = "ligne.leave."

    /** Une alerte par ligne empruntée, quand la rame quitte l'avant-dernier arrêt. */
    fun alighting(journey: Journey): List<PlannedAlert> = journey.legs.mapIndexedNotNull { index, leg ->
        val line = leg.line
        val alight = leg.alightingStop
        if (leg.kind != Leg.Kind.transit || line == null || alight == null || leg.stops.size < 2) return@mapIndexedNotNull null
        val trigger = if (leg.stops.size >= 3) leg.stops[leg.stops.size - 2].departure else leg.departure
        val rest = journey.legs.subList(index + 1, journey.legs.size)
        var body = tr("Préparez-vous à descendre du %@.", line.displayName)
        val nextTransit = rest.firstOrNull { it.kind == Leg.Kind.transit }
        val nextLine = nextTransit?.line
        if (nextTransit != null && nextLine != null) {
            val stop = nextTransit.boardingStop?.let { tr(" à %@", LigneFormat.shortName(it.name)) } ?: ""
            body += tr(" Ensuite : %@%@, départ %@.", nextLine.displayName, stop, LigneFormat.time(nextTransit.departure))
        } else {
            rest.firstOrNull { it.duration >= 60 }?.let { walk -> body += tr(" Ensuite : %@ à pied.", LigneFormat.duration(walk.duration)) }
        }
        PlannedAlert("$alightPrefix$index", trigger, tr("Prochain arrêt : %@", LigneFormat.shortName(alight.name)), body)
    }

    /** « Pars maintenant » : `lead` secondes avant l'heure de départ du trajet. */
    fun leaveNow(journey: Journey, lead: TimeInterval = 120.0): PlannedAlert? {
        val first = journey.transitLegs.firstOrNull() ?: return null
        val line = first.line ?: return null
        val from = LigneFormat.shortName(first.boardingStop?.name ?: journey.origin?.name ?: "")
        return PlannedAlert(
            "$leavePrefix${journey.id}", journey.departure - lead, tr("Pars maintenant"),
            tr("%@ à %@ depuis %@. Arrivée prévue %@.", line.displayName, LigneFormat.time(first.departure), from, LigneFormat.time(journey.arrival)),
        )
    }
}

// Partage

/** État du trajet envoyé au relais pour la page web suivie par un proche. */
@Serializable
data class TripShareSnapshot(
    val status: Status,
    val sender: String?,
    val origin: String?,
    val destination: String,
    @Serializable(with = IsoDateSerializer::class) val departure: Date,
    @Serializable(with = IsoDateSerializer::class) val arrival: Date,
    val arrivalText: String,
    val delayMinutes: Double,
    val phase: String,
    val caption: String,
    val headline: String,
    val bigValue: String,
    val bigUnit: String,
    val next: String?,
    val line: Line?,
    val progress: Double,
    val position: Position?,
    val notice: String?,
    val demo: Boolean,
    /** Le tracé n'est envoyé qu'à la création et quand l'itinéraire change. */
    val legs: List<LegInfo>?,
    /**
     * La langue de l'app (« fr », « en »…) : la page suivie par les proches s'affiche dans la même langue que les
     * textes ci-dessus.
     */
    val language: String? = null,
) {
    @Serializable
    data class Line(val code: String, val name: String, val color: String, val textColor: String, val round: Boolean)

    @Serializable
    data class Position(val lat: Double, val lon: Double, val estimated: Boolean)

    @Serializable
    data class LegInfo(
        val kind: String,
        val line: Line?,
        val from: String?,
        val to: String?,
        @Serializable(with = IsoDateSerializer::class) val departure: Date,
        @Serializable(with = IsoDateSerializer::class) val arrival: Date,
        val path: List<List<Double>>,
    )

    @Serializable
    enum class Status { active, arrived, stopped }

    /** Convertit toutes les heures (utile en démo, où le temps du trajet est accéléré). */
    fun mappingDates(transform: (Date) -> Date): TripShareSnapshot = copy(
        departure = transform(departure),
        arrival = transform(arrival),
        legs = legs?.map { it.copy(departure = transform(it.departure), arrival = transform(it.arrival)) },
    )

    companion object {
        fun make(
            journey: Journey, progress: TripProgress, now: Date, status: Status, delay: TimeInterval,
            sender: String?, notice: String?, demo: Boolean, includeLegs: Boolean,
        ): TripShareSnapshot {
            val texts = TripTexts.make(progress, journey, now)
            return TripShareSnapshot(
                status = status,
                sender = if (sender?.trim()?.isEmpty() == false) sender else null,
                origin = journey.origin?.let { LigneFormat.shortName(it.name) },
                destination = journey.destination?.let { LigneFormat.shortName(it.name) } ?: tr("Destination"),
                departure = journey.departure,
                arrival = journey.arrival,
                arrivalText = LigneFormat.time(journey.arrival),
                delayMinutes = (delay / 60).roundedSwift(),
                phase = texts.phase,
                caption = texts.caption,
                headline = texts.headline,
                bigValue = texts.bigValue,
                bigUnit = texts.bigUnit,
                next = texts.next,
                line = texts.line?.let(::line),
                progress = progress.journeyFraction,
                position = progress.position?.let { Position(rounded(it.latitude), rounded(it.longitude), progress.positionIsEstimated) },
                notice = notice,
                demo = demo,
                legs = if (includeLegs) journey.meaningfulLegs.map(::legInfo) else null,
                language = L10n.language,
            )
        }

        fun line(info: LineInfo) = Line(info.code, info.displayName, info.colorHex, info.textColorHex, info.mode == TransitMode.metro)

        fun legInfo(leg: Leg) = LegInfo(
            kind = leg.kind.name,
            line = leg.line?.let(::line),
            from = (leg.boardingStop?.name ?: leg.from?.name)?.let(LigneFormat::shortName),
            to = (leg.alightingStop?.name ?: leg.to?.name)?.let(LigneFormat::shortName),
            departure = leg.departure,
            arrival = leg.arrival,
            path = decimate(leg.path, 80).map { listOf(rounded(it.latitude), rounded(it.longitude)) },
        )

        fun decimate(points: List<Coordinate>, max: Int): List<Coordinate> {
            if (points.size <= max || max < 2) return points
            val step = (points.size - 1).toDouble() / (max - 1)
            return (0 until max).map { points[(it * step).roundToIntSwift()] }
        }

        fun rounded(value: Double): Double = (value * 100_000).roundedSwift() / 100_000
    }
}

// Recalcul en route

/**
 * Nouvel itinéraire calculé depuis le prochain arrêt, précédé du bout de trajet en cours dans la rame (pour que le
 * guidage continue sans trou jusqu'à cet arrêt).
 */
fun Journey.splicing(ride: Leg, upToStop: Int, then: Journey): Journey = ride.splice(upToStop, then)

fun Leg.splice(stopIndex: Int, next: Journey): Journey {
    val leg = this
    if (stopIndex !in leg.stops.indices || stopIndex <= 0) return next
    val end = leg.stops[stopIndex]
    var ridePath = leg.path
    val target = end.coordinate
    if (target != null && leg.path.isNotEmpty()) {
        val cum = PolylineMath.cumulative(leg.path)
        val cut = PolylineMath.project(target, leg.path, cum)
        ridePath = leg.path.zip(cum).filter { it.second <= cut }.map { it.first } + target
    }
    val ride = leg.copy(
        stops = leg.stops.subList(0, stopIndex + 1).toList(),
        arrival = end.arrival,
        to = Place(end.id, end.name, kind = Place.Kind.stopPoint, coordinate = end.coordinate),
        path = ridePath,
    )
    // Le nouvel itinéraire continue dans la même rame : une seule section, pas « RER B puis RER B ».
    val rest = next.legs.toMutableList()
    while (rest.isNotEmpty() && rest.first().kind != Leg.Kind.transit && rest.first().duration < 1) rest.removeAt(0)
    val first = rest.firstOrNull()
    val line = first?.line
    val ours = leg.line
    val boarding = first?.boardingStop
    if (first != null && first.kind == Leg.Kind.transit && line != null && ours != null &&
        ((line.id != null && line.id == ours.id) || (line.mode == ours.mode && line.code == ours.code)) &&
        boarding != null &&
        (boarding.id == end.id || LigneFormat.shortName(boarding.name) == LigneFormat.shortName(end.name)) &&
        first.departure.timeIntervalSince(end.arrival) <= 180
    ) {
        val stops = ride.stops.toMutableList()
        stops[stops.size - 1] = stops.last().copy(departure = boarding.departure)
        stops.addAll(first.stops.drop(1))
        val merged = ride.copy(
            stops = stops,
            arrival = first.arrival,
            to = first.to,
            path = ride.path + first.path,
            isRealtime = ride.isRealtime || first.isRealtime,
        )
        rest[0] = merged
        return Journey(next.id, minOf2(leg.departure, next.departure), next.arrival, next.transfers, next.walkingDuration,
            next.fareCents, next.status, rest)
    }
    return Journey(
        next.id, minOf2(leg.departure, next.departure), next.arrival,
        next.transfers + (if (next.transitLegs.firstOrNull()?.line?.id == leg.line?.id) 0 else 1),
        next.walkingDuration, next.fareCents, next.status, listOf(ride) + next.legs,
    )
}

object Continuation {
    /**
     * Recalcul depuis la rame : parmi les itinéraires trouvés depuis la prochaine gare, celui qui continue dans notre
     * rame (même ligne, départ de cette gare à l'heure de notre rame à 5 min près), sauf si un autre arrive au moins
     * 3 min plus tôt ; sinon le plus rapide de ceux qui partent après notre arrivée à cette gare.
     */
    fun bestContinuation(options: List<Journey>, ride: Leg, nextStop: Int): Journey? {
        val ours = ride.line
        if (nextStop !in ride.stops.indices || ours == null) return options.minByOrNull { it.arrival.seconds }
        val stop = ride.stops[nextStop]
        fun continuesOurTrain(journey: Journey): TimeInterval? {
            val first = journey.transitLegs.firstOrNull() ?: return null
            val line = first.line ?: return null
            if (!((line.id != null && line.id == ours.id) || (line.mode == ours.mode && line.code == ours.code))) return null
            val boarding = first.boardingStop ?: return null
            if (!(boarding.id == stop.id || LigneFormat.shortName(boarding.name) == LigneFormat.shortName(stop.name))) return null
            val gap = abs(first.departure.timeIntervalSince(stop.departure))
            return if (gap <= 300) gap else null
        }
        val catchable = options.filter { (it.transitLegs.firstOrNull()?.departure ?: it.departure) >= stop.arrival - 60 }
        val fastest = catchable.ifEmpty { options }.minByOrNull { it.arrival.seconds }
        val continuing = options.mapNotNull { j -> continuesOurTrain(j)?.let { j to it } }.minByOrNull { it.second }?.first
            ?: return fastest
        if (fastest != null && fastest.arrival < continuing.arrival - 180) return fastest
        return continuing
    }

    /** Le point de départ d'un recalcul : l'arrêt où la rame arrive ensuite. */
    fun replanStart(stop: StopTime): Place = Place(stop.id, stop.name, kind = Place.Kind.stopPoint, coordinate = stop.coordinate)
}

/** Texte court à envoyer par SMS. */
object ShareText {
    fun message(journey: Journey, url: String?, sender: String?): String {
        val destination = journey.destination?.let { LigneFormat.shortName(it.name) } ?: trShared("ma destination")
        val lines = journey.lines.map { it.displayName }
        var text = trShared("Je suis en route vers %@", destination)
        if (lines.isNotEmpty()) text += " (${lines.joinToString(" puis ")})"
        text += trShared(". Arrivée prévue à %@.", LigneFormat.time(journey.arrival))
        if (url != null) text += trShared(" Suis mon trajet en direct : %@", url)
        if (sender != null && sender.trim().isNotEmpty()) text += " — $sender"
        return text
    }
}

// Détection « à bord »

object OnBoard {
    data class Detection(val legIndex: Int, val delta: TimeInterval)

    /**
     * Le voyageur est-il dans la rame d'une des lignes du trajet ? Vitesse de véhicule, GPS près du tracé, déjà passé le
     * point de montée, et cap dans le sens de la ligne. Renvoie la section et l'écart avec l'heure de passage prévue.
     */
    fun detect(
        journey: Journey, position: Coordinate, course: Double?, speed: Double?, now: Date,
        fromLeg: Int = 0, maxDistance: Double = 80.0, minSpeed: Double = 5.0,
    ): Detection? {
        if (speed == null || speed < minSpeed) return null
        // Seulement la section en cours et les suivantes.
        journey.legs.forEachIndexed { index, leg ->
            if (leg.kind != Leg.Kind.transit || index < fromLeg) return@forEachIndexed
            val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
            if (track.size < 2) return@forEachIndexed
            val cum = PolylineMath.cumulative(track)
            val total = cum.lastOrNull() ?: return@forEachIndexed
            if (total <= 100) return@forEachIndexed
            val fit = PolylineMath.fit(position, track, cum) ?: return@forEachIndexed
            val along = fit.along
            // Tant qu'on est le long du quai de départ (train long), on n'est pas encore « parti ».
            val platformEdge = maxOf(30.0, (leg.line?.mode?.platformLength ?: 60.0) / 2 + 20)
            val offTheLine = fit.offset > maxDistance
            if (along <= platformEdge || along >= total - 30 || !fit.fits(maxDistance) || (offTheLine && speed < 8)) return@forEachIndexed

            if (course != null && course >= 0) {
                val behind = PolylineMath.point(track, cum, along - 40)
                val ahead = PolylineMath.point(track, cum, along + 40)
                if (behind != null && ahead != null) {
                    val trackBearing = behind.bearing(ahead)
                    val gap = abs((course - trackBearing + 540) % 360 - 180)
                    // Le long d'une ligne droite, la vraie voie tourne : le cap ne dit que « pas en sens inverse ».
                    if (gap > (if (offTheLine) 90 else 60)) return@forEachIndexed
                }
            }

            // Heure prévue du passage du train à cet endroit, entre deux arrêts.
            data class Mark(val along: Double, val departure: Date, val arrival: Date)
            val marks = leg.stops.mapNotNull { stop ->
                val c = stop.coordinate ?: return@mapNotNull null
                Mark(PolylineMath.project(c, track, cum), stop.departure, stop.arrival)
            }.sortedBy { it.along }
            if (marks.size < 2) return@forEachIndexed
            var planned: Date? = null
            for (k in 0 until marks.size - 1) {
                if (marks[k].along <= along && along <= marks[k + 1].along) {
                    val span = marks[k + 1].along - marks[k].along
                    val f = if (span > 0) (along - marks[k].along) / span else 0.0
                    val travel = marks[k + 1].arrival.timeIntervalSince(marks[k].departure)
                    planned = marks[k].departure + travel * f
                    break
                }
            }
            val at = planned ?: return@forEachIndexed
            return Detection(index, now.timeIntervalSince(at))
        }
        return null
    }

    /** Où est-on par rapport à une section, d'après ses arrêts. */
    sealed class RoadState {
        /** À l'arrêt de montée (ou juste à côté). */
        object AtStop : RoadState()
        /** On avance vers les arrêts suivants. `nearStop` : arrêt de la ligne tout proche, s'il y en a un. */
        data class Aboard(val nearStop: Int?) : RoadState()
        /** En véhicule, on s'éloigne à la fois de l'arrêt de montée et des suivants. */
        object WrongWay : RoadState()
        /** Loin de la ligne, sans avancer dessus. */
        object Elsewhere : RoadState()
    }

    /**
     * `rodeRecently` : le GPS nous a vus rouler à la vitesse d'un véhicule il y a peu (arrêté au feu depuis). Sans ça,
     * immobile ou au pas près de la ligne, on attend peut-être le bus ailleurs qu'au point de l'arrêt donné par PRIM
     * (l'autre côté du carrefour, un autre arrêt de la ligne) : rien ne dit qu'on est à bord.
     */
    fun roadState(
        leg: Leg, position: Coordinate, speed: Double?, course: Double?, walking: Boolean, rodeRecently: Boolean = false,
    ): RoadState? {
        if (leg.kind != Leg.Kind.transit || leg.stops.size < 2) return null
        val start = leg.stops[0].coordinate ?: return null
        val next = leg.stops.drop(1).firstNotNullOfOrNull { it.coordinate } ?: return null
        val mode = leg.line?.mode ?: TransitMode.bus
        val fromStart = position.distance(start)
        if (fromStart <= mode.atStopTolerance + 60) return RoadState.AtStop
        // À pied, on ne conclut rien (on peut longer la ligne pour rejoindre l'arrêt).
        if (walking) return null
        val moving = (speed ?: 0.0) >= 4
        val span = start.distance(next)
        val toNext = position.distance(next)
        val later = leg.stops.indices.drop(1).mapNotNull { k -> leg.stops[k].coordinate?.let { k to position.distance(it) } }
        val nearest = later.minByOrNull { it.second }
        val onTheWay = toNext + fromStart <= span * 1.35 + 150
        if (nearest != null && (nearest.second <= 400 || onTheWay)) {
            // Debout à un arrêt à 150 m de celui de PRIM, près de la ligne : l'app disait « Vous êtes dans le bus » et le
            // faisait partir sans nous. À bord seulement en roulant, ou arrêté au feu après avoir roulé.
            if (!moving && !rodeRecently) return null
            return RoadState.Aboard(if (nearest.second <= mode.atStopTolerance + 40) nearest.first else null)
        }
        // Plus loin sur la ligne, entre deux arrêts éloignés, à la vitesse d'un véhicule : on y avance.
        if (moving && betweenLaterStops(leg, position)) return RoadState.Aboard(null)
        // Marges larges : la route peut tourner avant de rejoindre l'arrêt suivant.
        if (moving && fromStart >= 400 && toNext > span + 300 && course != null && course >= 0) {
            val gap = angle(course, position.bearing(next))
            val end = leg.stops.lastOrNull()?.coordinate
            val endGap = end?.let { if (position.distance(it) > 400) angle(course, position.bearing(it)) else 180.0 } ?: 180.0
            return if (gap >= 120 && endGap >= 90) RoadState.WrongWay else null
        }
        return if (fromStart >= 400) RoadState.Elsewhere else null
    }

    /** Entre deux arrêts consécutifs de la section, plus loin que le premier : la ligne y passe, on y avance. */
    fun betweenLaterStops(leg: Leg, position: Coordinate): Boolean {
        val points = leg.stops.drop(1).mapNotNull { it.coordinate }
        if (points.size < 2) return false
        return points.zipWithNext().any { (a, b) -> position.distance(a) + position.distance(b) <= a.distance(b) * 1.35 + 150 }
    }

    /**
     * Encore dans le bus (ou la rame) d'une section qu'on croyait finie : à la vitesse d'un véhicule, sur sa ligne, dans
     * son sens, nettement avant l'arrêt de descente. Renvoie l'heure d'arrivée au plus tôt à cet arrêt, nil sinon.
     */
    fun stillAboard(leg: Leg, position: Coordinate, accuracy: Double, course: Double?, speed: Double?, now: Date, minSpeed: Double = 5.0): Date? {
        if (leg.kind != Leg.Kind.transit || speed == null || speed < minSpeed || accuracy > 65 || course == null || course < 0) return null
        val stop = leg.alightingStop?.coordinate ?: return null
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return null
        val cum = PolylineMath.cumulative(track)
        val fit = PolylineMath.fit(position, track, cum) ?: return null
        if (fit.coarse || fit.offset > maxOf(60.0, accuracy + 25)) return null
        // Près de l'arrêt de descente, c'est l'arrivée (ou un autre véhicule qui passe) : rien à rouvrir.
        val margin = maxOf(150.0, (leg.line?.mode ?: TransitMode.bus).atStopTolerance + 100)
        val remaining = PolylineMath.project(stop, track, cum) - fit.along
        if (remaining <= margin || position.distance(stop) <= margin) return null
        val behind = PolylineMath.point(track, cum, fit.along - 40) ?: return null
        val ahead = PolylineMath.point(track, cum, fit.along + 40) ?: return null
        if (angle(course, behind.bearing(ahead)) > 50) return null
        val a = maxOf(0.5, (leg.line?.mode ?: TransitMode.other).typicalAcceleration)
        return now + (remaining / speed + speed / (2 * a))
    }

    /** L'écart entre deux caps, de 0 à 180 degrés. */
    fun angle(a: Double, b: Double): Double = abs((a - b + 540) % 360 - 180)

    /**
     * Sur une voie ferrée, le sens se juge le long de la vraie voie : vrai si l'on roule sur la voie de la section à
     * contresens, faux si dans le bon sens, nil si on ne peut pas savoir.
     */
    fun headingAgainst(leg: Leg, position: Coordinate, course: Double?, speed: Double?, maxDistance: Double = 80.0): Boolean? {
        if (course == null || course < 0 || (speed ?: 0.0) < 5) return null
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return null
        val cum = PolylineMath.cumulative(track)
        val total = cum.lastOrNull() ?: return null
        if (total <= 100) return null
        val fit = PolylineMath.fit(position, track, cum) ?: return null
        val along = fit.along
        if (fit.coarse || fit.offset > maxDistance) return null
        val behind = PolylineMath.point(track, cum, along - 40) ?: return null
        val ahead = PolylineMath.point(track, cum, along + 40) ?: return null
        val gap = abs((course - behind.bearing(ahead) + 540) % 360 - 180)
        if (gap >= 130) return true
        if (gap <= 50) return false
        return null
    }
}

/**
 * Le voyageur est à bord de la section `legIndex` avec `delta` secondes d'écart sur l'horaire prévu : cette section et
 * tout ce qui la précède sont décalés (donc passés), ainsi que la marche qui suit, jusqu'à la prochaine ligne.
 */
fun Journey.boarding(legIndex: Int, shiftedBy: TimeInterval): Journey {
    if (legIndex !in legs.indices || abs(shiftedBy) < 1) return this
    val newLegs = legs.toMutableList()
    for (j in 0..legIndex) newLegs[j] = legs[j].retimed(shiftedBy)
    var (copy, index) = copy(legs = newLegs).relayConnection(legIndex)
    copy = copy.copy(departure = copy.departure + shiftedBy)
    if (index >= legs.size) {
        val before = legs.lastOrNull()?.arrival
        val after = copy.legs.lastOrNull()?.arrival
        if (before != null && after != null) copy = copy.copy(arrival = copy.arrival + after.timeIntervalSince(before))
    }
    // Dans un train plus tardif : les sections d'avant sont finies, même si on les croyait plus longues.
    return copy.pullEarlierLegs(legIndex, copy.legs[legIndex].departure)
}

// Messages aux proches

sealed class FollowUpdate {
    object Started : FollowUpdate()
    data class Later(val previous: Date) : FollowUpdate()
    data class Earlier(val previous: Date) : FollowUpdate()
    object Rerouted : FollowUpdate()
    object Arrived : FollowUpdate()
}

object FollowPolicy {
    /** Faut-il prévenir les proches ? Au départ, si l'arrivée bouge d'au moins 5 min depuis le dernier message, et à l'arrivée. */
    fun due(lastSentArrival: Date?, currentArrival: Date, arrived: Boolean, sentArrived: Boolean, threshold: TimeInterval = 300.0): FollowUpdate? {
        if (arrived) return if (sentArrived) null else FollowUpdate.Arrived
        val last = lastSentArrival ?: return FollowUpdate.Started
        val shift = currentArrival.timeIntervalSince(last)
        if (shift >= threshold) return FollowUpdate.Later(last)
        if (shift <= -threshold) return FollowUpdate.Earlier(last)
        return null
    }

    fun message(update: FollowUpdate, journey: Journey, url: String?, sender: String?): String {
        val destination = journey.destination?.let { LigneFormat.shortName(it.name) } ?: "destination"
        val arrival = LigneFormat.time(journey.arrival)
        var text = when (update) {
            FollowUpdate.Started -> return ShareText.message(journey, url, sender)
            is FollowUpdate.Later -> trShared("Petit retard : j'arriverai à %@ vers %@ (au lieu de %@).", destination, arrival, LigneFormat.time(update.previous))
            is FollowUpdate.Earlier -> trShared("Bonne nouvelle : j'arriverai à %@ vers %@ (au lieu de %@).", destination, arrival, LigneFormat.time(update.previous))
            FollowUpdate.Rerouted -> trShared("J'ai changé d'itinéraire : arrivée à %@ vers %@.", destination, arrival)
            FollowUpdate.Arrived -> {
                var t = trShared("Je suis arrivé à %@.", destination)
                if (sender != null && sender.trim().isNotEmpty()) t += " — $sender"
                return t
            }
        }
        if (url != null) text += trShared(" Suivi en direct : %@", url)
        return text
    }

    /** Texte court de la notification qui propose d'envoyer le message. */
    fun summary(update: FollowUpdate, journey: Journey): String {
        val arrival = LigneFormat.time(journey.arrival)
        return when (update) {
            FollowUpdate.Started -> tr("Envoyer votre heure d'arrivée (%@)", arrival)
            is FollowUpdate.Later -> tr("Arrivée repoussée à %@", arrival)
            is FollowUpdate.Earlier -> tr("Arrivée avancée à %@", arrival)
            FollowUpdate.Rerouted -> tr("Nouvel itinéraire, arrivée à %@", arrival)
            FollowUpdate.Arrived -> tr("Vous êtes arrivé")
        }
    }
}

// Train raté

object Missed {
    /**
     * Le train de la section `leg` est parti sans nous : on est resté sur le quai, ou on n'est ni dans le train ni sur la
     * ligne. Vérifié de 45 s à 10 min après le départ prévu.
     */
    fun departure(leg: Leg, now: Date, position: Coordinate?, speed: Double?, grace: TimeInterval = 45.0): Boolean {
        val elapsed = now.timeIntervalSince(leg.departure)
        if (leg.kind != Leg.Kind.transit || elapsed < grace || elapsed > 600 || position == null) return false
        val mode = leg.line?.mode ?: return false
        val boarding = leg.boardingStop?.coordinate ?: return false
        // Dans un train qui roule, on va plus vite qu'à pied.
        if ((speed ?: 0.0) >= 3) return false
        if (position.distance(boarding) <= mode.atStopTolerance + 20) return true
        // Sur route, le tracé ne colle pas toujours aux rues : seul « resté à l'arrêt » compte.
        if (mode == TransitMode.bus || mode == TransitMode.tram) return false
        val track = if (leg.path.size >= 2) leg.path else leg.stops.mapNotNull { it.coordinate }
        if (track.size < 2) return PolylineMath.distance(position, track) > 250
        // Une rame arrêtée en ligne, loin d'une ligne droite tirée faute de géométrie, n'est pas un train raté.
        val fit = PolylineMath.fit(position, track, PolylineMath.cumulative(track))
        return !(fit?.fits(250.0) ?: false)
    }

    /** À pied vers le quai : arrivera-t-on après le départ ? */
    fun walkingRisk(from: Coordinate, quay: Coordinate, tolerance: Double, departure: Date, now: Date, margin: TimeInterval = 60.0): Boolean =
        now + walkingTime(from, quay, tolerance) > departure + margin

    /** Temps de marche jusqu'au quai, à vol d'oiseau × 1,3 pour les détours, à 1,25 m/s. */
    fun walkingTime(from: Coordinate, quay: Coordinate, tolerance: Double): TimeInterval =
        maxOf(0.0, from.distance(quay) - tolerance) * 1.3 / 1.25
}

// À quai, départ, arrivée

/** Vitesse GPS avec sa précision : dans une station couverte, une rame immobile semble rouler à 1 ou 2 m/s. */
object GPSSpeed {
    /** La vitesse la plus basse compatible avec la mesure (m/s). */
    fun lowest(speed: Double, accuracy: Double?): Double {
        if (accuracy == null || accuracy < 0) return speed
        return maxOf(0.0, speed - accuracy)
    }

    /** La rame roule sans doute possible : vite (3 m/s), ou nettement plus vite que l'erreur de mesure. */
    fun isClearlyMoving(speed: Double, accuracy: Double?): Boolean = speed >= 3 || lowest(speed, accuracy) >= 1
}

/** Ce que fait la rame en ce moment, pour animer l'arrêt à quai et le départ. */
sealed class StopState {
    object Moving : StopState()
    /** Moins de 30 s avant l'arrêt suivant. */
    data class Arriving(val s: StopTime) : StopState()
    /** À quai (ou à l'arrêt pour un bus). */
    data class Docked(val s: StopTime) : StopState()
    /** Moins de 15 s après avoir quitté l'arrêt. */
    data class Departing(val s: StopTime) : StopState()

    val stop: StopTime?
        get() = when (this) {
            Moving -> null
            is Arriving -> s
            is Docked -> s
            is Departing -> s
        }

    /** Identifiant stable pour animer les changements d'état. */
    val key: String
        get() = when (this) {
            Moving -> "moving"
            is Arriving -> "arriving-${s.id}"
            is Docked -> "docked-${s.id}"
            is Departing -> "departing-${s.id}"
        }
}

/**
 * État de la rame d'après les horaires, corrigé par le GPS quand il est disponible : immobile près d'un arrêt → à quai ;
 * en mouvement → pas à quai. L'horaire seul ne dit jamais « à quai », seulement « arrive à ».
 */
fun TripTracker.stopState(progress: TripProgress, now: Date, position: Coordinate? = null, speed: Double? = null, speedAccuracy: Double? = null): StopState {
    if (progress.phase != TripProgress.Phase.riding) return StopState.Moving
    val leg = progress.leg ?: return StopState.Moving
    val mode = leg.line?.mode ?: return StopState.Moving
    val stops = leg.stops
    fun distance(p: Coordinate, stop: StopTime) = stop.coordinate?.let { p.distance(it) } ?: Double.POSITIVE_INFINITY

    if (speed != null && position != null) {
        if (GPSSpeed.lowest(speed, speedAccuracy) < 0.8) {
            val nearest = stops.minByOrNull { distance(position, it) }
            if (nearest != null && distance(position, nearest) <= mode.atStopTolerance &&
                (nearest.id != stops.firstOrNull()?.id || now >= leg.departure)
            ) return StopState.Docked(nearest)
        }
        // La position des arrêts connue, « arrive à » et « repart de » se jugent sur la distance, le long du tracé.
        val next = progress.nextStop
        val k = next?.let { n -> stops.indexOfFirst { it.id == n.id } } ?: -1
        if (next != null && next.coordinate != null && k >= 0) {
            val reach = maxOf(mode.approachRadius, speed * 25)
            // Un arrêt compte pour passé 30 m avant d'y être : la rame y arrive encore.
            if (k > 1) {
                val left = leg.alongAhead(position, k - 1)
                if (left != null && left > 0 && left <= reach) return StopState.Arriving(stops[k - 1])
            }
            if (leg.distanceAhead(position, k) <= reach) return StopState.Arriving(next)
            if (speed > 3 && k > 0 && distance(position, stops[k - 1]) <= maxOf(mode.approachRadius, speed * 15)) {
                return StopState.Departing(stops[k - 1])
            }
            return StopState.Moving
        }
        if (speed > 3) {
            val left = stops.lastOrNull { dwellEnd(it) <= now }
            if (left != null && now.timeIntervalSince(dwellEnd(left)) < 15) return StopState.Departing(left)
            if (next != null && next.arrival.timeIntervalSince(now) < 30) return StopState.Arriving(next)
            return StopState.Moving
        }
    }

    // D'après les horaires : la rame devrait être à l'arrêt, mais rien ne l'a vue s'y arrêter.
    for (stop in stops.drop(1)) {
        if (stop.arrival - 5 <= now && now < dwellEnd(stop)) return StopState.Arriving(stop)
    }
    val left = stops.lastOrNull { dwellEnd(it) <= now }
    if (left != null && now.timeIntervalSince(dwellEnd(left)) < 15) return StopState.Departing(left)
    val next = progress.nextStop
    if (next != null && next.arrival.timeIntervalSince(now) < 30) return StopState.Arriving(next)
    return StopState.Moving
}

/**
 * Vue à quai à `stop` depuis `since`, la rame y reste jusqu'à preuve du départ : une vitesse GPS nette, une position
 * sortie de l'arrêt, les capteurs qui la sentent repartir, ou 3 min.
 */
fun TripTracker.staysDocked(
    stop: StopTime, mode: TransitMode, since: Date, now: Date, position: Coordinate?, accuracy: Double?,
    speed: Double?, speedAccuracy: Double?, sensors: TrainMotionPhase, sensorsSince: Date?,
): Boolean {
    if (now.timeIntervalSince(since) >= 180) return false
    if (DockHold.departureFelt(since, sensors, sensorsSince)) return false
    if (speed == null) return sensors == TrainMotionPhase.stopped
    if (GPSSpeed.isClearlyMoving(speed, speedAccuracy)) return false
    val quay = stop.coordinate
    if (position != null && quay != null && position.distance(quay) > maxOf(mode.atStopTolerance, accuracy ?: 0.0) + 30) return false
    return true
}

/** Fin de l'arrêt à quai, avec au moins 15 s d'arrêt affiché (les horaires indiquent souvent 0 s). */
fun TripTracker.dwellEnd(stop: StopTime): Date = maxOf2(stop.departure, stop.arrival + 15)

/**
 * « À quai » affiché, sans clignoter : vue à quai, la rame y reste jusqu'à preuve du départ ; partie d'après les
 * capteurs, une vitesse GPS dans le bruit ne l'y remet pas (une minute au plus).
 */
class DockHold {
    private data class Dock(val legID: String, val stopID: String, val since: Date)

    /** L'arrêt où la rame est vue à quai, et depuis quand. */
    private var held: Dock? = null
    /** Le dernier arrêt qu'elle a quitté d'après les capteurs, et quand on l'a su. */
    private var left: Dock? = null
    private var leftAt: Date? = null

    fun reset() {
        held = null
        left = null
        leftAt = null
    }

    /** L'état à afficher, d'après celui que donnent l'horaire, le GPS et les capteurs (`state`). */
    fun apply(
        state: StopState, leg: Leg, now: Date, position: Coordinate?, accuracy: Double?,
        speed: Double?, speedAccuracy: Double?, sensors: TrainMotionPhase, sensorsSince: Date?,
    ): StopState {
        val mode = leg.line?.mode
        if (mode == null) {
            reset()
            return state
        }
        if (state is StopState.Docked) {
            val stop = state.s
            val dockLeft = left
            val at = leftAt
            if (dockLeft != null && at != null && dockLeft.legID == leg.id && dockLeft.stopID == stop.id &&
                now.timeIntervalSince(at) < 60 && departureFelt(dockLeft.since, sensors, sensorsSince)
            ) return StopState.Departing(stop)
            if (held?.legID != leg.id || held?.stopID != stop.id) {
                held = Dock(leg.id, stop.id, now)
                left = null
                leftAt = null
            }
            val dock = held
            if (dock != null && departureFelt(dock.since, sensors, sensorsSince)) {
                left = dock
                leftAt = now
                held = null
                return StopState.Departing(stop)
            }
            return state
        }
        val dock = held
        val stop = dock?.let { d -> leg.stops.firstOrNull { it.id == d.stopID } }
        if (dock == null || dock.legID != leg.id || stop == null) {
            held = null
            return state
        }
        if (TripTracker.staysDocked(stop, mode, dock.since, now, position, accuracy, speed, speedAccuracy, sensors, sensorsSince)) {
            return StopState.Docked(stop)
        }
        if (departureFelt(dock.since, sensors, sensorsSince)) {
            left = dock
            leftAt = now
        }
        held = null
        return state
    }

    companion object {
        /** Les capteurs sentent la rame rouler depuis l'arrêt commencé à `since` (pas depuis avant). */
        fun departureFelt(since: Date, sensors: TrainMotionPhase, sensorsSince: Date?): Boolean {
            if (sensors != TrainMotionPhase.moving) return false
            val moving = sensorsSince ?: return false
            return moving >= since - 2
        }
    }
}

/**
 * Ce qu'il reste à faire de la position jusqu'à l'arrêt n° `index`, le long du tracé ; à vol d'oiseau faute de tracé
 * fiable. Jamais moins que la distance directe ; l'infini sans position de l'arrêt.
 */
fun Leg.distanceAhead(position: Coordinate, toStop: Int): Double {
    if (toStop !in stops.indices) return Double.POSITIVE_INFINITY
    val target = stops[toStop].coordinate ?: return Double.POSITIVE_INFINITY
    val straight = position.distance(target)
    return maxOf(straight, alongAhead(position, toStop) ?: straight)
}

/**
 * Ce qu'il reste à faire jusqu'à l'arrêt n° `index` le long du tracé, négatif une fois passé ; nil sans tracé fiable
 * (position à plus de 60 m de la ligne, ligne droite tirée entre deux gares, arrêts sans position).
 */
fun Leg.alongAhead(position: Coordinate, toStop: Int): Double? {
    if (toStop !in stops.indices) return null
    val track = if (path.size >= 2) path else stops.mapNotNull { it.coordinate }
    if (track.size < 2) return null
    val cum = PolylineMath.cumulative(track)
    val fit = PolylineMath.fit(position, track, cum) ?: return null
    if (fit.coarse || fit.offset > 60) return null
    // La position de l'arrêt sur le tracé, jamais avant celle des arrêts d'avant (tracé qui repasse par là).
    var mark = 0.0
    for (stop in stops.subList(0, toStop + 1)) {
        val coordinate = stop.coordinate ?: return null
        mark = maxOf(mark, PolylineMath.project(coordinate, track, cum))
    }
    return mark - fit.along
}

/**
 * Temps de parcours prévu de la position GPS jusqu'à l'arrêt de descente, d'après l'avancée le long de la ligne et les
 * horaires théoriques (sinon ceux de la section). nil loin de la ligne, sur une ligne droite tirée faute de géométrie,
 * ou sans les positions des arrêts.
 */
fun Leg.plannedTimeRemaining(position: Coordinate, accuracy: Double): TimeInterval? {
    val track = if (path.size >= 2) path else stops.mapNotNull { it.coordinate }
    if (stops.size < 2 || track.size < 2) return null
    val cum = PolylineMath.cumulative(track)
    val fit = PolylineMath.fit(position, track, cum) ?: return null
    if (fit.coarse || fit.offset > maxOf(60.0, accuracy + 25)) return null
    val positions = ArrayList<Double>()
    for (stop in stops) {
        val coordinate = stop.coordinate ?: return null
        positions.add(maxOf(positions.lastOrNull() ?: 0.0, PolylineMath.project(coordinate, track, cum)))
    }
    val base = stops.all { it.baseArrival != null && it.baseDeparture != null }
    fun arrival(i: Int): Date = if (base) stops[i].baseArrival!! else stops[i].arrival
    fun departure(i: Int): Date = if (base) stops[i].baseDeparture!! else stops[i].departure
    val last = stops.size - 1
    if (fit.along >= positions[last]) return 0.0
    val next = positions.indexOfFirst { it > fit.along }
    if (next <= 0) return maxOf(0.0, arrival(last).timeIntervalSince(departure(0)))
    val length = positions[next] - positions[next - 1]
    val left = if (length > 1) (positions[next] - fit.along) / length else 1.0
    val segment = maxOf(0.0, arrival(next).timeIntervalSince(departure(next - 1)))
    return left * segment + maxOf(0.0, arrival(last).timeIntervalSince(arrival(next)))
}

/** Immobile d'après les positions seules (à l'abri d'un arrêt de bus, des positions précises sans vitesse). */
object Stillness {
    data class Fix(val coordinate: Coordinate, val accuracy: Double, val at: Date)

    /**
     * Sur les `window` dernières secondes (au moins), toutes les positions précises tiennent à `radius` m de leur centre :
     * on ne bouge pas. Faux sans assez de positions pour le dire.
     */
    fun isStill(fixes: List<Fix>, now: Date, window: TimeInterval = 25.0, radius: Double = 15.0): Boolean {
        val recent = fixes.filter { it.accuracy <= 30 && it.at <= now && it.at >= now - (window + 15) }
        if (recent.size < 3) return false
        val oldest = recent.minOf { it.at.seconds }
        val newest = recent.maxOf { it.at.seconds }
        if (oldest > (now - window).seconds || newest < (now - 10).seconds) return false
        val center = Coordinate(
            recent.sumOf { it.coordinate.latitude } / recent.size,
            recent.sumOf { it.coordinate.longitude } / recent.size,
        )
        return recent.all { it.coordinate.distance(center) <= radius }
    }
}
