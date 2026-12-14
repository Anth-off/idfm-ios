package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNamingStrategy

// Structures brutes renvoyées par l'API Navitia de PRIM, décodées en snake_case (`stop_date_times` → `stopDateTimes`).
// Tous les champs facultatifs le restent : Navitia omet souvent des clés selon le type d'objet.

val NavitiaJson = Json {
    ignoreUnknownKeys = true
    namingStrategy = JsonNamingStrategy.SnakeCase
    isLenient = true
    coerceInputValues = true
    explicitNulls = false
}

@Serializable
data class NCoord(val lat: String, val lon: String) {
    val coordinate: Coordinate?
        get() {
            val la = lat.toDoubleOrNull() ?: return null
            val lo = lon.toDoubleOrNull() ?: return null
            if (la == 0.0 && lo == 0.0) return null
            return Coordinate(la, lo)
        }
}

@Serializable data class NLink(val id: String? = null, val type: String? = null, val rel: String? = null)

@Serializable data class NStopArea(val id: String, val name: String, val label: String? = null, val coord: NCoord? = null)

@Serializable
data class NStopPoint(
    val id: String,
    val name: String,
    val label: String? = null,
    val coord: NCoord? = null,
    val stopArea: NStopArea? = null,
)

@Serializable data class NNamedObject(val id: String, val name: String, val label: String? = null, val coord: NCoord? = null)

@Serializable
data class NPlace(
    val id: String,
    val name: String,
    val embeddedType: String? = null,
    val stopArea: NStopArea? = null,
    val stopPoint: NStopPoint? = null,
    val address: NNamedObject? = null,
    val poi: NNamedObject? = null,
    val administrativeRegion: NNamedObject? = null,
)

@Serializable data class NPlacesResponse(val places: List<NPlace>? = null)

@Serializable
data class NDisplayInformations(
    val commercialMode: String? = null,
    val physicalMode: String? = null,
    val code: String? = null,
    val label: String? = null,
    val color: String? = null,
    val textColor: String? = null,
    val direction: String? = null,
    val headsign: String? = null,
    val network: String? = null,
    val name: String? = null,
    val tripShortName: String? = null,
)

@Serializable
data class NStopDateTime(
    val arrivalDateTime: String? = null,
    val departureDateTime: String? = null,
    val baseArrivalDateTime: String? = null,
    val baseDepartureDateTime: String? = null,
    val stopPoint: NStopPoint,
)

@Serializable data class NGeoJSON(val type: String? = null, val coordinates: List<List<Double>>? = null)

@Serializable
data class NPathItem(val name: String? = null, val instruction: String? = null, val duration: Int? = null, val length: Int? = null)

@Serializable
data class NSection(
    val id: String? = null,
    val type: String,
    val mode: String? = null,
    val duration: Int? = null,
    val departureDateTime: String? = null,
    val arrivalDateTime: String? = null,
    val from: NPlace? = null,
    val to: NPlace? = null,
    val displayInformations: NDisplayInformations? = null,
    val stopDateTimes: List<NStopDateTime>? = null,
    val geojson: NGeoJSON? = null,
    val path: List<NPathItem>? = null,
    val dataFreshness: String? = null,
    val transferType: String? = null,
    val links: List<NLink>? = null,
    /** Marche : l'entrée ou la sortie de gare empruntée (nom, numéro, longueur du cheminement). */
    val vias: List<NVia>? = null,
)

@Serializable
data class NVia(
    val name: String? = null,
    val length: Int? = null,
    val traversalTime: Int? = null,
    val isEntrance: Boolean? = null,
    val isExit: Boolean? = null,
    val accessPoint: NAccessPoint? = null,
)

@Serializable
data class NAccessPoint(val id: String? = null, val name: String? = null, val accessPointCode: String? = null, val coord: NCoord? = null)

@Serializable data class NDurations(val walking: Int? = null)

@Serializable data class NCost(val currency: String? = null, val value: String? = null)

@Serializable data class NFare(val found: Boolean? = null, val total: NCost? = null)

@Serializable
data class NJourney(
    val duration: Int? = null,
    val nbTransfers: Int? = null,
    val departureDateTime: String,
    val arrivalDateTime: String,
    val type: String? = null,
    val status: String? = null,
    val durations: NDurations? = null,
    val fare: NFare? = null,
    val sections: List<NSection> = emptyList(),
)

@Serializable data class NError(val id: String? = null, val message: String? = null)

@Serializable data class NJourneysResponse(val journeys: List<NJourney>? = null, val error: NError? = null)

@Serializable
data class NDepartureStopDateTime(
    val departureDateTime: String,
    val baseDepartureDateTime: String? = null,
    val dataFreshness: String? = null,
)

@Serializable data class NLineRef(val id: String, val code: String? = null)

@Serializable data class NRoute(val id: String? = null, val line: NLineRef? = null)

@Serializable
data class NDeparture(
    val stopDateTime: NDepartureStopDateTime,
    val displayInformations: NDisplayInformations,
    val route: NRoute? = null,
    val stopPoint: NStopPoint? = null,
    val links: List<NLink>? = null,
)

@Serializable
data class NArrivalStopDateTime(
    val arrivalDateTime: String? = null,
    val baseArrivalDateTime: String? = null,
    val departureDateTime: String? = null,
    val baseDepartureDateTime: String? = null,
    val dataFreshness: String? = null,
)

@Serializable
data class NArrival(
    val stopDateTime: NArrivalStopDateTime,
    val displayInformations: NDisplayInformations,
    val route: NRoute? = null,
    val stopPoint: NStopPoint? = null,
    val links: List<NLink>? = null,
)

@Serializable data class NArrivalsResponse(val arrivals: List<NArrival>? = null, val error: NError? = null)

@Serializable data class NDeparturesResponse(val departures: List<NDeparture>? = null, val error: NError? = null)

@Serializable data class NSeverity(val name: String? = null, val effect: String? = null, val priority: Int? = null)

@Serializable data class NChannel(val name: String? = null, val contentType: String? = null)

@Serializable data class NMessage(val text: String, val channel: NChannel? = null)

@Serializable
data class NDisruption(val id: String, val status: String? = null, val severity: NSeverity? = null, val messages: List<NMessage>? = null)

@Serializable data class NCommercialMode(val id: String? = null, val name: String? = null)

@Serializable
data class NLine(
    val id: String,
    val code: String? = null,
    val name: String? = null,
    val color: String? = null,
    val textColor: String? = null,
    val commercialMode: NCommercialMode? = null,
    val links: List<NLink>? = null,
)

@Serializable
data class NLinesResponse(val lines: List<NLine>? = null, val disruptions: List<NDisruption>? = null, val error: NError? = null)
