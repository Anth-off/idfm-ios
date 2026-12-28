package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

// Ce qui prouve un trajet : les passages au portique (validations Navigo) et la montée constatée par le guidage (GPS,
// capteurs, bouton « Je suis dans »). L'horaire seul ne prouve rien.

/**
 * Métro, RER, train : on change de ligne sans repasser de portique. Un bus, un tram, le funiculaire ou le câble se
 * valident à chaque montée.
 */
val TransitMode.staysInRailNetwork: Boolean get() = this == TransitMode.metro || this == TransitMode.rer || this == TransitMode.train

/**
 * Les noms de gares et d'arrêts, comparés sans les « Gare de », les accents ni la ponctuation : « Gare d'Ermont -
 * Eaubonne » et « Ermont-Eaubonne » sont la même gare.
 */
object StationName {
    private val prefixes = listOf("gare de ", "gare du ", "gare des ", "gare d'", "gare d’", "gare ")

    fun key(name: String): String {
        var text = name.folded()
        for (prefix in prefixes) {
            if (text.startsWith(prefix)) {
                text = text.substring(prefix.length)
                break
            }
        }
        return text.words().joinToString(" ")
    }

    /** La même gare (ou l'une dans le nom de l'autre : « Ermont - Eaubonne » et « Ermont - Eaubonne RER »). */
    fun same(a: String, b: String): Boolean {
        val x = key(a)
        val y = key(b)
        if (x.isEmpty() || y.isEmpty()) return false
        return x == y || x.contains(y) || y.contains(x)
    }
}

/**
 * Les passages au portique pendant un trajet guidé : la validation d'entrée de chaque section et les validations de
 * sortie (gare de RER), par identifiant de section.
 */
data class RidePasses(val entries: Map<String, Date> = emptyMap(), val exits: Map<String, Date> = emptyMap()) {
    val isEmpty: Boolean get() = entries.isEmpty() && exits.isEmpty()

    /**
     * Ceux vus en direct par le guidage, complétés par les validations enregistrées pendant le trajet : une validation
     * entre 30 min avant et 10 min après le départ d'une section, à sa gare (position, ou nom de la gare ; sans l'un ni
     * l'autre, à 15 min près).
     */
    fun completed(with: List<NavigoValidation>, journey: Journey, until: Date): RidePasses {
        val result = entries.toMutableMap()
        val known = entries.values + exits.values
        val free = with
            .filter { validation ->
                validation.isExit != true && validation.date <= until &&
                    known.none { abs(it.timeIntervalSince(validation.date)) < 2 }
            }
            .sortedBy { it.date }
            .toMutableList()
        val transit = journey.legs.filter { it.kind == Leg.Kind.transit }
        for ((index, leg) in transit.withIndex()) {
            if (result[leg.id] != null) continue
            val boarding = leg.boardingStop ?: continue
            // Pas avant d'être descendu de la section d'avant (2 min de marge pour les horaires recalés).
            val notBefore = if (index > 0) transit[index - 1].arrival - 120.0 else Date.distantPast
            val from = maxOf2(notBefore, leg.departure - 30 * 60.0)
            val to = leg.departure + 10 * 60.0
            val candidates = free.filter {
                it.date >= from && it.date <= to && (!it.looksLikeBus || leg.line?.mode?.sharesTheRoad == true) &&
                    validation(it, boarding, leg.departure)
            }
            val match = candidates.minByOrNull { abs(it.date.timeIntervalSince(leg.departure)) } ?: continue
            result[leg.id] = match.date
            free.removeAll { abs(it.date.timeIntervalSince(match.date)) < 1 }
        }
        return copy(entries = result)
    }

    /** Seulement les sections où la montée a aussi été constatée. */
    fun keeping(boarded: Set<String>): RidePasses =
        RidePasses(entries.filterKeys { it in boarded }, exits.filterKeys { it in boarded })

