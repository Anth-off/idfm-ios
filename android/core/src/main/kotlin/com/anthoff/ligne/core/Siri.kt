package com.anthoff.ligne.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.time.OffsetDateTime
import kotlin.math.abs

// API « Prochains passages » de PRIM (SIRI Lite, stop-monitoring). Elle complète Navitia avec la voie annoncée et le
// code de mission des trains. Siri › ServiceDelivery › StopMonitoringDelivery[] › MonitoredStopVisit[].

/** Texte SIRI : `{"value": "…"}`, `[{"value": "…"}]` ou simple chaîne selon les champs. */
internal fun siriText(element: JsonElement?): String? = when (element) {
    is JsonObject -> (element["value"] as? JsonPrimitive)?.takeIf { it.isString }?.content
    is JsonArray -> element.firstNotNullOfOrNull { siriText(it as? JsonObject) }
    is JsonPrimitive -> if (element.isString) element.content else null
    else -> null
}

internal class SiriCall(o: JsonObject) {
    val aimedDepartureTime = siriText(o["AimedDepartureTime"])
    val expectedDepartureTime = siriText(o["ExpectedDepartureTime"])
    val aimedArrivalTime = siriText(o["AimedArrivalTime"])
    val expectedArrivalTime = siriText(o["ExpectedArrivalTime"])
    val departurePlatformName = siriText(o["DeparturePlatformName"])
    val arrivalPlatformName = siriText(o["ArrivalPlatformName"])
    val destinationDisplay = siriText(o["DestinationDisplay"])
}

internal class SiriJourney(o: JsonObject) {
    val lineRef = siriText(o["LineRef"])
    val destinationName = siriText(o["DestinationName"])
    val directionName = siriText(o["DirectionName"])
    val journeyNote = siriText(o["JourneyNote"])
    val vehicleJourneyName = siriText(o["VehicleJourneyName"])
    val trainNumbers: List<String> =
        ((o["TrainNumbers"] as? JsonObject)?.get("TrainNumberRef") as? JsonArray)?.mapNotNull { siriText(it) } ?: emptyList()
    val monitoredCall = (o["MonitoredCall"] as? JsonObject)?.let(::SiriCall)

    /** Le numéro de la rame, écrit comme le Calculateur (`trip_short_name`) : « NEGE44 », « 155816-155817 ». */
    val tripName: String?
        get() {
            vehicleJourneyName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
            val numbers = trainNumbers.filter { it.isNotEmpty() }
            return if (numbers.isEmpty()) null else numbers.joinToString("-")
        }
}

internal class SiriVisit(o: JsonObject) {
    val monitoringRef = siriText(o["MonitoringRef"])
    val monitoredVehicleJourney = (o["MonitoredVehicleJourney"] as? JsonObject)?.let(::SiriJourney)
}

/** L'enveloppe SIRI telle que lue (arbre JSON). */
class SiriEnvelope(val root: JsonElement)

object Siri {
    /**
     * "stop_point:IDFM:473924" → "STIF:StopPoint:Q:473924:" (quai) ; les gares RER et trains, que le Calculateur
     * désigne par leur zone d'arrêt : "stop_point:IDFM:monomodalStopPlace:45739" → "STIF:StopArea:SP:45739:".
     */
    fun monitoringRef(stopPointID: String): String? {
        val parts = stopPointID.split(":").filter { it.isNotEmpty() }
        if (parts.size < 3 || parts[0] != "stop_point" || parts[1] != "IDFM") return null
        val number = parts.last()
        if (number.isEmpty() || !number.all { it.isDigit() }) return null
        if (parts.size == 3) return "STIF:StopPoint:Q:$number:"
        if (parts.size == 4 && parts[2] == "monomodalStopPlace") return "STIF:StopArea:SP:$number:"
        return null
    }

    /** "line:IDFM:C01742" → "STIF:Line::C01742:" (pour que le relais ne renvoie que cette ligne). */
    fun lineRef(lineID: String?): String? {
        val match = lineID?.let { Regex("C[0-9]{5}$").find(it) } ?: return null
        return "STIF:Line::${match.value}:"
    }

    /** "STIF:StopPoint:Q:473924:" → "stop_point:IDFM:473924" */
    fun stopPointID(ref: String?): String? {
        val match = ref?.let { Regex("StopPoint:Q:[0-9]+").find(it) } ?: return null
        return "stop_point:IDFM:${match.value.split(":").last()}"
    }

