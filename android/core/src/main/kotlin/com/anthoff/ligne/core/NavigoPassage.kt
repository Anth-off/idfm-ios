package com.anthoff.ligne.core

import kotlin.math.abs

/** Une notification de validation explicite peut tenir lieu de déclencheur. Son texte
 * est examiné en mémoire puis oublié. Une simple présence au quai ne suffit jamais. */
object NavigoSignals {
    private const val wallet = "com.google.android.apps.walletnfcrel"
    private val sources = setOf("com.applidium.vianavigo", "com.worldline.wallet", "com.wizway.nfcagent",
        "com.fabernovel.ratp", wallet)
    fun accepts(packageName: String) = packageName in sources

    private val negative = Regex("""\b(non|ne|pas|jamais|impossible|aucun|aucune|erreur|echec|refuse\w*|annul\w*|invalide\w*|expir\w*|solde insuffisant|achat|acheter|recharg\w*|paiement|suppression|comment|avant de|pensez|rappel|jusqu|valable|pour valider|tutoriel|prochaine|premiere validation|derniere validation|historique|test|exemple|rappel|failed|not|declined|denied|purchase|payment|unable|invalid|last validation|history)\b""")
    private val success = Regex("""\b(validation (reussie|acceptee|effectuee|confirmee|ok)|(?:titre(?: de transport)?|passe?|navigo|ticket|trajet) (?:a (?:bien )?ete |est (?:bien )?)?(?:valide|valide avec succes)|vous (?:avez|venez de) (?:bien )?(?:valide|valider) (?:votre|un) (?:titre|passe?|ticket|navigo)|(?:pass|ticket|navigo) (?:was )?(?:successfully )?validated|validation successful|tap (?:in |out )?successful)\b""")
    private val surface = Regex("""\b(bus|tram|tramway)\b""")
    private val exit = Regex("""\b(sortie|exit|tap out)\b""")

    enum class Kind { unknown, gate, surface, exit }

    fun detect(source: String, title: String, body: String, ageSeconds: Double): Kind? {
        if (!accepts(source) || ageSeconds !in -3.0..90.0 || '?' in title || '?' in body) return null
        val text = (title.take(240) + " " + body.take(600)).words().joinToString(" ")
        if (negative.containsMatchIn(text) || !success.containsMatchIn(text)) return null
        // « Titre valide » décrit la validité du titre, pas un événement.
        if (" valide" in text && " validé" !in (title + " " + body).lowercase() &&
            " validated" !in text && " avec succes" !in text && " ete valide" !in text) return null
        if (source == wallet && !Regex("""\b(navigo|ile de france mobilites|ratp)\b""").containsMatchIn(text)) return null
        val road = surface.containsMatchIn(text)
        val rail = Regex("""\b(metro|rer|train|portique|gare)\b""").containsMatchIn(text)
        return when {
            exit.containsMatchIn(text) && !road -> Kind.exit
            road && !rail -> Kind.surface
            rail && !road -> Kind.gate
            else -> Kind.unknown
        }
    }

    fun distinct(values: Collection<NavigoValidation>): List<NavigoValidation> {
        val result = mutableListOf<NavigoValidation>()
        for (next in values.sortedBy { it.date }) {
            val first = result.lastOrNull()
            if (first == null || next.date - first.date >= 5) result.add(next)
            else result[result.lastIndex] = first.copy(
                station = first.station ?: next.station, exit = first.exit ?: next.exit,
                lines = first.lines ?: next.lines, merchant = first.merchant ?: next.merchant,
                coordinate = first.coordinate ?: next.coordinate, accuracy = first.accuracy ?: next.accuracy,
                isExit = first.isExit == true || next.isExit == true, journey = first.journey ?: next.journey,
            )
        }
        return result
    }

    fun duplicate(existing: List<NavigoValidation>, date: Date): Boolean =
        existing.any { abs(it.date - date) < 5 }
}

/** À partir d'un passage confirmé seulement. Entrer dans la gare n'est pas monter
 * dans la rame. Dans un bus on valide à la montée, jamais à la descente. */
