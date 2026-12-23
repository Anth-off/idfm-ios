package com.anthoff.ligne.core

import kotlinx.coroutines.delay

/**
 * Service hors ligne : un vrai itinéraire PRIM enregistré (Oberkampf → La Défense), recalé sur l'heure actuelle. Sert
 * quand aucun relais n'est configuré, et pour les aperçus.
 */
class DemoService(
    private val now: () -> Date = { Date.now() },
    /** Le message de la ligne perturbée (le RER A). */
    private val disruption: String = "Exemple de message : ralentissements entre Nation et Auber.",
) : TransitService {
    override val isDemo: Boolean get() = true

    private val recorded: List<Journey> by lazy { loadRecordedJourneys() }

    override suspend fun places(matching: String, near: Coordinate?): List<Place> {
        val needle = matching.folded()
        if (needle.length < 2) return emptyList()
        return catalog.filter { it.name.folded().contains(needle) || it.label.folded().contains(needle) }
    }

    /** Renvoie toujours les itinéraires enregistrés, décalés pour partir dans 2 minutes. */
    override suspend fun journeys(request: JourneyRequest): List<Journey> {
        val first = recorded.firstOrNull() ?: throw TransitError.NoSolution
        val start = (request.date ?: now()) + 120.0
        val offset = start.timeIntervalSince(first.departure)
        delay(400)
        return recorded.filter { it.isWorthShowing }.map { it.shifted(offset) }
    }

    /** Passages fictifs toutes les 4 minutes sur la ligne demandée. */
    override suspend fun departures(stopPointID: String, lineID: String?, count: Int): List<Departure> {
        val legs = recorded.flatMap { it.transitLegs }
        val leg = legs.firstOrNull { it.boardingStop?.id == stopPointID } ?: legs.firstOrNull { it.line?.id == lineID }
        val line = leg?.line ?: return emptyList()
        val base = now() + 90.0
        val branches = if (line.mode == TransitMode.rer) listOf("Saint-Germain-en-Laye", "Cergy-le-Haut", "Poissy") else listOf(line.shortDirection)
        return (0 until count).map { i ->
            Departure(
                time = base + i * 240.0,
                baseTime = null,
                direction = branches[i % branches.size],
                line = line,
                stopPointID = stopPointID,
                isRealtime = i < 2,
            )
        }
    }

    /** En démo, pas de retard simulé : la rame arrive à l'heure prévue. */
    override suspend fun arrivals(stopPointID: String, lineID: String, count: Int): List<Departure> = emptyList()

    /** En démo, aucune voie n'est inventée : l'app affiche « Quai direction … ». */
    override suspend fun platformHints(stopPointID: String): List<Departure> = emptyList()

    override suspend fun lineStatuses(): List<LineStatus> {
        val metro = listOf(
            Triple("1", "FFBE00", "000000"), Triple("2", "0055C8", "FFFFFF"), Triple("3", "6E6E00", "FFFFFF"), Triple("3B", "82C8E6", "000000"),
            Triple("4", "A0006E", "FFFFFF"), Triple("5", "FF5A00", "000000"), Triple("6", "82DC73", "000000"), Triple("7", "FF82B4", "000000"),
            Triple("7B", "82DC73", "000000"), Triple("8", "D282BE", "000000"), Triple("9", "D2D200", "000000"), Triple("10", "DC9600", "000000"),
            Triple("11", "6E491E", "FFFFFF"), Triple("12", "00643C", "FFFFFF"), Triple("13", "82C8E6", "000000"), Triple("14", "640082", "FFFFFF"),
        )
        val rer = listOf(
            Triple("A", "FF1400", "FFFFFF"), Triple("B", "3C91DC", "FFFFFF"), Triple("C", "FFBE00", "000000"),
            Triple("D", "00643C", "FFFFFF"), Triple("E", "A0006E", "FFFFFF"),
        )
        fun status(item: Triple<String, String, String>, mode: TransitMode): LineStatus {
            val info = LineInfo(null, item.first, mode, if (mode == TransitMode.metro) "Métro" else "RER", item.second, item.third, "")
            if (mode == TransitMode.rer && item.first == "A") return LineStatus(info, TrafficLevel.disrupted, listOf(disruption))
            return LineStatus(info, TrafficLevel.normal, emptyList())
        }
        return metro.map { status(it, TransitMode.metro) } + rer.map { status(it, TransitMode.rer) }
    }

    companion object {
        val oberkampf = Place(
            "stop_area:IDFM:71803", "Oberkampf", "Oberkampf (Paris)", Place.Kind.stopArea, Coordinate(48.864228, 2.369553),
        )

        val laDefense = Place(
            "2.238400;48.892400", "La Défense · Grande Arche", "14 Place Carpeaux (Puteaux)", Place.Kind.address, Coordinate(48.8924, 2.2384),
        )

        val suggestions: List<Place> get() = catalog.take(3)

        internal val catalog: List<Place> = listOf(
            oberkampf,
            laDefense,
            Place("2.347000;48.858000", "Châtelet", "Châtelet (Paris)", Place.Kind.stopArea, Coordinate(48.858, 2.347)),
            Place("2.374400;48.844300", "Gare de Lyon", "Gare de Lyon (Paris)", Place.Kind.stopArea, Coordinate(48.8443, 2.3744)),
            Place("2.363600;48.867400", "République", "République (Paris)", Place.Kind.stopArea, Coordinate(48.8674, 2.3636)),
            Place("2.368718;48.863135", "12 Rue Oberkampf", "12 Rue Oberkampf (Paris)", Place.Kind.address, Coordinate(48.863135, 2.368718)),
        )

        internal fun loadRecordedJourneys(): List<Journey> {
            val text = DemoService::class.java.getResourceAsStream("/demo-journeys.json")?.use { it.readBytes().decodeToString() }
                ?: return emptyList()
            return try { decodeJourneys(text) } catch (_: Exception) { emptyList() }
        }

        fun decodeJourneys(text: String): List<Journey> {
            val response = NavitiaJson.decodeFromString(NJourneysResponse.serializer(), text)
            return (response.journeys ?: emptyList()).mapIndexedNotNull { index, journey -> NavitiaMapper.journey(journey, index) }
        }
    }
}
