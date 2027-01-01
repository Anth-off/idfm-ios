package com.anthoff.ligne.core

import kotlinx.serialization.Serializable

/** Instantané local du guidage. Aucun lien de partage, enregistrement ou consentement n'est relancé. */
@Serializable
data class ActiveRide(
    val journey: Journey,
    val plannedArrival: Date,
    val boarded: Set<String>,
    val saved: Date,
    val past: List<Leg> = emptyList(),
    val entries: Map<String, Date> = emptyMap(),
    val exits: Map<String, Date> = emptyMap(),
) {
    fun resumable(at: Date): Boolean {
        if (at < saved - 60 || at - saved >= 6 * 3600 || journey.legs.isEmpty()) return false
        if (journey.arrival > at) return true
        return at - journey.arrival <= GuidanceLifetime.graceAfterArrival &&
            TripTracker.progress(journey, at, boarded = boarded).awaitingBoarding
    }
}

/** Un recalcul peut réutiliser les identifiants de section du trajet précédent. Ses montées
 * et ses validations doivent rester rattachées aux lignes déjà prises. */
fun Journey.separateRides(previous: Set<String>): Journey {
    if (legs.none { it.id in previous }) return this
    val occupied = previous.toMutableSet().apply { addAll(legs.map { it.id }) }
    return copy(legs = legs.map { leg ->
        if (leg.id !in previous) leg else {
            var id = leg.id
            do { id += "-suite" } while (!occupied.add(id))
            leg.copy(id = id)
        }
    })
}

/** Après l'annonce d'arrivée, seul un enregistrement encore ouvert permet de reprendre la dernière ligne. */
fun Journey.correctionSection(progress: TripProgress, recording: Boolean): Int? {
    if (progress.phase == TripProgress.Phase.riding) return progress.legIndex
    if (!recording || progress.phase != TripProgress.Phase.arrived) return null
    val last = legs.indexOfLast { it.kind == Leg.Kind.transit }
    return last.takeIf { it >= 0 && legs[it].stops.size >= 3 }
}

/** Recalage explicite sur un arrêt intermédiaire ou sur la descente. */
fun Journey.confirmedStation(legIndex: Int, stop: Int, at: Date): Journey {
    val leg = legs.getOrNull(legIndex) ?: return this
    if (leg.kind != Leg.Kind.transit || stop !in leg.stops.indices) return this
    if (stop == leg.stops.lastIndex) return alightedManually(legIndex, at)
    return arrived(legIndex, stop, at).departed(legIndex, stop, at + 15)
}

/** Ne propose un détour en cours de trajet qu'à partir de la prochaine station atteignable. */
data class RideAlternative(val journey: Journey, val reason: String, val legId: String?, val station: String?) {
    fun valid(progress: TripProgress, now: Date): Boolean {
        if (progress.phase == TripProgress.Phase.arrived || journey.arrival <= now) return false
        if (station == null) return progress.phase != TripProgress.Phase.riding &&
            (journey.transitLegs.firstOrNull()?.departure ?: journey.departure) >= now - 60
        return progress.leg?.id == legId && progress.nextStop?.id == station
    }
}