object NavigoPassage {
    enum class Action { boardBus, platform, exit }
    data class Match(val leg: Leg, val action: Action, val leave: Leg? = null) {
        val stop get() = if (action == Action.exit) leg.alightingStop else leg.boardingStop
        fun enrich(value: NavigoValidation): NavigoValidation = value.copy(
            station = value.station ?: stop?.name,
            merchant = value.merchant ?: if (leg.line?.mode?.sharesTheRoad == true) "Bus / tram" else null,
            lines = value.lines ?: leg.line?.let { listOf(it) },
            isExit = action == Action.exit,
        )
    }

    fun match(
        value: NavigoValidation, journey: Journey, progress: TripProgress, now: Date, speed: Double?,
        known: RidePasses, kind: NavigoSignals.Kind = NavigoSignals.Kind.unknown,
    ): Match? {
        val at = value.date
        if (now - at !in -5.0..300.0 || progress.phase == TripProgress.Phase.arrived) return null
        val path = Connection.next(journey, progress)
        val current = progress.leg?.takeIf { progress.phase == TripProgress.Phase.riding }
        val next = path?.target
        val road = value.looksLikeBus || kind == NavigoSignals.Kind.surface
        val leaving = value.isExit == true || kind == NavigoSignals.Kind.exit
        val gate = kind == NavigoSignals.Kind.gate
        val gps = value.coordinate?.takeIf { (value.accuracy ?: 1000.0) in 0.0..100.0 }

        fun near(stop: StopTime?): Boolean {
            if (stop == null) return false
            if (value.station != null && !StationName.same(value.station, stop.name)) return false
            val point = stop.coordinate
            return gps == null || point == null || gps.distance(point) <= 400 + (value.accuracy ?: 0.0)
        }

        fun exit(leg: Leg): Match? {
            if (road || leg.line?.mode?.staysInRailNetwork != true || leg.id in known.exits ||
                !near(leg.alightingStop) || at - leg.arrival !in -300.0..360.0) return null
            return Match(leg, Action.exit, current?.takeIf { it.id == leg.id })
        }

        fun enter(leg: Leg?, leave: Leg? = null, moving: Boolean = false): Match? {
            val mode = leg?.line?.mode ?: return null
            if (leaving || leg.id in known.entries || (road && !mode.sharesTheRoad) || (gate && mode.sharesTheRoad)) return null
            if (!moving && (!near(leg.boardingStop) || at - leg.departure !in -1800.0..600.0)) return null
            if (mode == TransitMode.bus && leg.departure - at > 900) return null
            return Match(leg, if (mode == TransitMode.bus) Action.boardBus else Action.platform, leave)
        }

        if (current != null) {
            val mode = current.line?.mode ?: return null
            val nearEnd = (progress.stopsRemaining ?: 99) <= 1 || current.arrival - at < 120
            if (mode.sharesTheRoad) {
                val leaves = Alighting.validationLeavesRide(current, next, gps, value.accuracy, speed, progress.stopsRemaining, at)
                if ((!nearEnd || !leaves) && !gate) return enter(current, moving = true)
                if (current.id !in known.entries && !gate && near(current.boardingStop) &&
                    abs(at - current.departure) < 180) return enter(current)
                return if (leaves && nearEnd) enter(next, current) else null
            }
            if (!leaving && !nearEnd && abs(at - current.departure) < 180) return enter(current)
            if (!nearEnd) return null
            if (!leaving && next != null && (road || (next.line?.mode?.staysInRailNetwork == true &&
                    StationName.same(current.alightingStop?.name.orEmpty(), next.boardingStop?.name.orEmpty())))) {
                return enter(next, current)
            }
            return exit(current)
        }

        val previous = path?.previous ?: progress.legIndex?.let { i -> journey.legs.take(i).lastOrNull { it.kind == Leg.Kind.transit } }
        if (previous != null && !road && (leaving || next == null ||
                (next.line?.mode?.sharesTheRoad == true && previous.line?.mode in setOf(TransitMode.rer, TransitMode.train)))) {
            exit(previous)?.let { return it }
        }
        return enter(next)
    }
}
