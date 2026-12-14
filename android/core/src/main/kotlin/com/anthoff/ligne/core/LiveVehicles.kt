package com.anthoff.ligne.core

import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min

// Carte en temps réel : les véhicules d'une zone, tels que les place le serveur (positions estimées d'après les
// heures de passage), avec une trajectoire pour les minutes à venir que l'app suit en douceur entre deux réponses.

internal fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
internal fun JsonObject.int(key: String): Int? = (this[key] as? JsonPrimitive)?.let { it.intOrNull ?: it.doubleOrNull?.toInt() }
internal fun JsonObject.long(key: String): Long? = (this[key] as? JsonPrimitive)?.let { it.longOrNull ?: it.doubleOrNull?.toLong() }
internal fun JsonObject.double(key: String): Double? = (this[key] as? JsonPrimitive)?.doubleOrNull
internal fun JsonObject.bool(key: String): Boolean? = (this[key] as? JsonPrimitive)?.booleanOrNull
internal fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
internal fun JsonObject.array(key: String): JsonArray? = this[key] as? JsonArray
internal fun JsonArray.ints(): List<Int>? = map { (it as? JsonPrimitive)?.let { p -> p.intOrNull ?: p.doubleOrNull?.toInt() } ?: return null }
internal fun JsonArray.doubles(): List<Double>? = map { (it as? JsonPrimitive)?.doubleOrNull ?: return null }

data class LiveLine(val code: String, val mode: String, val color: String, val text: String) {
    val transitMode: TransitMode
        get() = when (mode) {
            "metro" -> TransitMode.metro
            "rer" -> TransitMode.rer
            "train" -> TransitMode.train
            "tram" -> TransitMode.tram
            "bus" -> TransitMode.bus
            "cable" -> TransitMode.cable
            else -> TransitMode.other
        }

    /** Pour les pastilles de l'app (« Métro 1 », « RER A », « Train H », « Bus 38 »). */
    val info: LineInfo
        get() {
            val modeName = when (transitMode) {
                TransitMode.metro -> tr("Métro")
                TransitMode.rer -> "RER"
                TransitMode.train -> "Train"
                TransitMode.tram -> "Tram"
                TransitMode.bus -> "Bus"
                TransitMode.cable -> tr("Câble")
                TransitMode.other -> ""
            }
            return LineInfo(id = null, code = code, mode = transitMode, modeName = modeName, colorHex = color, textColorHex = text, direction = "")
        }

    companion object {
        /** Une ligne sans couleur (rare dans les données ouvertes) reste lisible : gris et blanc. */
        fun from(json: JsonObject): LiveLine {
            val color = json.string("color") ?: ""
            val text = json.string("text") ?: ""
            return LiveLine(
                json.string("code") ?: "", json.string("mode") ?: "",
                color.ifEmpty { "8A93A3" }, text.ifEmpty { "FFFFFF" },
            )
        }
    }
}

/** Un véhicule recalé sur le GPS d'un voyageur à bord : l'heure de sa position (s) et l'écart avec les horaires (s). */
data class LiveObservation(val at: Int, val shift: Int) {
    companion object {
        fun from(json: JsonObject?): LiveObservation? {
            json ?: return null
            return LiveObservation(json.int("at") ?: return null, json.int("shift") ?: return null)
        }
    }
}

internal fun crowdFrom(json: JsonObject?): ObservedVehicle.Crowd? {
    json ?: return null
    return ObservedVehicle.Crowd(json.int("level") ?: return null, json.int("at") ?: return null)
}