    /**
     * La destination à afficher et une variante pour reconnaître la direction. Les exploitants n'écrivent pas pareil :
     * la plus longue des deux premières est la plus lisible.
     */
    internal fun destinations(journey: SiriJourney, call: SiriCall?): Pair<String, String?> {
        val generic = setOf("aller", "retour", "a", "r")
        val candidates = listOf(journey.destinationName, call?.destinationDisplay, journey.directionName)
            .mapNotNull { it?.trim() }
            .filter { it.isNotEmpty() && !generic.contains(it.lowercase()) }
        val main = candidates.take(2).maxByOrNull { it.length } ?: candidates.firstOrNull() ?: return "" to null
        return main to candidates.firstOrNull { it != main }
    }

    /**
     * Passages d'une ligne à un quai, pour suivre une rame (métro, tram, navettes). Les lignes RATP n'y donnent que
     * l'heure estimée, sans l'heure prévue : la rame se reconnaît à son heure et à sa direction.
     */
    fun passages(envelope: SiriEnvelope, line: LineInfo, arrivals: Boolean): List<Departure> =
        visits(envelope).mapNotNull { visit ->
            val journey = visit.monitoredVehicleJourney ?: return@mapNotNull null
            val call = journey.monitoredCall ?: return@mapNotNull null
            val id = lineID(journey.lineRef) ?: return@mapNotNull null
            if (id != line.id) return@mapNotNull null
            val expected = if (arrivals) date(call.expectedArrivalTime) ?: date(call.expectedDepartureTime)
            else date(call.expectedDepartureTime) ?: date(call.expectedArrivalTime)
            val aimed = if (arrivals) date(call.aimedArrivalTime) ?: date(call.aimedDepartureTime)
            else date(call.aimedDepartureTime) ?: date(call.aimedArrivalTime)
            val time = expected ?: aimed ?: return@mapNotNull null
            val (main, other) = destinations(journey, call)
            val info = line.copy(direction = main.ifEmpty { line.direction }, headsign = other)
            val note = journey.journeyNote
            val platform = (if (arrivals) call.arrivalPlatformName ?: call.departurePlatformName
            else call.departurePlatformName ?: call.arrivalPlatformName)?.trim()
            Departure(
                time = time,
                baseTime = aimed,
                direction = info.direction,
                line = info,
                stopPointID = stopPointID(visit.monitoringRef),
                isRealtime = expected != null,
                platform = platform?.takeUnless { listOf("", "-", "unknown").contains(it.lowercase()) },
                mission = note?.takeIf { Regex("^[A-Z]{4}$").matches(it) },
                tripName = journey.tripName,
            )
        }.sortedBy { it.time.seconds }

    internal fun visits(envelope: SiriEnvelope): List<SiriVisit> {
        val siri = (envelope.root as? JsonObject)?.get("Siri") as? JsonObject ?: return emptyList()
        val delivery = siri["ServiceDelivery"] as? JsonObject ?: return emptyList()
        val monitoring = delivery["StopMonitoringDelivery"] as? JsonArray ?: return emptyList()
        return monitoring.flatMap { d ->
            ((d as? JsonObject)?.get("MonitoredStopVisit") as? JsonArray)?.mapNotNull { (it as? JsonObject)?.let(::SiriVisit) }
                ?: emptyList()
        }
    }

    /** "STIF:Line::C01742:" → "line:IDFM:C01742" */
    fun lineID(ref: String?): String? {
        val match = ref?.let { Regex("C[0-9]{5}").find(it) } ?: return null
        return "line:IDFM:${match.value}"
    }

    fun date(value: String?): Date? {
        if (value == null) return null
        return try {
            Date.of(OffsetDateTime.parse(value).toInstant())
        } catch (_: Exception) {
            null
        }
    }

