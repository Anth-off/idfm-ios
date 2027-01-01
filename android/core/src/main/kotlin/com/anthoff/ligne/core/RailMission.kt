package com.anthoff.ligne.core

import kotlin.math.abs

/** Deux trains de la même ligne peuvent partager le quai et avoir des dessertes différentes. */
object RailMission {
    fun supported(leg: Leg): Boolean = (leg.line?.mode == TransitMode.rer || leg.line?.mode == TransitMode.train) &&
        leg.stops.size >= 2 && leg.boardingStop?.id != leg.alightingStop?.id

    fun code(leg: Leg): String? = leg.line?.headsign?.trim()?.takeIf {
        supported(leg) && it.length == 4 && it.all { c -> c in 'A'..'Z' }
    }

    /** Même quai de départ et de descente. Ne pas importer de marche ni de correspondance d'un autre trajet. */
    fun compatible(leg: Leg, candidate: Leg): Boolean {
        val line = leg.line ?: return false
        val other = candidate.line ?: return false
        if (!supported(leg) || !supported(candidate) || line.mode != other.mode ||
            leg.kind != Leg.Kind.transit || candidate.kind != Leg.Kind.transit ||
            candidate.departure >= candidate.arrival || candidate.vehicleJourneyID.isNullOrBlank()
        ) return false
        if (line.id != null && other.id != null) {
            if (line.id != other.id) return false
        } else if (line.code.isBlank() || !line.code.equals(other.code, ignoreCase = true)) return false
        return candidate.boardingStop?.id == leg.boardingStop?.id &&
            candidate.alightingStop?.id == leg.alightingStop?.id &&
            candidate.stops.zipWithNext().all { (a, b) -> a.departure <= b.arrival }
    }

    fun options(leg: Leg, results: List<Journey>): List<Leg> = results.mapNotNull { it.transitLegs.singleOrNull() }
        .filter { compatible(leg, it) }.distinctBy { it.vehicleJourneyID }.sortedBy { it.departure }

    /** Seul un départ observé nettement décalé peut corriger automatiquement le train prévu.
     * En cas de doute entre deux trains proches, laisser le choix au voyageur. */
    fun match(planned: Leg, observed: Date, candidates: List<Leg>): Leg? {
        val difference = abs(observed - planned.departure)
        if (difference < 150) return null
        val sorted = candidates.filter { compatible(planned, it) }
            .distinctBy { it.vehicleJourneyID }.sortedBy { abs(it.departure - observed) }
        val closest = sorted.firstOrNull() ?: return null
        val gap = abs(closest.departure - observed)
        if (!closest.isRealtime || gap > 100 || difference - gap < 120 ||
            closest.vehicleJourneyID == planned.vehicleJourneyID ||
            sorted.getOrNull(1)?.let { abs(it.departure - observed) - gap < 60 } == true
        ) return null
        return closest
    }

    /** Garder l'identité locale de l'étape pour les validations et l'historique, changer la course
     * entière pour la carte, les annonces, le compteur et les rafraîchissements temps réel. */
    fun replace(route: Journey, index: Int, candidate: Leg): Journey? {
        val old = route.legs.getOrNull(index) ?: return null
        if (!compatible(old, candidate)) return null
        val section = candidate.copy(id = old.id, from = old.from, to = old.to, access = old.access)
        val changed = route.withLeg(index) { section }.pullEarlierLegs(index, section.departure)
        val (relayed, next) = changed.relayConnection(index)
        if (next < route.legs.size && relayed.legs[next - 1].arrival > relayed.legs[next].departure) return null
        val arrival = if (next < route.legs.size) route.arrival else relayed.legs.last().arrival
        return relayed.copy(departure = minOf(route.departure, relayed.legs.first().departure), arrival = arrival)
    }
}
