package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

/** La situation décrite par le voyageur reste indépendante des prédictions de l'application. */
enum class Ground(val code: String) {
    waiting("quai"), stopped("a-quai"), moving("en-marche"), between("arret-voie"), off("descendu")
}

@Serializable
data class RecordingSetup(
    val car: String = "milieu", val spot: String = "portes", val phone: String = "main",
    val posture: String = "debout", val note: String = "",
) {
    fun json() = buildJsonObject {
        put("voiture", car)
        put("place", spot)
        put("telephone", phone)
        put("posture", posture)
        put("note", note.take(500))
    }
}

data class Calibration(val leg: Leg?, val index: Int, val ground: Ground, val setup: RecordingSetup) {
    val station get() = leg?.stops?.getOrNull(index)
    val next get() = if (index < 0) null else leg?.stops?.getOrNull(index + 1)

    /** Quand la desserte change, retrouver la gare notée par son identifiant et non son rang.
     * Si elle n'est plus desservie, laisser le voyageur choisir le prochain repère. */
    fun refreshed(journey: Journey): Calibration {
        val current = journey.transitLegs.firstOrNull { it.id == leg?.id }
        if (current == null) {
            return if (ground == Ground.waiting) copy(leg = journey.transitLegs.firstOrNull(), index = 0) else this
        }
        val id = station?.id
        return copy(leg = current, index = current.stops.indexOfFirst { it.id == id })
    }

    /** Toutes les lignes de l'itinéraire en vigueur restent accessibles si une montée n'a pas été notée. */
    fun stationChoices(journey: Journey): List<Leg> {
        val first = if (ground == Ground.off) following(journey) ?: leg else leg
        return journey.transitLegs.filter { it.stops.isNotEmpty() }.sortedByDescending { it.id == first?.id }
    }

    fun atStation(selected: Leg, stop: Int): Calibration {
        if (stop !in selected.stops.indices) return this
        val state = when {
            ground == Ground.moving || ground == Ground.between -> Ground.stopped
            ground == Ground.off && selected.id != leg?.id -> Ground.waiting
            else -> ground
        }
        return copy(leg = selected, index = stop, ground = state)
    }

    fun following(journey: Journey): Leg? {
        val legs = journey.transitLegs
        val current = legs.indexOfFirst { it.id == leg?.id }
        // Après un recalcul, la ligne quittée n'est plus dans le nouvel itinéraire.
        if (current < 0) return legs.firstOrNull()?.takeIf { ground == Ground.off && leg != null }
        return legs.getOrNull(current + 1)
    }

    /** Un arrêt sauté en bus devient le dernier arrêt passé sans annoncer un arrêt à quai. */
    fun step(code: String, journey: Journey, stationIndex: Int? = null): Calibration = when (code) {
        "montee" -> {
            val following = if (ground == Ground.off) following(journey) else null
            if (following == null) refreshed(journey).copy(ground = Ground.stopped)
            else copy(leg = following, index = 0, ground = Ground.stopped)
        }
        "depart", "repart-voie" -> copy(ground = Ground.moving)
        "quai", "passe", "gare" -> {
            val target = stationIndex ?: (index + 1)
            if (leg?.stops?.getOrNull(target) == null) this
            else copy(index = target, ground = when (code) {
                "passe" -> Ground.moving
                "quai" -> Ground.stopped
                else -> ground
            })
        }
        "arret-voie" -> copy(ground = Ground.between)
        "descente" -> copy(ground = Ground.off)
        else -> this
    }

    fun label(
        id: Int, code: String, journey: Journey, app: JsonObject?, reason: String? = null, undo: Int? = null,
    ) = buildJsonObject {
        put("i", id)
        put("k", code)
        put("verite", ground.code)
        station?.let { station ->
            put("gareVerite", station.id)
            if (code !in listOf("annule", "erreur", "place", "fin", "app-arrivee")) putJsonObject("gare") {
                put("id", station.id)
                put("nom", station.name)
                station.coordinate?.let { put("lat", it.latitude); put("lon", it.longitude) }
            }
        }
        leg?.line?.let { put("ligne", it.code); put("mode", it.mode.name) }
        journey.legs.indexOfFirst { it.id == leg?.id }.takeIf { it >= 0 }?.let { put("section", it) }
        if (app != null) put("app", app)
        if (code == "debut" || code == "place") put("setup", setup.json())
        if (reason != null) put("raison", reason)
        if (undo != null) put("annule", undo)
    }

    companion object {
        fun suggested(journey: Journey, p: TripProgress, now: Date, setup: RecordingSetup): Calibration {
            val riding = p.phase == TripProgress.Phase.riding
            val leg = if (riding) p.leg else p.nextTransitLeg ?: journey.transitLegs.firstOrNull()
            val index = if (riding) leg?.stops?.indexOfLast { it.arrival <= now }?.coerceAtLeast(0) ?: 0 else 0
            val ground = when {
                !riding -> Ground.waiting
                leg?.stops?.getOrNull(index)?.let { now in it.arrival..it.departure } == true -> Ground.stopped
                else -> Ground.moving
            }
            return Calibration(leg, index, ground, setup)
        }
    }
}

/** Le numéro annulé est celui du repère déjà écrit, même après un changement de tranche. */
data class CalibrationUndo(val before: Calibration, val label: Int, val at: Double) {
    fun available(now: Double) = now >= at && now - at < 15.0
}
