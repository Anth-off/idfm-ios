package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import java.time.DayOfWeek
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.TemporalAdjusters
import kotlin.math.max

// Trajets et dépenses : l'historique des trajets (guidés par Ligne, ou validations du passe Navigo) et ce qu'ils
// coûtent selon le titre de transport.

/** Titre de transport de l'utilisateur. */
@Serializable
enum class TransportPass {
    navigoMonth, navigoYear, navigoWeek, libertePlus, tickets;

    val id: String get() = name

    val title: String
        get() = when (this) {
            navigoMonth -> "Navigo Mois"
            navigoYear -> "Navigo Annuel"
            navigoWeek -> "Navigo Semaine"
            libertePlus -> "Navigo Liberté+"
            tickets -> tr("Tickets à l'unité")
        }

    /** Forfait : prix fixe, trajets illimités. Sinon, on paie chaque trajet. */
    val isFlatRate: Boolean get() = this == navigoMonth || this == navigoYear || this == navigoWeek
}

/** Tarifs Île-de-France Mobilités au 1er janvier 2026 (guide tarifaire IDFM), toutes zones. Tarif réduit : moitié prix. */
object Fares2026 {
    const val navigoMonth = 90.80
    const val navigoWeek = 32.40
    const val navigoYear = 998.80
    /** Plafond quotidien de Liberté+ : une fois ce montant atteint dans la journée, la suite est offerte. */
    const val navigoDay = 12.30
    /** Ticket Métro-Train-RER et ticket Bus-Tram, à l'unité. */
    const val ticketRail = 2.55
    const val ticketBus = 2.05
    /** Navigo Liberté+, par trajet. */
    const val liberteRail = 2.04
    const val liberteBus = 1.64
    /** Trajet vers ou depuis Orly ou Roissy-Charles-de-Gaulle (ticket ou Liberté+), hors plafond. */
    const val airport = 14.0
}

/** Ce qu'un trajet emprunte, pour le tarif : métro-train-RER, bus-tram, aéroport. */
data class FareKind(val rail: Boolean, val bus: Boolean, val airport: Boolean) {
    companion object {
        private val airportWords = listOf("aéroport", "aeroport", "orly", "charles de gaulle", "charles-de-gaulle", "roissy")

        fun of(lines: List<LineInfo>, places: List<String>): FareKind {
            val rail = lines.any { it.mode in listOf(TransitMode.metro, TransitMode.rer, TransitMode.train, TransitMode.cable, TransitMode.other) }
            val bus = lines.any { it.mode == TransitMode.bus || it.mode == TransitMode.tram }
            val airport = rail && places.any { place ->
                val folded = place.lowercase(FRENCH)
                airportWords.any { folded.contains(it) }
            }
            return FareKind(rail, bus, airport)
        }
    }
}