data class LiveVehicle(
    val id: String,
    val line: String,
    val dest: String,
    val next: String,
    val nextAt: Int,
    val delay: Int?,
    val t0: Int,
    val p: List<Int>,
    /** Position réelle (GPS d'un voyageur à bord), sinon null. */
    val observed: LiveObservation? = null,
    /** Affluence signalée à bord, sinon null. */
    val crowd: ObservedVehicle.Crowd? = null,
    /** Le cap de la voie là où il est (degrés, 0 = nord), dans le sens de sa course. */
    val heading: Double? = null,
    /** Le tracé exact devant lui (route ou voie), comme `p`. */
    val g: List<Int>? = null,
    /** Son avancement le long de `g` : paires [secondes depuis `kt`, fraction du tracé parcourue]. */
    val k: List<Double>? = null,
    /** L'heure de départ des instants de `k` (secondes depuis 1970). */
    val kt: Int? = null,
) {
    /** Les points de la trajectoire (un toutes les `step` secondes à partir de `t0`). */
    fun track(): List<Coordinate> = RailTrack.decode(p)

    companion object {
        fun from(json: JsonObject): LiveVehicle? {
            val id = json.string("id") ?: return null
            val line = json.string("line") ?: return null
            val t0 = json.int("t0") ?: return null
            val p = json.array("p")?.ints() ?: return null
            return LiveVehicle(
                id = id, line = line, dest = json.string("dest") ?: "", next = json.string("next") ?: "",
                nextAt = json.int("nextAt") ?: 0, delay = json.int("delay"), t0 = t0, p = p,
                observed = LiveObservation.from(json.obj("observed")), crowd = crowdFrom(json.obj("crowd")),
                heading = json.double("heading")?.takeIf { it.isFinite() },
                g = json.array("g")?.ints(), k = json.array("k")?.doubles(), kt = json.int("kt"),
            )
        }
    }
}

data class LiveVehicles(
    val at: Int,
    /** L'heure des données (la dernière réponse de PRIM au serveur) ; null avec un serveur plus ancien. */
    val updated: Int? = null,
    val step: Int,
    val truncated: Boolean,
    val lines: Map<String, LiveLine>,
    val vehicles: List<LiveVehicle>,
    /** Le serveur peut suivre un véhicule sur l'écran verrouillé. */
    val follow: Boolean? = null,
) {
    /** L'âge des données en minutes, null quand elles sont fraîches. */
    val lateMinutes: Int?
        get() {
            val u = updated ?: return null
            if (at - u < LiveMapPolicy.lateAfter) return null
            return (at - u) / 60
        }

    companion object {
        val empty = LiveVehicles(0, null, 10, false, emptyMap(), emptyList())

        /** Un véhicule illisible est ignoré, pas toute la carte. */
        fun decode(body: String): LiveVehicles {
            val json = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: throw TransitError.Decoding
            val at = json.int("at") ?: throw TransitError.Decoding
            val vehicles = json.array("vehicles") ?: throw TransitError.Decoding
            val lines = json.obj("lines")?.mapNotNull { (key, value) -> (value as? JsonObject)?.let { key to LiveLine.from(it) } }?.toMap() ?: emptyMap()
            return LiveVehicles(
                at = at, updated = json.int("updated"), step = json.int("step") ?: 10,
                truncated = json.bool("truncated") ?: false, lines = lines,
                vehicles = vehicles.mapNotNull { (it as? JsonObject)?.let(LiveVehicle::from) },
                follow = json.bool("follow"),
            )
        }
    }
}

data class LiveVehicleDetail(
    val id: String,
    val line: Line,
    val dest: String,
    val delay: Int?,
    val prev: Stop?,
    val calls: List<Call>,
    val observed: LiveObservation?,
    val crowd: ObservedVehicle.Crowd?,
    /** Où il est maintenant. */
    val pos: Coordinate?,
) {
    data class Call(
        val name: String,
        /** Le passage (le départ, l'heure des horaires). */
        val at: Int,
        /** L'arrivée à quai, quand le véhicule y reste avant de repartir à `at` (RER, trains) ; null sinon. */
        val arr: Int? = null,
        val delay: Int?,
    )

    data class Line(val id: String, val code: String?, val mode: String?, val color: String?, val text: String?)

    /** L'arrêt d'où vient le véhicule (le dernier passé). */
    data class Stop(val name: String, val at: Int)

    companion object {
        fun decode(body: String): LiveVehicleDetail {
            val json = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: throw TransitError.Decoding
            val id = json.string("id") ?: throw TransitError.Decoding
            val lineJson = json.obj("line") ?: throw TransitError.Decoding
            val line = Line(
                lineJson.string("id") ?: throw TransitError.Decoding, lineJson.string("code"), lineJson.string("mode"),
                lineJson.string("color"), lineJson.string("text"),
            )
            val prev = json.obj("prev")?.let { p ->
                val name = p.string("name") ?: return@let null
                val at = p.int("at") ?: return@let null
                if (name.isEmpty()) null else Stop(name, at)
            }
            val calls = (json.array("calls") ?: JsonArray(emptyList())).mapNotNull { element ->
                val c = element as? JsonObject ?: return@mapNotNull null
                val name = c.string("name") ?: return@mapNotNull null
                val at = c.int("at") ?: return@mapNotNull null
                if (name.isEmpty()) null else Call(name, at, c.int("arr"), c.int("delay"))
            }
            // [longitude, latitude], comme les trajectoires.
            val pos = json.array("pos")?.doubles()?.takeIf { it.size == 2 && abs(it[1]) <= 90 && abs(it[0]) <= 180 }
                ?.let { Coordinate(it[1], it[0]) }
            return LiveVehicleDetail(
                id, line, json.string("dest") ?: "", json.int("delay"), prev, calls,
                LiveObservation.from(json.obj("observed")), crowdFrom(json.obj("crowd")), pos,
            )
        }
    }
}

