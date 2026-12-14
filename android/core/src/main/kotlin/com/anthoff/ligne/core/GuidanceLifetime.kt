package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.ceil

/** Combien de temps un guidage garde la localisation : jamais au-delà du trajet réellement suivi. */
object GuidanceLifetime {
    /** La localisation et les capteurs démarrent au plus tôt 20 minutes avant le départ. */
    const val sensorsLead: TimeInterval = 20 * 60.0
    /** Trains ratés d'affilée sans montée constatée : au troisième, le trajet n'est plus suivi. */
    const val maxMissedInARow = 3
    /** Hors d'une rame : une heure après l'arrivée attendue au dernier signe de suivi. */
    const val graceAfterArrival: TimeInterval = 60 * 60.0
    /** Et jamais plus de 3 heures après, même « dans une rame ». */
    const val hardLimitAfterArrival: TimeInterval = 3 * 60 * 60.0

    /** Faut-il déjà suivre la position (et les capteurs) pour ce départ ? */
    fun sensorsNeeded(now: Date, departure: Date): Boolean = departure.timeIntervalSince(now) <= sensorsLead

    enum class Verdict {
        keep,
        /** Trains ratés à répétition sans jamais monter : le voyageur ne suit pas ce trajet. */
        notFollowed,
        /** Bien après l'arrivée attendue. */
        expired,
    }

    fun verdict(now: Date, expectedArrival: Date, isRiding: Boolean, missedInARow: Int): Verdict {
        if (missedInARow >= maxMissedInARow) return Verdict.notFollowed
        val late = now.timeIntervalSince(expectedArrival)
        if (late > hardLimitAfterArrival || (!isRiding && late > graceAfterArrival)) return Verdict.expired
        return Verdict.keep
    }
}

/**
 * Une solution qui arrive plus tôt que le trajet suivi, pendant une longue attente : un autre bus ou une autre ligne,
 * souvent d'un arrêt voisin, qui va au même endroit.
 */
object EarlierOption {
    /** L'attente avant la prochaine ligne à prendre, à partir de laquelle on cherche mieux. */
    const val longWait: TimeInterval = 10 * 60.0
    /** Le gain minimal pour proposer de changer. */
    const val minGain: TimeInterval = 3 * 60.0

    /** La prochaine ligne à prendre et l'attente avant elle. `riding` : la section où l'on est. */
    fun nextWait(journey: Journey, now: Date, riding: Int?): Pair<Int, TimeInterval>? {
        val start = riding?.let { it + 1 } ?: 0
        if (start >= journey.legs.size) return null
        val index = journey.legs.indices.firstOrNull {
            it >= start && journey.legs[it].kind == Leg.Kind.transit && (riding != null || journey.legs[it].departure > now)
        } ?: return null
        val ready = journey.readyTime(index, now)
        return index to journey.legs[index].departure.timeIntervalSince(ready)
    }

    /** La meilleure des solutions trouvées : elle arrive nettement plus tôt, et sa première ligne n'est pas déjà partie. */
    fun pick(options: List<Journey>, current: Journey, from: Date): Journey? = options
        .filter { it.arrival <= current.arrival - minGain && it.transitLegs.isNotEmpty() }
        .filter { (it.transitLegs.firstOrNull()?.departure ?: it.departure) >= from - 30.0 }
        .minWithOrNull { a, b ->
            if (abs(a.arrival.timeIntervalSince(b.arrival)) >= 60) a.arrival.compareTo(b.arrival)
            else a.transitLegs.size.compareTo(b.transitLegs.size)
        }

    /** « Plus tôt : Bus 27 à 18:05 depuis Gare Routière, arrivée à 18:31 au lieu de 18:42 » */
    fun reason(option: Journey, current: Journey): String {
        val first = option.transitLegs.firstOrNull()
        val line = first?.line
            ?: return tr("Arrivée possible à %@ au lieu de %@", LigneFormat.time(option.arrival), LigneFormat.time(current.arrival))
        val stop = first.boardingStop?.let { LigneFormat.shortName(it.name) } ?: ""
        return tr(
            "Plus tôt : %@ à %@ depuis %@, arrivée à %@ au lieu de %@", line.displayName, LigneFormat.time(first.departure),
            stop, LigneFormat.time(option.arrival), LigneFormat.time(current.arrival),
        )
    }
}

/** Les versions de l'app : comparer deux numéros (« 1.10 » est plus récent que « 1.9 »), savoir quand montrer les nouveautés. */
object AppRelease {
    /** « 1.2.3 » → [1, 2, 3] ; une partie non numérique vaut 0 (« 1.2 beta » → [1, 2]). */
    fun components(version: String): List<Int> = version.trim()
        .split(".")
        .filter { it.isNotEmpty() }
        .map { part -> part.takeWhile { it.isDigit() }.toIntOrNull() ?: 0 }

    /** Vrai si `candidate` est plus récent que `installed` : 1.10 > 1.9, et 1.2 = 1.2.0. */
    fun isNewer(candidate: String, than: String): Boolean {
        val a = components(candidate)
        val b = components(than)
        for (i in 0 until maxOf(a.size, b.size)) {
            val x = a.getOrElse(i) { 0 }
            val y = b.getOrElse(i) { 0 }
            if (x != y) return x > y
        }
        return false
    }

    /** Les nouveautés se montrent une fois, après une mise à jour vers une version qui en a ; jamais à la première installation. */
    fun shouldShowWhatsNew(current: String, notesVersion: String, lastSeen: String?, welcomeSeen: Boolean): Boolean {
        if (!welcomeSeen) return false
        if (components(current) != components(notesVersion)) return false
        return lastSeen?.let { components(it) != components(notesVersion) } ?: true
    }
}