    fun departures(envelope: SiriEnvelope): List<Departure> = visits(envelope).mapNotNull { visit ->
        val journey = visit.monitoredVehicleJourney ?: return@mapNotNull null
        val call = journey.monitoredCall ?: return@mapNotNull null
        val time = date(call.expectedDepartureTime) ?: date(call.aimedDepartureTime)
            ?: date(call.expectedArrivalTime) ?: date(call.aimedArrivalTime) ?: return@mapNotNull null
        val direction = destinations(journey, call).first
        val note = journey.journeyNote ?: journey.vehicleJourneyName
        val mission = note?.takeIf { Regex("^[A-Z]{4}$").matches(it) }
        val platform = (call.departurePlatformName ?: call.arrivalPlatformName)?.trim()
        Departure(
            time = time,
            baseTime = date(call.aimedDepartureTime) ?: date(call.aimedArrivalTime),
            direction = direction,
            line = LineInfo(
                id = lineID(journey.lineRef), code = "", mode = TransitMode.other, modeName = "",
                colorHex = "8A93A3", textColorHex = "FFFFFF", direction = direction,
            ),
            stopPointID = null,
            isRealtime = call.expectedDepartureTime != null || call.expectedArrivalTime != null,
            platform = if (platform != null && platform.isNotEmpty() && platform != "-") platform else null,
            mission = mission,
        )
    }
}

// Quai à rejoindre

data class BoardingInfo(
    val direction: String,
    val mission: String? = null,
    val platform: String? = null,
    val mode: TransitMode = TransitMode.other,
    /** Le repère de l'arrêt dans une gare routière (« C4 »), tiré de son nom. */
    val stopCode: String? = null,
) {
    /** « Voie 2 » quand elle est connue, sinon « Quai direction Pont de Sèvres ». */
    val title: String get() = platform?.let { tr("Voie %@", it) } ?: tr("%@ direction %@", stopLabel, direction)

    /** Sans voie connue : « Arrêt C4 », « Arrêt », « Quai ». */
    val stopLabel: String get() = mode.stopLabel(stopCode)

    val detail: String?
        get() {
            val parts = ArrayList<String>()
            if (platform != null) parts.add(tr("direction %@", direction))
            if (mission != null) parts.add(tr("mission %@", mission))
            return if (parts.isEmpty()) null else parts.joinToString(" · ")
        }

    companion object {
        /** La voie n'est retenue que si elle correspond au train prévu (± 90 s sur l'horaire théorique). */
        fun make(leg: Leg, realtime: List<Departure>): BoardingInfo? {
            val line = leg.line ?: return null
            var mission: String? = null
            val headsign = line.headsign
            if ((line.mode == TransitMode.rer || line.mode == TransitMode.train) && headsign != null &&
                Regex("^[A-Z]{4}$").matches(headsign)
            ) mission = headsign
            var platform: String? = null
            // La voie de notre train, jamais celle du train d'en face à la même heure.
            val ours = Realtime.passage(leg, 0, false, realtime.filter { it.platform != null })
            if (ours != null) {
                platform = ours.platform
                mission = mission ?: ours.mission
            }
            return BoardingInfo(
                direction = line.shortDirection, mission = mission, platform = platform, mode = line.mode,
                stopCode = leg.boardingStop?.let { LigneFormat.stopCode(it.name) },
            )
        }

        fun gap(departure: Departure, reference: Date): TimeInterval =
            abs((departure.baseTime ?: departure.time).timeIntervalSince(reference))
    }
}

object Platforms {
    /** Ajoute aux passages Navitia la voie et la mission trouvées dans SIRI pour le même train. */
    fun enrich(departures: List<Departure>, hints: List<Departure>): List<Departure> = departures.map { departure ->
        val reference = departure.baseTime ?: departure.time
        val candidates = hints.filter { hint ->
            (hint.platform != null || hint.mission != null) &&
                (hint.line.id == null || departure.line.id == null || hint.line.id == departure.line.id)
        }
        // Même sens de préférence (à un arrêt partagé, le train d'en face passe souvent à la même heure).
        val sameWay = candidates.filter { sameDirection(it, departure) }
        val pool = sameWay.ifEmpty { candidates }
        val best = pool.minByOrNull { BoardingInfo.gap(it, reference) }
        if (best == null || BoardingInfo.gap(best, reference) > (if (sameWay.isEmpty()) 30 else 90)) {
            departure
        } else {
            departure.copy(platform = departure.platform ?: best.platform, mission = departure.mission ?: best.mission)
        }
    }

    fun sameDirection(a: Departure, b: Departure): Boolean {
        val x = Realtime.fold(a.direction)
        val y = Realtime.fold(b.direction)
        if (x.isEmpty() || y.isEmpty()) return false
        return x == y || x.contains(y) || y.contains(x)
    }
}