/** Un trajet fait : guidé par Ligne, ou déduit d'une validation du passe Navigo. */
@Serializable
data class TripRecord(
    val id: String,
    val start: Date,
    val end: Date,
    val origin: String,
    val destination: String,
    val lines: List<LineInfo>,
    val source: Source,
    /** Validation sans trajet guidé : en bus ou tram plutôt qu'en métro (d'après le lieu ou le commerçant). */
    val isBusOnly: Boolean = false,
    /** Distance parcourue en transport, en mètres (trajets guidés), pour le bilan carbone. */
    val distance: Double? = null,
    /** La part de cette distance par mode (métro, RER, bus…), en mètres. */
    val distanceByMode: Map<String, Double>? = null,
    /** Arrivée prévue par l'horaire à la dernière descente (trajets guidés), pour le justificatif de retard. */
    val plannedArrival: Date? = null,
    /** Retard à la dernière descente, en secondes (positif en retard). */
    val arrivalDelay: TimeInterval? = null,
    /** Les arrêts de la dernière ligne prise, après la montée et jusqu'à la descente prévue (trajets guidés). */
    val stops: List<Stop>? = null,
    /** L'arrêt de `stops` où le voyageur dit être descendu ; nil : la descente prévue (le dernier). */
    val alightedAt: Int? = null,
    /** Les passages au portique sur lesquels repose ce trajet guidé. Vide : aucun passage ; nil : ancienne version. */
    val validations: List<Date>? = null,
    /** Le trajet guidé dont il fait partie : ses passages suivants sont des correspondances (payées une fois). */
    val journey: String? = null,
    /** L'arrivée a été choisie par le voyageur (« Où êtes-vous descendu ? ») : le guidage ne la remplace plus. */
    val exitChosen: Boolean? = null,
) {
    @Serializable
    enum class Source { guidance, navigo }

    /** Un arrêt de la dernière ligne prise : son nom, l'heure de passage (recalée, et prévue), la distance depuis la montée. */
    @Serializable
    data class Stop(
        val name: String,
        val arrival: Date? = null,
        val plannedArrival: Date? = null,
        /** En mètres, depuis l'arrêt de montée. */
        val distance: Double,
    )

    /**
     * L'arrêt où le voyageur dit être descendu, parmi `stops` : l'arrivée, l'heure, la distance et le bilan carbone
     * suivent (un arrêt plus tôt retire le bout de ligne non parcouru, ou le rend).
     */
    fun alighting(atStop: Int): TripRecord {
        val stops = stops ?: return this
        if (atStop !in stops.indices) return this
        val chosen = stops[atStop]
        val current = stops[alightedAt?.takeIf { it in stops.indices } ?: (stops.size - 1)]
        val delta = chosen.distance - current.distance
        var newDistance = distance
        var newByMode = distanceByMode
        if (distance != null) {
            newDistance = max(0.0, distance + delta)
            if (distanceByMode != null) {
                val byMode = distanceByMode.toMutableMap()
                val mode = (lines.lastOrNull()?.mode ?: TransitMode.other).name
                byMode[mode] = max(0.0, (byMode[mode] ?: 0.0) + delta)
                newByMode = byMode
            }
        }
        val arrival = chosen.arrival
        return copy(
            distance = newDistance,
            distanceByMode = newByMode,
            destination = chosen.name,
            exitChosen = true,
            alightedAt = if (atStop == stops.size - 1) null else atStop,
            end = if (arrival != null && arrival > start) arrival else end,
            plannedArrival = chosen.plannedArrival,
            arrivalDelay = chosen.arrival?.let { a -> chosen.plannedArrival?.let { a.timeIntervalSince(it) } },
        )
    }

    /** Descendu ailleurs (gare ou arrêt écrit par le voyageur) : seulement le nom de l'arrivée. */
    fun alighting(named: String): TripRecord {
        val trimmed = named.trim()
        if (trimmed.isEmpty()) return this
        return copy(destination = trimmed, exitChosen = true)
    }

    /**
     * Où l'on est sans doute descendu : là où commence, peu après, le trajet suivant (validation ou trajet guidé), s'il
     * part d'ailleurs. Par exemple : bus fini à 14:34, validation à 14:51 à la gare où il arrive.
     */
    fun likelyExit(among: List<TripRecord>, within: TimeInterval = 2 * 3600.0): Pair<String, Date>? {
        val next = among
            .filter { it.id != id && it.start > start && it.start >= end - 60.0 && it.start <= end + within }
            .minByOrNull { it.start } ?: return null
        if (next.origin == "Validation Navigo") return null
        val name = next.origin.trim()
        val same = { other: String -> name.folded() == other.folded() }
        if (name.isEmpty() || same(origin) || same(destination)) return null
        return name to next.start
    }

    val fareKind: FareKind
        get() {
            if (source == Source.navigo && lines.isEmpty()) {
                return FareKind(!isBusOnly, isBusOnly, FareKind.of(emptyList(), listOf(origin, destination)).airport)
            }
            return FareKind.of(lines, listOf(origin, destination) + lines.map { it.direction })
        }

    val duration: TimeInterval get() = max(0.0, end.timeIntervalSince(start))

    companion object {
        /** Le trajet guidé, tel qu'il s'est passé (horaires recalés en route) jusqu'à `end`. Nil si aucune ligne n'a été prise. */
        fun make(journey: Journey, endedAt: Date): TripRecord? {
            val end = endedAt
            val ridden = journey.legs.filter { it.kind == Leg.Kind.transit && it.departure <= end }
            val first = ridden.firstOrNull() ?: return null
            val last = ridden.last()
            val finished = last.arrival <= end
            // Le trajet entier est fait : sa destination. Sinon, l'arrêt où l'on descend de la dernière ligne prise.
            val complete = finished && journey.legs.lastOrNull { it.kind == Leg.Kind.transit }?.id == last.id
            val byMode = LinkedHashMap<String, Double>()
            for (leg in ridden) {
                val key = (leg.line?.mode ?: TransitMode.other).name
                byMode[key] = (byMode[key] ?: 0.0) + leg.rideDistance
            }
            val total = byMode.values.sum()
            val alighting = last.alightingStop
            val planned = alighting?.baseArrival ?: alighting?.baseDeparture
            var record = TripRecord(
                id = "${journey.id}-${first.departure.timeIntervalSince1970.toLong()}",
                start = first.departure,
                end = if (complete) minOf2(end, journey.arrival) else if (finished) minOf2(end, last.arrival) else end,
                origin = first.boardingStop?.name ?: journey.origin?.name ?: tr("Départ"),
                destination = if (complete) (journey.destination?.name ?: last.alightingStop?.name ?: tr("Arrivée"))
                else (last.alightingStop?.name ?: journey.destination?.name ?: tr("Arrivée")),
                lines = ridden.mapNotNull { it.line },
                source = Source.guidance,
                distance = if (total > 0) total else null,
                distanceByMode = if (total > 0) byMode else null,
            )
            val actual = alighting?.arrival
            if (finished && planned != null && actual != null) {
                record = record.copy(plannedArrival = planned, arrivalDelay = actual.timeIntervalSince(planned))
            }
            return record.copy(stops = stops(after = last))
        }

        /** Les arrêts d'une ligne après la montée, avec la distance parcourue jusqu'à chacun. */
        internal fun stops(after: Leg): List<Stop>? {
            val leg = after
            if (leg.stops.size < 2) return null
            val cumulative = ArrayList<Double>().apply { add(0.0) }
            for (k in 1 until leg.stops.size) {
                val a = leg.stops[k - 1].coordinate
                val b = leg.stops[k].coordinate
                val step = if (a != null && b != null) a.distance(b) else 0.0
                cumulative.add(cumulative[k - 1] + step)
            }
            val total = cumulative.last()
            val ride = leg.rideDistance
            val scale = if (total > 0 && ride > 0) ride / total else 1.0
            return (1 until leg.stops.size).map { k ->
                Stop(leg.stops[k].name, leg.stops[k].arrival, leg.stops[k].baseArrival, cumulative[k] * scale)
            }
        }
    }
}

