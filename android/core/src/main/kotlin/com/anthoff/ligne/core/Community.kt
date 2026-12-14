package com.anthoff.ligne.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZonedDateTime

/** Lecture des réponses du serveur des comptes (dates ISO 8601, à la milliseconde ou non). */
object ServerCoding {
    fun parseDate(text: String): Date? =
        runCatching { Date.of(OffsetDateTime.parse(text).toInstant()) }.getOrNull()
            ?: runCatching { Date.of(Instant.parse(text)) }.getOrNull()

    /** Une date au format attendu par le serveur (« 2026-12-13T08:30:00.000Z »). */
    fun format(date: Date): String = Instant.ofEpochMilli(date.epochMillis).toString()
}

/** Un signalement des voyageurs : un retard, un train supprimé ou un trafic interrompu sur une ligne. */
data class CommunityReport(
    val key: String,
    val line: LineInfo?,
    val direction: String?,
    val kind: Kind,
    val minutes: Int?,
    val stops: List<String>,
    /** Voyageurs qui l'ont signalé ou confirmé. */
    val count: Int,
    val confirmed: Boolean,
    val firstAt: Date,
    val lastAt: Date,
    /** Signalé par moi. */
    val mine: Boolean = false,
    /** « confirm » ou « deny » si j'ai donné mon avis. */
    val myVote: String? = null,
) {
    val id: String get() = key

    enum class Kind {
        delay, cancelled, interrupted;

        val title: String
            get() = when (this) {
                delay -> tr("Retard")
                cancelled -> tr("Supprimé")
                interrupted -> tr("Interrompu")
            }

        val symbol: String
            get() = when (this) {
                delay -> "clock.badge.exclamationmark"
                cancelled -> "xmark.circle"
                interrupted -> "exclamationmark.octagon"
            }

        /** « un retard », « un train supprimé »… */
        fun phrase(mode: TransitMode?, minutes: Int? = null): String = when (this) {
            delay -> minutes?.let { tr("un retard (~%@ min)", it) } ?: tr("un retard")
            cancelled -> when (mode) {
                TransitMode.bus -> tr("un bus supprimé")
                TransitMode.tram -> tr("un tram supprimé")
                else -> tr("un train supprimé")
            }
            interrupted -> tr("un trafic interrompu")
        }
    }

    /** « 3 voyageurs signalent un retard (~10 min) » */
    val summary: String
        get() {
            val who = if (count >= 2) tr("%@ voyageurs signalent", count) else tr("Un voyageur signale")
            return "$who ${kind.phrase(line?.mode, minutes)}"
        }

    /** Concerne-t-il cette ligne (et ce sens, s'il est connu des deux côtés) ? */
    fun concerns(other: LineInfo, otherDirection: String? = null): Boolean {
        val line = line ?: return false
        val a = line.id
        val b = other.id
        val sameLine = if (a != null && b != null) a == b else line.mode == other.mode && line.code.equals(other.code, ignoreCase = true)
        if (!sameLine) return false
        if (direction.isNullOrEmpty() || otherDirection.isNullOrEmpty()) return true
        val x = simplified(direction)
        val y = simplified(otherDirection)
        return x == y || y.contains(x) || x.contains(y)
    }

    companion object {
        fun simplified(text: String): String = text.folded().split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }.joinToString(" ")

        /** Clé d'une ligne pour le serveur (identifiant IDFM, sinon mode et code). */
        fun lineKey(line: LineInfo): String {
            val id = line.id
            if (id != null && id.startsWith("line:")) return id
            return "${line.mode.name}:${simplified(line.code)}"
        }

        fun from(json: JsonObject): CommunityReport? {
            val key = json.string("key") ?: return null
            val kind = Kind.entries.firstOrNull { it.name == json.string("kind") } ?: return null
            val count = json.int("count") ?: return null
            val firstAt = json.string("firstAt")?.let(ServerCoding::parseDate) ?: return null
            val lastAt = json.string("lastAt")?.let(ServerCoding::parseDate) ?: return null
            // Une ligne mal formée n'empêche pas d'afficher le signalement.
            val line = json["line"]?.let { runCatching { Http.json.decodeFromJsonElement(LineInfo.serializer(), it) }.getOrNull() }
            return CommunityReport(
                key, line, json.string("direction"), kind, json.int("minutes"),
                json.array("stops")?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList(),
                count, json.bool("confirmed") ?: (count >= 2), firstAt, lastAt, json.bool("mine") ?: false, json.string("myVote"),
            )
        }
    }
}

/** Une alerte calculée par le serveur (perturbation, signalement, travaux, grève, rappel de départ). */
data class ServerAlert(
    val id: String,
    val kind: String,
    val title: String,
    val body: String,
    val createdAt: Date,
    val delivered: Boolean,
) {
    val symbol: String
        get() = when (kind) {
            "report" -> "person.3"
            "works" -> "hammer"
            "strike" -> "exclamationmark.bubble"
            "departure" -> "figure.walk.departure"
            else -> "exclamationmark.triangle"
        }

    companion object {
        fun from(json: JsonObject): ServerAlert? {
            val id = json.string("id") ?: return null
            val created = json.string("createdAt")?.let(ServerCoding::parseDate) ?: return null
            return ServerAlert(id, json.string("kind") ?: "", json.string("title") ?: "", json.string("body") ?: "", created, json.bool("delivered") ?: false)
        }
    }
}