/**
 * La position d'un véhicule à un instant, d'après sa trajectoire déjà décodée : le long de son tracé exact quand le
 * serveur le donne, sinon entre ses points pris toutes les 10 secondes.
 */
class LiveTrack private constructor(
    val points: List<Coordinate>,
    val t0: TimeInterval,
    val step: TimeInterval,
    /** Le tracé exact et l'avancement le long de lui ; null d'un serveur plus ancien. */
    val path: LivePath?,
) {
    constructor(vehicle: LiveVehicle, step: Int) : this(
        vehicle.track(), vehicle.t0.toDouble(), max(1, step).toDouble(), LivePath.of(vehicle),
    )

    /** Cette trajectoire, sans retour en arrière depuis `shown` (voir `LivePath.holding`). */
    fun holding(shown: Coordinate?, at: Date): LiveTrack {
        if (shown == null) return this
        val held = path?.holding(shown, at.seconds) ?: return this
        return LiveTrack(points, t0, step, held)
    }

    /** Position à `date` ; la trajectoire tient au plus 2 minutes après son dernier point, ensuite null. */
    fun position(date: Date): Coordinate? {
        path?.let { return it.position(date.seconds) }
        val first = points.firstOrNull() ?: return null
        val index = (date.seconds - t0) / step
        val lastIndex = (points.size - 1).toDouble()
        if (index > lastIndex + 120 / step) return null
        if (index <= 0) return first
        if (index >= lastIndex) return points.last()
        val low = index.toInt()
        val fraction = index - low
        val a = points[low]
        val b = points[low + 1]
        return Coordinate(a.latitude + (b.latitude - a.latitude) * fraction, a.longitude + (b.longitude - a.longitude) * fraction)
    }

    /** Cap (degrés, 0 = nord) du déplacement à `date`, null quand le véhicule ne bougera plus (au terminus). */
    fun heading(date: Date): Double? {
        path?.let { return if (it.moves(date.seconds)) it.heading(date.seconds) else null }
        if (points.size < 2) return null
        val index = max(0.0, min((points.size - 2).toDouble(), (date.seconds - t0) / step))
        val low = index.toInt()
        for (i in low until points.size - 1) {
            val a = points[i]
            val b = points[i + 1]
            val dx = (b.longitude - a.longitude) * cos(a.latitude * Math.PI / 180)
            val dy = b.latitude - a.latitude
            if (abs(dx) + abs(dy) > 2e-5) return (atan2(dx, dy) * 180 / Math.PI + 360) % 360
        }
        return null
    }
}

/**
 * À bord d'un trajet guidé, avec un vrai GPS : la ligne où l'on est, la position du téléphone et le sens où il avance.
 * Dans l'onglet Carte, le véhicule où l'on est suit alors le téléphone au lieu de son estimation.
 */
data class LiveOnBoard(val line: String, val position: Coordinate, val heading: Double? = null) {
    data class Candidate(val id: String, val line: String, val position: Coordinate, val heading: Double?)

    /** Le véhicule où l'on est parmi ceux de la carte ; null sinon. */
    fun vehicle(candidates: List<Candidate>, previous: String?): String? {
        val ours = candidates.filter { it.line == line }
        if (previous != null) {
            val kept = ours.firstOrNull { it.id == previous }
            if (kept != null && kept.position.distance(position) <= 400) return previous
        }
        var best: Pair<String, Double>? = null
        for (candidate in ours) {
            val distance = candidate.position.distance(position)
            if (distance > 200) continue
            val other = candidate.heading
            if (heading != null && other != null && abs(RideMapPolicy.shortestTurn(heading, other)) > 75) continue
            if (best == null || distance < best.second) best = candidate.id to distance
        }
        return best?.first
    }
}