/** Une validation du passe Navigo (transmise par le Wallet sur iPhone ; saisie ou détectée sur Android). */
@Serializable
data class NavigoValidation(
    val date: Date,
    /** Dernière position connue au moment de la validation (souvent l'entrée de la station). */
    val coordinate: Coordinate? = null,
    val accuracy: Double? = null,
    /** Station retrouvée (guidage en cours, ou position). */
    val station: String? = null,
    /** Ce que transmet le Wallet, s'il le transmet (commerçant, montant). */
    val merchant: String? = null,
    val amount: Double? = null,
    /** Où le voyageur dit être descendu (une validation ne dit que l'entrée). */
    val exit: String? = null,
    /** La ou les lignes prises depuis ce passage, d'après le guidage. */
    val lines: List<LineInfo>? = null,
    /** Validation à la sortie d'une gare de RER : elle finit un trajet, elle n'en commence pas un. */
    val isExit: Boolean? = null,
    /** Le trajet guidé dont ce passage fait partie : ses passages suivants sont des correspondances. */
    val journey: String? = null,
) {
    val id: String get() = swiftDescription(date.timeIntervalSince1970)

    /** Un valideur de bus ou de tram plutôt qu'un portique (d'après ce que transmet le Wallet). */
    val looksLikeBus: Boolean
        get() {
            val merchant = merchant?.lowercase() ?: return false
            return merchant.contains("bus") || merchant.contains("tram")
        }
}