/** Où monter dans la rame, d'après les voyageurs. */
enum class BoardingPosition {
    tete, milieu, queue, partout;

    val id: String get() = name

    val title: String
        get() = when (this) {
            tete -> tr("En tête")
            milieu -> tr("Au milieu")
            queue -> tr("En queue")
            partout -> tr("Peu importe")
        }

    val advice: String
        get() = when (this) {
            tete -> tr("Montez plutôt en tête de rame")
            milieu -> tr("Montez plutôt au milieu de la rame")
            queue -> tr("Montez plutôt en queue de rame")
            partout -> tr("N'importe quelle voiture convient")
        }

    val symbol: String
        get() = when (this) {
            tete -> "arrow.right.to.line"
            milieu -> "arrow.left.and.right"
            queue -> "arrow.left.to.line"
            partout -> "checkmark"
        }
}

data class BoardingTip(
    /** « sortie » ou « correspondance <ligne> ». */
    val purpose: String,
    val position: BoardingPosition,
    val count: Int,
    val total: Int,
) {
    companion object {
        /** Le but d'un conseil : la sortie à l'arrivée, ou la correspondance avec la ligne suivante. */
        fun purpose(next: LineInfo?): String {
            if (next == null) return "sortie"
            return tr("correspondance %@", CommunityReport.simplified(next.code))
        }

        fun from(json: JsonObject): BoardingTip? {
            val purpose = json.string("purpose") ?: return null
            val position = BoardingPosition.entries.firstOrNull { it.name == json.string("position") } ?: return null
            return BoardingTip(purpose, position, json.int("count") ?: 0, json.int("total") ?: 0)
        }
    }
}

/** Les stations Vélib' Métropole (données ouvertes GBFS) : vélos et places libres près d'un lieu. */
object Velib {
    data class Station(
        val id: String,
        val name: String,
        val coordinate: Coordinate,
        val bikes: Int,
        val ebikes: Int,
        val docks: Int,
        val isRenting: Boolean,
    )

    /** Réunit la liste des stations et leur état en temps réel. */
    fun stations(information: String, status: String): List<Station> {
        fun stationsOf(body: String): JsonArray =
            ((Http.json.parseToJsonElement(body) as? JsonObject)?.obj("data")?.array("stations")) ?: throw TransitError.Decoding
        val states = HashMap<Long, JsonObject>()
        for (element in stationsOf(status)) {
            val state = element as? JsonObject ?: continue
            val id = (state["station_id"] as? JsonPrimitive)?.longOrNull ?: continue
            states.putIfAbsent(id, state)
        }
        return stationsOf(information).mapNotNull { element ->
            val info = element as? JsonObject ?: return@mapNotNull null
            val id = (info["station_id"] as? JsonPrimitive)?.longOrNull ?: return@mapNotNull null
            val state = states[id] ?: return@mapNotNull null
            val lat = info.double("lat") ?: return@mapNotNull null
            val lon = info.double("lon") ?: return@mapNotNull null
            val types = state.array("num_bikes_available_types") ?: JsonArray(emptyList())
            val ebikes = types.sumOf { ((it as? JsonObject)?.get("ebike") as? JsonPrimitive)?.intOrNull ?: 0 }
            Station(
                id.toString(), info.string("name") ?: "", Coordinate(lat, lon),
                state.int("num_bikes_available") ?: 0, ebikes, state.int("num_docks_available") ?: 0,
                (state.int("is_renting") ?: 1) == 1,
            )
        }
    }

    /** Les stations ouvertes, avec des vélos, à moins de `radius` mètres, les plus proches d'abord. */
    fun nearby(stations: List<Station>, point: Coordinate, radius: Double = 400.0, limit: Int = 2): List<Pair<Station, Double>> =
        stations.filter { it.isRenting && it.bikes > 0 }
            .map { it to it.coordinate.distance(point) }
            .filter { it.second <= radius }
            .sortedBy { it.second }
            .take(limit)
}

object LastDeparture {
    /** Parmi des itinéraires demandés « arrivée au plus tard » tard dans la nuit, le dernier départ encore possible. */
    fun latest(journeys: List<Journey>, after: Date): Journey? = journeys.filter { it.departure >= after }.maxByOrNull { it.departure }

    /** La date à demander : 3 h du matin la nuit suivante (heure de Paris). */
    fun nightLimit(after: Date): Date {
        val now = ZonedDateTime.ofInstant(after.instant, PARIS)
        val start = now.toLocalDate().atStartOfDay(PARIS)
        val base = if (now.hour < 3) start else start.plusDays(1)
        return Date.of(base.plusHours(3).toInstant())
    }
}
