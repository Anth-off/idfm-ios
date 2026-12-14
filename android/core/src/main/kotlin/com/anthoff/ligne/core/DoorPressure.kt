package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Les portes de la rame vues par le baromètre (méthode M-Loc, Ye, Gu, Tao et Lu, 2014) : dans une rame ventilée ou
 * climatisée, la pression de la voiture diffère de celle du quai. À l'ouverture des portes elle saute d'environ 0,3 à
 * 0,4 hPa en une ou deux secondes, reste stable, puis revient à la fermeture.
 */
class DoorPressureDetector(val settings: Settings = Settings()) {
    data class Settings(
        /** Saut minimal (hPa) pour une ouverture ou une fermeture de portes. */
        val minStep: Double = 0.2,
        /** Le saut se fait en moins de 3 s. */
        val stepWindow: TimeInterval = 3.0,
        /** Pression stable avant et après le saut, sur 4 s (écart max-min en hPa). */
        val calmWindow: TimeInterval = 4.0,
        val calmSpread: Double = 0.08,
        /** Portes ouvertes au moins 8 s, au plus 2 min. */
        val minOpen: TimeInterval = 8.0,
        val maxOpen: TimeInterval = 120.0,
    )

    sealed class Event {
        /** Portes probablement ouvertes à `at` (à confirmer par leur fermeture). */
        data class Opened(val at: Date) : Event()
        /** Portes ouvertes de `open` à `close` : la rame était à quai. */
        data class Cycle(val open: Date, val close: Date) : Event()
    }

    private val samples = ArrayList<Pair<Date, Double>>()
    private var lastStepAt: Date? = null
    private var openStep: Pair<Date, Double>? = null
    private val events = ArrayList<Event>()

    /** Une mesure de pression (hPa), environ une fois par seconde. */
    fun add(pressure: Double, at: Date) {
        samples.add(at to pressure)
        val keep = settings.calmWindow * 2 + settings.stepWindow + 4
        val first = samples.firstOrNull()
        if (first != null && at.timeIntervalSince(first.first) > keep) samples.removeAll { at.timeIntervalSince(it.first) > keep }
        detectStep(at)
        val open = openStep
        if (open != null && at.timeIntervalSince(open.first) > settings.maxOpen + settings.calmWindow + settings.stepWindow) openStep = null
    }

    fun drainEvents(): List<Event> {
        val result = events.toList()
        events.clear()
        return result
    }

    /** Un saut net, encadré de deux périodes calmes, au milieu de la fenêtre qui se termine maintenant. */
    private fun detectStep(now: Date) {
        val half = settings.stepWindow / 2
        val center = now - settings.calmWindow - half
        val last = lastStepAt
        if (last != null && center.timeIntervalSince(last) < settings.calmWindow + settings.stepWindow) return
        val before = samples.filter { it.first >= center - half - settings.calmWindow && it.first <= center - half }.map { it.second }
        val after = samples.filter { it.first >= center + half && it.first <= now }.map { it.second }
        if (before.size < 3 || after.size < 3) return
        if (before.max() - before.min() > settings.calmSpread) return
        if (after.max() - after.min() > settings.calmSpread) return
        val size = median(after) - median(before)
        if (abs(size) < settings.minStep) return
        lastStepAt = center
        val open = openStep
        if (open != null) {
            val duration = center.timeIntervalSince(open.first)
            val ratio = abs(size) / abs(open.second)
            if (size * open.second < 0 && ratio >= 0.5 && ratio <= 2 && duration >= settings.minOpen && duration <= settings.maxOpen) {
                events.add(Event.Cycle(open.first, center))
                openStep = null
                return
            }
        }
        // Une nouvelle ouverture (ou un saut qui ne referme pas le précédent).
        openStep = center to size
        events.add(Event.Opened(center))
    }

    companion object {
        internal fun median(values: List<Double>): Double {
            val sorted = values.sorted()
            return sorted[sorted.size / 2]
        }
    }
}

/**
 * La station de la section `legIndex` où la rame était à quai vers `time`, d'après l'horaire : l'arrêt le plus proche
 * dans le temps, s'il l'est assez pour ne pas confondre avec ses voisins.
 */