    companion object {
        /** La validation a eu lieu à cet arrêt : position à 400 m près (plus l'imprécision), ou même nom de gare. */
        internal fun validation(validation: NavigoValidation, stop: StopTime, departure: Date): Boolean {
            var located = false
            val here = validation.coordinate
            val there = stop.coordinate
            if (here != null && there != null) {
                located = true
                if (here.distance(there) <= 400 + min(max(validation.accuracy ?: 100.0, 0.0), 300.0)) return true
            }
            val station = validation.station
            if (!station.isNullOrEmpty() && station != "Validation Navigo") {
                located = true
                if (StationName.same(station, stop.name)) return true
            }
            return !located && abs(validation.date.timeIntervalSince(departure)) <= 15 * 60
        }
    }
}

object RideEvidence {
    /**
     * Les sections vraiment prises, dans l'ordre. Une section validée est prise. Sans aucune validation, il faut que la
     * montée ait été constatée. Avec des validations, une section sans passage à elle n'est qu'une correspondance sans
     * portique : métro, RER ou train, montée constatée, juste après une section prise de métro, RER ou train.
     */
    fun taken(journey: Journey, passes: RidePasses, boarded: Set<String>, until: Date): List<Leg> {
        val transit = journey.legs.filter { it.kind == Leg.Kind.transit }
        val withPasses = passes.entries.isNotEmpty()
        val taken = ArrayList<Leg>()
        for ((index, leg) in transit.withIndex()) {
            val entry = passes.entries[leg.id]
            if (entry != null && entry <= until) {
                taken.add(leg)
                continue
            }
            val exit = passes.exits[leg.id]
            if (exit != null && exit <= until) {
                taken.add(leg)
                continue
            }
            if (leg.id !in boarded || leg.departure > until + 60.0) continue
            if (withPasses) {
                val last = taken.lastOrNull()
                if (leg.line?.mode?.staysInRailNetwork != true || index == 0 || last == null ||
                    last.id != transit[index - 1].id || last.line?.mode?.staysInRailNetwork != true
                ) continue
            }
            taken.add(leg)
        }
        return taken
    }
}

/** Ce que coûte un trajet dans sa course (voir `Expenses.prices`). */
data class TripPrice(
    /** Nil : compris dans le forfait. */
    val amount: Double?,
    /** Correspondance d'un passage précédent du même trajet guidé. */
    val isConnection: Boolean,
) {
    /** Rien de plus à payer : compris dans le forfait, ou correspondance. */
    val isFree: Boolean
        get() {
            val amount = amount ?: return true
            return isConnection && amount < 0.005
        }
}

/**
 * Le trajet guidé tel qu'il s'est passé, d'après ce qui le prouve (`RideEvidence`). Avec des validations : un trajet par
 * passage au portique, avec la ou les lignes prises depuis. Sans validation : un trajet avec les lignes où la montée a
 * été constatée. Rien de prouvé : aucun trajet.
 */