/** Le bilan d'un mois : nombre de trajets, dépense avec son titre, et ce qu'elle aurait été avec les autres. */
data class MonthlyExpenses(
    val trips: Int,
    val railTrips: Int,
    val busTrips: Int,
    /** Ce que coûte le mois avec le titre choisi. */
    val spent: Double,
    /** Avec chaque titre (pour comparer). */
    val byPass: Map<TransportPass, Double>,
) {
    /** Forfait : ce que revient chaque trajet. */
    val costPerTrip: Double? get() = if (trips > 0) spent / trips else null

    /** Le titre le moins cher pour ces trajets. */
    val cheapest: TransportPass? get() = byPass.minByOrNull { it.value }?.key
}

object Expenses {
    /** Le fuseau des calculs par jour, semaine et mois (heure de Paris, semaines du lundi). */
    val zone: ZoneId = PARIS

    /** Ce que coûte un trajet payé à l'usage (tickets ou Liberté+). Nil pour un forfait. */
    fun price(kind: FareKind, pass: TransportPass, reduced: Boolean): Double? {
        val factor = if (reduced) 0.5 else 1.0
        return when (pass) {
            TransportPass.tickets -> {
                if (kind.airport) Fares2026.airport * factor + (if (kind.bus) Fares2026.ticketBus * factor else 0.0)
                else ((if (kind.rail) Fares2026.ticketRail else 0.0) + (if (kind.bus) Fares2026.ticketBus else 0.0)) * factor
            }
            TransportPass.libertePlus -> {
                if (kind.airport) Fares2026.airport * factor + (if (kind.bus) Fares2026.liberteBus * factor else 0.0)
                // Bus ou tram puis métro, train ou RER : une seule course, au prix du métro-train-RER.
                else (if (kind.rail) Fares2026.liberteRail else if (kind.bus) Fares2026.liberteBus else 0.0) * factor
            }
            TransportPass.navigoMonth, TransportPass.navigoYear, TransportPass.navigoWeek -> null
        }
    }

    /**
     * Les courses : un trajet et ses correspondances, payés une fois (passages d'un même trajet guidé, dans les délais
     * d'IDFM : 2 h depuis une première validation en métro, train ou RER, 1 h 30 depuis un bus ou un tram).
     */
    fun fares(trips: List<TripRecord>): List<List<TripRecord>> {
        val groups = ArrayList<MutableList<TripRecord>>()
        for (trip in trips.sortedBy { it.start }) {
            val first = groups.lastOrNull()?.firstOrNull()
            val journey = trip.journey
            if (journey != null && first != null && first.journey == journey &&
                !trip.fareKind.airport && !first.fareKind.airport &&
                trip.start.timeIntervalSince(first.start) <= (if (first.fareKind.rail) 2 * 3600.0 else 90 * 60.0)
            ) {
                groups.last().add(trip)
            } else {
                groups.add(mutableListOf(trip))
            }
        }
        return groups
    }

    /** Ce qu'emprunte une course, toutes correspondances comprises. */
    fun kind(ofFare: List<TripRecord>): FareKind {
        val kinds = ofFare.map { it.fareKind }
        return FareKind(kinds.any { it.rail }, kinds.any { it.bus }, kinds.any { it.airport })
    }