fun Journey.stopIndex(dockedAt: Date, legIndex: Int): Int? {
    if (legIndex !in legs.indices) return null
    val stops = legs[legIndex].stops
    if (stops.size < 2) return null
    fun gap(k: Int): TimeInterval {
        val s = stops[k]
        if (dockedAt < s.arrival) return s.arrival.timeIntervalSince(dockedAt)
        if (dockedAt > s.departure) return dockedAt.timeIntervalSince(s.departure)
        return 0.0
    }
    val k = stops.indices.minByOrNull { gap(it) } ?: return null
    var limit = 150.0
    if (k > 0) limit = min(limit, 0.45 * stops[k].arrival.timeIntervalSince(stops[k - 1].departure))
    if (k + 1 < stops.size) limit = min(limit, 0.45 * stops[k + 1].arrival.timeIntervalSince(stops[k].departure))
    return if (gap(k) <= max(20.0, limit)) k else null
}

/** Les portes se sont ouvertes à `open` et refermées à `close` à la station `stopIndex` (baromètre). */
fun Journey.doorCycle(legIndex: Int, stopIndex: Int, open: Date, close: Date): Journey {
    if (legIndex !in legs.indices || stopIndex !in legs[legIndex].stops.indices) return this
    val last = legs[legIndex].stops.size - 1
    var copy = this
    if (stopIndex > 0) copy = copy.arrived(legIndex, stopIndex, open - 3.0)
    if (stopIndex < last) copy = copy.departed(legIndex, stopIndex, close + 3.0)
    return copy
}

/** Repère sûr de la rame dans une section : elle était à la station `stop` à `at`. */
data class RideAnchor(val legID: String, val stop: Int, val at: Date) {
    /** Le repère une fois noté la station `k` à `time` : il ne recule jamais dans la section. */
    fun noting(stop: Int, legID: String, at: Date): RideAnchor {
        if (legID != this.legID) return RideAnchor(legID, stop, at)
        if (stop < this.stop) return this
        return RideAnchor(legID, stop, if (stop == this.stop) minOf2(this.at, at) else at)
    }
}

/** Pourquoi ne pas croire un cycle de portes vu au baromètre (sortie de tunnel, rame qui croise). */
sealed class DoorCycleDoubt {
    /** La station est en arrière du repère sûr `stop`. */
    data class BehindAnchor(val stop: Int) : DoorCycleDoubt()
    /** À la station du repère, mais ouvertes bien après l'arrivée. */
    object LateAtAnchor : DoorCycleDoubt()
    /** Les capteurs sentaient la rame rouler pendant que les portes auraient été ouvertes. */
    object SensorsMoving : DoorCycleDoubt()
    /** Le GPS voyait la rame rouler pendant que les portes auraient été ouvertes. */
    object GpsMoving : DoorCycleDoubt()

    companion object {
        /** Au-delà, des portes ouvertes à la station du repère ne sont pas celles de l'arrivée. */
        const val lateOpening: TimeInterval = 30.0

        /** Nil : on croit le cycle `open` → `close` à la station `k` de la section `legID`. */
        fun check(
            open: Date, close: Date, stop: Int, legID: String, anchor: RideAnchor?,
            motion: List<TrainMotionEvent>, gpsMovingAt: Date?,
        ): DoorCycleDoubt? {
            if (anchor != null && anchor.legID == legID) {
                if (stop < anchor.stop) return BehindAnchor(anchor.stop)
                if (stop == anchor.stop && open > anchor.at + lateOpening) return LateAtAnchor
            }
            val moved = motion.any { event ->
                when (event.kind) {
                    TrainMotionEvent.Kind.moving -> event.at > open + 3.0 && event.at < close - 3.0
                    TrainMotionEvent.Kind.stopped -> event.gapStart == null && event.at > open + 5.0 && event.at < close
                }
            }
            if (moved) return SensorsMoving
            if (gpsMovingAt != null && gpsMovingAt > open && gpsMovingAt < close) return GpsMoving
            return null
        }
    }
}

/** Temps réel annoncé à la descente (`delta`) : premier arrêt à décaler, à partir de `from`. */
fun Leg.realtimeShiftStart(from: Int, delta: TimeInterval, now: Date): Int {
    var k = from
    if (delta >= 0) return k
    while (k >= 0 && k < stops.size - 1 && stops[k].arrival + delta < now + 60.0) k += 1
    return k
}