fun TripRecord.Companion.records(
    journey: Journey, endedAt: Date, passes: RidePasses, boarded: Set<String>, progress: TripProgress? = null,
): List<TripRecord> {
    val taken = RideEvidence.taken(journey, passes, boarded, endedAt)
    if (taken.isEmpty()) return emptyList()
    val transit = journey.legs.filter { it.kind == Leg.Kind.transit }
    val order = HashMap<String, Int>()
    transit.forEachIndexed { offset, leg -> order.putIfAbsent(leg.id, offset) }
    // Un nouveau trajet à chaque passage au portique, ou après une section qui n'a pas été prise.
    val groups = ArrayList<MutableList<Leg>>()
    for (leg in taken) {
        val previous = groups.lastOrNull()?.lastOrNull()?.let { order[it.id] }
        val follows = previous?.let { it + 1 == order[leg.id] } ?: false
        if (passes.entries[leg.id] != null || !follows) groups.add(mutableListOf(leg)) else groups.last().add(leg)
    }
    val withPasses = !passes.isEmpty
    val lastTransit = transit.lastOrNull()?.id
    return groups.mapIndexed { index, legs ->
        val isLast = index == groups.size - 1
        val record = segment(legs, journey, endedAt, passes, isLast, !withPasses && isLast && legs.lastOrNull()?.id == lastTransit)
        val current = legs.last()
        val remaining = progress?.stopsRemaining
        // À l'arrêt manuel du guidage, ignorer la partie encore à parcourir, même après l'horaire prévu.
        if (isLast && progress?.phase == TripProgress.Phase.riding && progress.leg?.id == current.id &&
            current.id !in passes.exits && remaining != null && remaining in 1..current.stops.lastIndex
        ) {
            val passed = current.stops.lastIndex - remaining
            val partial = if (passed > 0) record.alighting(passed - 1) else {
                val mode = (current.line?.mode ?: TransitMode.other).name
                val byMode = record.distanceByMode?.toMutableMap()
                if (byMode != null) byMode[mode] = maxOf(0.0, (byMode[mode] ?: 0.0) - current.rideDistance)
                record.copy(destination = current.boardingStop?.name ?: record.origin,
                    distance = byMode?.values?.sum(), distanceByMode = byMode, stops = null)
            }
            partial.copy(end = maxOf(record.start, endedAt), exitChosen = null, plannedArrival = null, arrivalDelay = null)
        } else record
    }
}

/** Un trajet : `legs` prises à la suite. `reachesDestination` : la dernière ligne du trajet guidé, sans validation. */
private fun segment(
    legs: List<Leg>, journey: Journey, end: Date, passes: RidePasses, isLast: Boolean, reachesDestination: Boolean,
): TripRecord {
    val first = legs[0]
    val last = legs[legs.size - 1]
    val entry = passes.entries[first.id]
    // Descendu : l'heure d'arrivée est passée, la sortie a été validée, ou une autre ligne a été prise ensuite.
    val finished = last.arrival <= end || passes.exits[last.id] != null || !isLast
    val complete = finished && reachesDestination
    val byMode = LinkedHashMap<String, Double>()
    for (leg in legs) {
        val key = (leg.line?.mode ?: TransitMode.other).name
        byMode[key] = (byMode[key] ?: 0.0) + leg.rideDistance
    }
    val total = byMode.values.sum()
    val start = entry?.let { minOf2(it, first.departure) } ?: first.departure
    val stopped = if (finished) (if (complete) minOf2(end, journey.arrival) else minOf2(end, last.arrival)) else end
    val alighting = last.alightingStop
    // Un passage au portique ne fait qu'un trajet : son identifiant suit le passage.
    var record = TripRecord(
        id = entry?.let { "pass-${it.timeIntervalSince1970.toLong()}" } ?: "${journey.id}-${first.departure.timeIntervalSince1970.toLong()}",
        start = start,
        end = maxOf2(start, stopped),
        origin = first.boardingStop?.name ?: journey.origin?.name ?: tr("Départ"),
        destination = if (complete) (journey.destination?.name ?: alighting?.name ?: tr("Arrivée")) else (alighting?.name ?: tr("Arrivée")),
        lines = legs.mapNotNull { it.line },
        source = TripRecord.Source.guidance,
        distance = if (total > 0) total else null,
        distanceByMode = if (total > 0) byMode else null,
    )
    // L'horaire prévu de la dernière descente, et le retard qu'on y a eu.
    val planned = alighting?.baseArrival ?: alighting?.baseDeparture
    val actual = alighting?.arrival
    if (finished && planned != null && actual != null) {
        record = record.copy(plannedArrival = planned, arrivalDelay = actual.timeIntervalSince(planned))
    }
    return record.copy(
        stops = TripRecord.stops(last),
        validations = (listOf(entry) + legs.map { passes.exits[it.id] }).filterNotNull(),
        journey = journey.id,
    )
}