    /** Ce que coûte chaque trajet dans sa course (le premier son prix, une correspondance ce qu'elle ajoute), par identifiant. */
    fun prices(of: List<TripRecord>, pass: TransportPass, reduced: Boolean): Map<String, TripPrice> {
        val result = HashMap<String, TripPrice>()
        for (group in fares(of)) {
            var paid = 0.0
            for ((index, trip) in group.withIndex()) {
                val total = price(kind(group.subList(0, index + 1)), pass, reduced)
                if (total == null) {
                    result[trip.id] = TripPrice(null, index > 0)
                    continue
                }
                result[trip.id] = TripPrice(max(0.0, total - paid), index > 0)
                paid = max(paid, total)
            }
        }
        return result
    }

    /** Le mois de `month` (n'importe quel jour du mois) : trajets, dépense, comparaison des titres. */
    fun month(month: Date, trips: List<TripRecord>, pass: TransportPass, reduced: Boolean, zone: ZoneId = this.zone): MonthlyExpenses {
        val reference = ZonedDateTime.ofInstant(month.instant, zone)
        val inMonth = trips.filter {
            val day = ZonedDateTime.ofInstant(it.start.instant, zone)
            day.year == reference.year && day.month == reference.month
        }
        val byPass = LinkedHashMap<TransportPass, Double>()
        for (candidate in TransportPass.entries) byPass[candidate] = cost(inMonth, candidate, reduced, zone)
        // Un trajet et ses correspondances comptent pour un seul trajet, comme sur la facture d'IDFM.
        val kinds = fares(inMonth).map { kind(it) }
        return MonthlyExpenses(
            trips = kinds.size,
            railTrips = kinds.count { it.rail },
            busTrips = kinds.count { it.bus && !it.rail },
            spent = byPass[pass] ?: 0.0,
            byPass = byPass,
        )
    }

    /** Le début de la semaine (lundi 0 h, heure de Paris) d'une date. */
    fun startOfWeek(date: Date, zone: ZoneId = this.zone): Date {
        val day = ZonedDateTime.ofInstant(date.instant, zone).toLocalDate().with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
        return Date.of(day.atStartOfDay(zone).toInstant())
    }

    /** Minuit (heure de Paris) le jour d'une date. */
    fun startOfDay(date: Date, zone: ZoneId = this.zone): Date =
        Date.of(ZonedDateTime.ofInstant(date.instant, zone).toLocalDate().atStartOfDay(zone).toInstant())

    /** Ce que coûtent ces trajets (d'un même mois) avec un titre donné. */
    internal fun cost(trips: List<TripRecord>, pass: TransportPass, reduced: Boolean, zone: ZoneId): Double {
        val factor = if (reduced) 0.5 else 1.0
        return when (pass) {
            TransportPass.navigoMonth -> if (trips.isEmpty()) 0.0 else Fares2026.navigoMonth * factor
            TransportPass.navigoYear -> if (trips.isEmpty()) 0.0 else Fares2026.navigoYear / 12 * factor
            TransportPass.navigoWeek -> {
                // Une semaine de Navigo par semaine où l'on a voyagé.
                val weeks = trips.map { startOfWeek(it.start, zone) }.toSet()
                weeks.size * Fares2026.navigoWeek * factor
            }
            TransportPass.tickets ->
                // Un ticket par course, et un de chaque sorte quand on passe du bus au métro.
                fares(trips).sumOf { price(kind(it), TransportPass.tickets, reduced) ?: 0.0 }
            TransportPass.libertePlus -> {
                // Plafond du Navigo Jour par journée, hors aéroports.
                var total = 0.0
                val days = fares(trips).groupBy { startOfDay(it[0].start, zone) }
                for ((_, dayFares) in days) {
                    var capped = 0.0
                    var airports = 0.0
                    for (fare in dayFares) {
                        val fareKind = kind(fare)
                        if (fareKind.airport) {
                            airports += Fares2026.airport * factor
                            if (fareKind.bus) capped += Fares2026.liberteBus * factor
                        } else {
                            capped += price(fareKind, TransportPass.libertePlus, reduced) ?: 0.0
                        }
                    }
                    total += minOf(capped, Fares2026.navigoDay * factor) + airports
                }
                total
            }
        }
    }