/** Une zone de la carte, en degrés. */
data class LiveBox(val west: Double, val south: Double, val east: Double, val north: Double) {
    fun contains(other: LiveBox): Boolean =
        other.west >= west && other.east <= east && other.south >= south && other.north <= north
}

object LiveMapPolicy {
    /** Les bus seulement de près : zone de moins de ~6 km de large. */
    const val busMaxSpan = 0.08
    /** En deçà, chaque véhicule porte le numéro de sa ligne et une flèche ; au-delà, un simple point coloré. */
    const val badgeMaxSpan = 0.045
    const val refreshInterval: TimeInterval = 30.0
    const val openedRefreshInterval: TimeInterval = 15.0

    fun modes(selected: Set<String>, longitudeSpan: Double): Set<String> {
        val modes = selected.toMutableSet()
        if (longitudeSpan > busMaxSpan) modes.remove("bus")
        if ("rer" in modes) modes.add("train")
        if ("tram" in modes) modes.add("cable")
        return modes
    }

    fun limit(modes: Set<String>): Int = if ("bus" in modes) 1200 else 1000

    const val horizon = 120
    const val lateAfter = 240

    fun tickInterval(badges: Boolean, reduced: Boolean): TimeInterval = (if (badges) 1.0 else 3.0) * (if (reduced) 2.0 else 1.0)

    /** La zone demandée au serveur : la partie visible et une marge ; au plus 1,4° × 0,95°. */
    fun box(latitude: Double, longitude: Double, latitudeSpan: Double, longitudeSpan: Double, margin: Double = 0.15): LiveBox {
        val lonSpan = min(1.4, max(0.002, longitudeSpan * (1 + 2 * margin)))
        val latSpan = min(0.95, max(0.002, latitudeSpan * (1 + 2 * margin)))
        return LiveBox(longitude - lonSpan / 2, latitude - latSpan / 2, longitude + lonSpan / 2, latitude + latSpan / 2)
    }
}

/** Client de la carte en temps réel (serveur de l'app, jeton de l'app comme pour le relais PRIM). */
class VehicleClient(val baseURL: String, token: String?) {
    private val token: String? = token?.takeIf { it.isNotEmpty() }

    suspend fun vehicles(
        box: LiveBox, modes: Set<String>, limit: Int = 1000, horizon: Int = LiveMapPolicy.horizon, including: String? = null,
    ): LiveVehicles {
        val bbox = listOf(box.west, box.south, box.east, box.north).joinToString(",") { posix("%.4f", it) }
        val items = mutableListOf(
            "bbox" to bbox, "modes" to modes.sorted().joinToString(","),
            "limit" to limit.toString(), "horizon" to horizon.toString(),
        )
        if (!including.isNullOrEmpty()) items.add("include" to including)
        return LiveVehicles.decode(get("v1/vehicles", items))
    }

    suspend fun detail(id: String): LiveVehicleDetail = LiveVehicleDetail.decode(get("v1/vehicle", listOf("id" to id)))

    /** Une demande qui envoie du JSON et n'attend que son statut. */
    suspend fun send(method: String, path: String, body: Map<String, String>): Pair<Int, String> {
        val url = Net.url(baseURL, path) ?: throw TransitError.NotConfigured
        val json = Http.json.encodeToString(kotlinx.serialization.builtins.MapSerializer(
            String.serializer(), String.serializer(),
        ), body.toSortedMap())
        return Net.send(url, method, json, token, timeoutSeconds = 20)
    }

    suspend fun get(path: String, items: List<Pair<String, String>>): String {
        val url = Net.url(baseURL, path, items) ?: throw TransitError.NotConfigured
        val (status, body) = Net.send(url, token = token, timeoutSeconds = 20, headers = mapOf("Cache-Control" to "no-cache"))
        when (status) {
            in 200..299 -> Unit
            401 -> throw TransitError.Unauthorized
            503 -> throw TransitError.Server(tr("La carte en temps réel se prépare : réessayez dans une minute."))
            else -> throw TransitError.Server(tr("La carte en temps réel est indisponible pour le moment."))
        }
        return body
    }
}