/** Ce trajet guidé repose sur ce passage au portique ; sans liste de passages, le passage a eu lieu pendant le trajet. */
fun TripRecord.covers(validation: NavigoValidation): Boolean {
    val passes = validations
    if (!passes.isNullOrEmpty()) return passes.any { abs(it.timeIntervalSince(validation.date)) < 2 }
    return validation.date >= start - 900.0 && validation.date <= end + 120.0
}

/** L'arrivée dite par le voyageur : un arrêt de la ligne (l'heure, la distance et le retard suivent) ou un nom. */
fun TripRecord.choosingExit(name: String): TripRecord {
    val trimmed = name.trim()
    if (trimmed.isEmpty()) return this
    val index = stops?.indexOfFirst { StationName.key(it.name) == StationName.key(trimmed) } ?: -1
    if (index >= 0) return alighting(atStop = index)
    return alighting(named = trimmed)
}

/** Le même trajet, enregistré à nouveau par le guidage : l'arrivée choisie par le voyageur reste. */
fun TripRecord.keepingExit(previous: TripRecord): TripRecord {
    if (previous.exitChosen != true || previous.destination.isEmpty()) return this
    return choosingExit(previous.destination)
}

/** Les trajets guidés enregistrés avant le découpage par passage au portique. */
object TripTimeline {
    data class Migration(val trips: List<TripRecord>, val validations: List<NavigoValidation>)

    data class LinePlan(val lines: List<List<LineInfo>>, val dropped: List<LineInfo>)

    /**
     * Un ancien trajet guidé qui a eu des passages au portique : s'il a une ligne sans passage pour la justifier, il
     * laisse la place à ses passages, chacun avec sa ligne ; sinon il reste, rattaché à ses passages.
     */
    fun migrate(trips: List<TripRecord>, validations: List<NavigoValidation>): Migration {
        val result = trips.toMutableList()
        val passes = validations.toMutableList()
        for (record in trips) {
            if (record.source != TripRecord.Source.guidance || record.validations != null) continue
            val inside = passes.indices
                .filter { passes[it].isExit != true && record.covers(passes[it]) }
                .sortedBy { passes[it].date }
            if (inside.isEmpty()) continue
            val plan = lines(record.lines, inside.size)
            if (plan.dropped.isEmpty()) {
                val index = result.indexOfFirst { it.id == record.id }
                if (index < 0) continue
                result[index] = result[index].copy(validations = inside.map { passes[it].date })
                continue
            }
            for ((k, i) in inside.withIndex()) {
                if (passes[i].lines == null && plan.lines[k].isNotEmpty()) passes[i] = passes[i].copy(lines = plan.lines[k])
                if (passes[i].journey == null) passes[i] = passes[i].copy(journey = record.id)
            }
            result.removeAll { it.id == record.id }
        }
        return Migration(result, passes)
    }

    /** Les lignes d'un ancien trajet guidé réparties sur ses passages, dans l'ordre ; `dropped` : celles qu'aucun passage ne justifie. */
    internal fun lines(lines: List<LineInfo>, passes: Int): LinePlan {
        if (passes <= 0) return LinePlan(emptyList(), lines)
        val result = MutableList(passes) { mutableListOf<LineInfo>() }
        for (k in 0 until min(passes, lines.size)) result[k] = mutableListOf(lines[k])
        val dropped = ArrayList<LineInfo>()
        if (lines.size > passes) {
            var previous = lines[passes - 1]
            var following = true
            for (line in lines.subList(passes, lines.size)) {
                if (following && previous.mode.staysInRailNetwork && line.mode.staysInRailNetwork) {
                    result[passes - 1].add(line)
                    previous = line
                } else {
                    following = false
                    dropped.add(line)
                }
            }
        }
        return LinePlan(result, dropped)
    }
}