    /**
     * Des validations Navigo qu'aucun trajet guidé ne couvre deviennent des trajets (à l'entrée d'une station : un
     * trajet en métro-train-RER ; à un valideur de bus : un trajet en bus-tram). Une validation de sortie donne la
     * sortie de la validation d'avant.
     */
    fun trips(from: List<NavigoValidation>, besides: List<TripRecord>): List<TripRecord> {
        val sorted = from.sortedBy { it.date }
        return sorted.mapIndexedNotNull { index, validation ->
            if (validation.isExit == true || besides.any { it.covers(validation) }) return@mapIndexedNotNull null
            var exit = validation.exit
            val next = sorted.getOrNull(index + 1)
            if (exit == null && next != null && next.isExit == true && next.date.timeIntervalSince(validation.date) < 3 * 3600) {
                exit = next.station
            }
            TripRecord(
                id = "navigo-${validation.date.timeIntervalSince1970.toLong()}",
                start = validation.date,
                end = validation.date,
                origin = validation.station ?: "Validation Navigo",
                destination = exit ?: "",
                lines = validation.lines ?: emptyList(),
                source = TripRecord.Source.navigo,
                isBusOnly = validation.looksLikeBus,
                journey = validation.journey,
            )
        }
    }
}

// Bilan carbone

/** Distance parcourue sur cette section : celle donnée par IDFM, sinon d'arrêt en arrêt. */
val Leg.rideDistance: Double
    get() {
        val d = distance
        if (d > 0) return d
        val points = stops.mapNotNull { it.coordinate }
        return points.zipWithNext().sumOf { (a, b) -> a.distance(b) }
    }

/**
 * Le CO₂ évité en prenant les transports plutôt que la voiture, d'après les distances des trajets guidés. Ordres de
 * grandeur ADEME (impactco2.fr), en grammes d'équivalent CO₂ par km et par voyageur ; la voiture est comptée
 * thermique, seule à bord. Une estimation, pas une mesure.
 */
object CarbonFootprint {
    const val car = 218.0

    fun factor(mode: TransitMode): Double = when (mode) {
        TransitMode.metro -> 4.4
        TransitMode.rer, TransitMode.train -> 5.0
        TransitMode.tram -> 4.3
        TransitMode.bus -> 113.0
        TransitMode.cable, TransitMode.other -> 10.0
    }

    data class Summary(
        /** Kilomètres en transport (trajets dont la distance est connue). */
        val kilometers: Double,
        /** Kilogrammes de CO₂ émis en transport. */
        val emitted: Double,
        /** Kilogrammes de CO₂ qu'aurait émis la voiture, moins ceux émis : évités. */
        val avoided: Double,
        /** Trajets comptés (avec une distance connue). */
        val trips: Int,
    )

    fun summary(trips: List<TripRecord>): Summary {
        var kilometers = 0.0
        var emitted = 0.0
        var counted = 0
        for (trip in trips) {
            val byMode = trip.distanceByMode ?: trip.distance?.let { mapOf("other" to it) } ?: continue
            counted += 1
            for ((mode, meters) in byMode) {
                val km = meters / 1000
                kilometers += km
                emitted += km * factor(TransitMode.entries.firstOrNull { it.name == mode } ?: TransitMode.other) / 1000
            }
        }
        val avoided = max(0.0, kilometers * car / 1000 - emitted)
        return Summary(kilometers, emitted, avoided, counted)
    }
}

// Conseil de titre

object PassAdvice {
    /** « Avec vos trajets de ce mois, le Navigo Mois vous aurait coûté 14 € de moins. » (au moins 3 € d'écart) */
    fun saving(summary: MonthlyExpenses, current: TransportPass): Pair<TransportPass, Double>? {
        if (summary.trips <= 0) return null
        val cheapest = summary.cheapest ?: return null
        if (cheapest == current) return null
        val mine = summary.byPass[current] ?: return null
        val best = summary.byPass[cheapest] ?: return null
        if (mine - best < 3) return null
        return cheapest to (mine - best)
    }
}
