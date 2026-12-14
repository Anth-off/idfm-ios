package com.anthoff.ligne.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.serializer
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.TimeUnit

data class JourneyRequest(
    val from: Place,
    val to: Place,
    val date: Date? = null,
    val timeMode: TimeMode = TimeMode.departure,
    val wheelchair: Boolean = false,
    /** Plan B : lignes à éviter (identifiants Navitia « line:IDFM:C01384 »), interrompues ou perturbées. */
    val avoidLines: List<String> = emptyList(),
    /** Recherche du voyageur : plus de solutions, au prix de deux requêtes de plus. Les recalculs s'en passent. */
    val variety: Boolean = false,
) {
    enum class TimeMode { departure, arrival }
}

sealed class TransitError(message: String) : Exception(message) {
    object NotConfigured : TransitError(tr("Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo."))
    object NoSolution : TransitError(tr("Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci."))
    object Quota : TransitError(tr("Le service est très demandé en ce moment. Réessayez dans quelques minutes."))
    object Unauthorized : TransitError(tr("Le relais refuse la connexion. Vérifiez le jeton de l'app."))
    class Server(val text: String) : TransitError(text) {
        override fun equals(other: Any?) = other is Server && other.text == text
        override fun hashCode() = text.hashCode()
    }
    object Network : TransitError(tr("Pas de connexion. Vérifiez le réseau et réessayez."))
    object Decoding : TransitError(tr("La réponse de PRIM est illisible. Réessayez plus tard."))

    /** Le texte à afficher (dans la langue choisie au moment où on le lit). */
    val errorDescription: String
        get() = when (this) {
            NotConfigured -> tr("Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo.")
            NoSolution -> tr("Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci.")
            Quota -> tr("Le service est très demandé en ce moment. Réessayez dans quelques minutes.")
            Unauthorized -> tr("Le relais refuse la connexion. Vérifiez le jeton de l'app.")
            is Server -> text
            Network -> tr("Pas de connexion. Vérifiez le réseau et réessayez.")
            Decoding -> tr("La réponse de PRIM est illisible. Réessayez plus tard.")
        }
}

interface TransitService {
    val isDemo: Boolean
    suspend fun places(matching: String, near: Coordinate?): List<Place>
    suspend fun journeys(request: JourneyRequest): List<Journey>
    suspend fun departures(stopPointID: String, lineID: String?, count: Int): List<Departure>

    /** Prochaines arrivées d'une ligne à un arrêt (pour suivre le retard de la rame à bord). */
    suspend fun arrivals(stopPointID: String, lineID: String, count: Int): List<Departure>

    /** Voies et missions annoncées à un quai (API SIRI « Prochains passages »). */
    suspend fun platformHints(stopPointID: String): List<Departure>

    /** Prochains passages (ou arrivées) d'une ligne à un quai, pour suivre une rame en temps réel. */
    suspend fun passages(stopPointID: String, line: LineInfo, arrivals: Boolean, count: Int): List<Departure> {
        val lineID = line.id
        if (arrivals && lineID != null) return arrivals(stopPointID, lineID, count)
        return departures(stopPointID, line.id, count)
    }

    suspend fun lineStatuses(): List<LineStatus>

    /** La voie réelle des sections ferrées de ces étapes, par clé de section (voir RailTrack) ; vide sinon. */
    suspend fun railTracks(legs: List<Leg>): Map<String, List<Coordinate>> = emptyMap()
}

/** Le client HTTP partagé de l'app (délais raisonnables sous terre). */
object Http {
    val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(20, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .callTimeout(25, TimeUnit.SECONDS)
            .build()
    }

    val json = Json { ignoreUnknownKeys = true; isLenient = true; coerceInputValues = true; explicitNulls = false }
}

/**
 * Client HTTP vers PRIM : via le relais (`proxy/`, jeton `X-Ligne-Token`) ou en direct (clé dans l'en-tête `apikey`,
 * pour un usage personnel).
 */
class PrimClient(
    val baseURL: String,
    token: String?,
    private val authHeader: String = "X-Ligne-Token",
    private val client: OkHttpClient = Http.client,
) : TransitService {
    private val token: String? = token?.takeIf { it.isNotEmpty() }

    override val isDemo: Boolean get() = false

    override suspend fun places(matching: String, near: Coordinate?): List<Place> {
        val trimmed = matching.trim()
        if (trimmed.length < 2) return emptyList()
        val items = mutableListOf("q" to trimmed, "count" to "12")
        if (near != null) items.add("from" to near.navitiaValue)
        val response: NPlacesResponse = get("v2/navitia/places", items)
        return (response.places ?: emptyList()).map(NavitiaMapper::place)
    }

    /**
     * Les solutions de PRIM. Recherche du voyageur (`variety`) : 6 solutions, puis les mêmes sans la ligne principale de
     * la meilleure (deux recherches de plus, en parallèle), pour d'autres lignes et d'autres arrêts ; le tout sans doublon.
     */
    override suspend fun journeys(request: JourneyRequest): List<Journey> {
        val first = journeysOnce(request, if (request.variety) 6 else 4)
        if (!request.variety) return first
        val avoid = JourneyVariety.linesToAvoid(first, request.avoidLines)
        if (avoid.isEmpty()) return first
        val more = coroutineScope {
            avoid.map { line ->
                async {
                    try {
                        journeysOnce(request.copy(avoidLines = request.avoidLines + line), 4)
                    } catch (_: Exception) {
                        emptyList()
                    }
                }
            }.awaitAll()
        }
        return JourneyVariety.merge(listOf(first) + more)
    }

    private suspend fun journeysOnce(request: JourneyRequest, count: Int): List<Journey> {
        val items = mutableListOf(
            "from" to request.from.navitiaValue,
            "to" to request.to.navitiaValue,
            "count" to count.toString(),
            "data_freshness" to "realtime",
            "datetime_represents" to request.timeMode.name,
        )
        request.date?.let { items.add("datetime" to NavitiaDate.format(it)) }
        if (request.wheelchair) items.add("wheelchair" to "true")
        for (line in request.avoidLines.take(6)) items.add("forbidden_uris[]" to line)
        val response: NJourneysResponse = get("v2/navitia/journeys", items)
        val error = response.error
        if (error != null) {
            if (error.id in setOf("no_solution", "date_out_of_bounds", "no_origin", "no_destination")) throw TransitError.NoSolution
            throw TransitError.Server(error.message ?: tr("PRIM a renvoyé une erreur."))
        }
        val journeys = (response.journeys ?: emptyList()).mapIndexedNotNull { i, j -> NavitiaMapper.journey(j, i) }
        val withTransit = journeys.filter { it.isWorthShowing }
        if (withTransit.isEmpty()) throw TransitError.NoSolution
        return withTransit
    }

    override suspend fun departures(stopPointID: String, lineID: String?, count: Int): List<Departure> {
        val path = if (lineID != null) "v2/navitia/stop_points/$stopPointID/lines/$lineID/departures"
        else "v2/navitia/stop_areas/$stopPointID/departures"
        val (response, stale) = load<NDeparturesResponse>(path, listOf("count" to count.toString(), "data_freshness" to "realtime"))
        return marked((response.departures ?: emptyList()).mapNotNull(NavitiaMapper::departure), stale)
    }

    override suspend fun arrivals(stopPointID: String, lineID: String, count: Int): List<Departure> {
        val (response, stale) = load<NArrivalsResponse>(
            "v2/navitia/stop_points/$stopPointID/lines/$lineID/arrivals",
            listOf("count" to count.toString(), "data_freshness" to "realtime"),
        )
        return marked((response.arrivals ?: emptyList()).mapNotNull(NavitiaMapper::arrival), stale)
    }

    /**
     * L'API « Prochains passages » : métro, tram, navettes (la rame la plus proche de l'estimation) ; RER et trains (la
     * rame à son numéro et à son heure prévue). Bus : le Calculateur, qui identifie la rame. Sans réponse utile, le
     * Calculateur prend le relais.
     */
    override suspend fun passages(stopPointID: String, line: LineInfo, arrivals: Boolean, count: Int): List<Departure> {
        val rail = line.mode == TransitMode.rer || line.mode == TransitMode.train
        val lineRef = Siri.lineRef(line.id)
        val ref = Siri.monitoringRef(stopPointID)
        if ((line.mode.isFrequent || rail) && lineRef != null && ref != null) {
            val answer = try {
                loadRaw("stop-monitoring", listOf("MonitoringRef" to ref, "LineRef" to lineRef))
            } catch (_: Exception) {
                null
            }
            if (answer != null) {
                val found = Siri.passages(SiriEnvelope(answer.first), line, arrivals)
                // RER, trains : seulement les passages avec leur heure prévue (et tous, pour retrouver notre rame).
                val usable = if (rail) found.filter { it.baseTime != null } else found.take(count)
                if (usable.isNotEmpty()) return marked(usable, answer.second)
            }
        }
        val lineID = line.id
        if (arrivals && lineID != null) return arrivals(stopPointID, lineID, count)
        return departures(stopPointID, line.id, count)
    }

    override suspend fun platformHints(stopPointID: String): List<Departure> {
        val ref = Siri.monitoringRef(stopPointID) ?: return emptyList()
        val (root, _) = loadRaw("stop-monitoring", listOf("MonitoringRef" to ref))
        return Siri.departures(SiriEnvelope(root))
    }

    override suspend fun lineStatuses(): List<LineStatus> = coroutineScope {
        val query = listOf("depth" to "0", "count" to "50")
        val metro = async { get<NLinesResponse>("v2/navitia/physical_modes/physical_mode:Metro/lines", query) }
        val rer = async { get<NLinesResponse>("v2/navitia/physical_modes/physical_mode:RapidTransit/lines", query) }
        val tram = async { runCatching { get<NLinesResponse>("v2/navitia/physical_modes/physical_mode:Tramway/lines", query) }.getOrNull() }
        val train = async { runCatching { get<NLinesResponse>("v2/navitia/physical_modes/physical_mode:LocalTrain/lines", query) }.getOrNull() }
        val m = metro.await()
        val r = rer.await()
        // Trams et Transilien en plus : une erreur sur ces deux-là ne bloque pas l'onglet.
        val t = tram.await()
        val l = train.await()
        var statuses = NavitiaMapper.statuses(m, TransitMode.metro) + NavitiaMapper.statuses(r, TransitMode.rer)
        if (t != null) statuses = statuses + NavitiaMapper.statuses(t, TransitMode.tram)
        if (l != null) statuses = statuses + NavitiaMapper.statuses(l, TransitMode.train)
        LineOrdering.sorted(statuses)
    }

    private suspend inline fun <reified T> get(path: String, items: List<Pair<String, String>>): T = load<T>(path, items).first

    private suspend inline fun <reified T> load(path: String, items: List<Pair<String, String>>): Pair<T, Boolean> =
        load(path, items, serializer<T>())

    /** La réponse décodée, et si c'est la copie de secours du relais (`x-ligne-cache: stale`). */
    private suspend fun <T> load(path: String, items: List<Pair<String, String>>, strategy: DeserializationStrategy<T>): Pair<T, Boolean> {
        val (body, status, stale) = fetch(path, items)
        return try {
            NavitiaJson.decodeFromString(strategy, body) to stale
        } catch (_: Exception) {
            if (status == 404) throw TransitError.NoSolution
            throw TransitError.Decoding
        }
    }

    private suspend fun loadRaw(path: String, items: List<Pair<String, String>>): Pair<kotlinx.serialization.json.JsonElement, Boolean> {
        val (body, status, stale) = fetch(path, items)
        return try {
            Http.json.parseToJsonElement(body) to stale
        } catch (_: Exception) {
            if (status == 404) throw TransitError.NoSolution
            throw TransitError.Decoding
        }
    }

    private suspend fun fetch(path: String, items: List<Pair<String, String>>): Triple<String, Int, Boolean> {
        val base = baseURL.trimEnd('/').toHttpUrlOrNull() ?: throw TransitError.NotConfigured
        val builder = base.newBuilder().addPathSegments(path)
        for ((name, value) in items) builder.addQueryParameter(name, value)
        val request = Request.Builder()
            .url(builder.build())
            .header("Accept", "application/json")
            .apply { token?.let { header(authHeader, it) } }
            .build()
        return withContext(Dispatchers.IO) {
            val response = try {
                client.newCall(request).execute()
            } catch (_: IOException) {
                throw TransitError.Network
            }
            response.use { r ->
                val body = try {
                    r.body?.string() ?: ""
                } catch (_: IOException) {
                    throw TransitError.Network
                }
                when (r.code) {
                    in 200..299, 404 -> Unit // Navitia répond 404 avec un objet `error` quand il n'y a pas de solution.
                    401 -> throw TransitError.Unauthorized
                    429 -> throw TransitError.Quota
                    else -> {
                        val message = runCatching {
                            ((Http.json.parseToJsonElement(body) as? JsonObject)?.get("message") as? JsonPrimitive)?.content
                        }.getOrNull()
                        if (message != null) throw TransitError.Server(message)
                        throw TransitError.Server(tr("Le service a répondu %@. Réessayez plus tard.", r.code))
                    }
                }
                Triple(body, r.code, r.header("x-ligne-cache") == "stale")
            }
        }
    }

    companion object {
        const val directBaseURL = "https://prim.iledefrance-mobilites.fr/marketplace"

        /** Réponse de secours du relais (PRIM saturé ou injoignable) : des horaires prévus, pas du temps réel. */
        fun marked(passages: List<Departure>, stale: Boolean): List<Departure> {
            if (!stale) return passages
            return passages.map { it.copy(isRealtime = false) }
        }
    }
}

object LineOrdering {
    /** Métro puis RER, dans l'ordre des numéros (3, 3B, 4…), puis les lettres. */
    fun sorted(statuses: List<LineStatus>): List<LineStatus> = statuses.sortedWith { a, b ->
        if (a.line.mode != b.line.mode) rank(a.line.mode) - rank(b.line.mode)
        else naturalCompare(a.line.code, b.line.code)
    }

    private fun rank(mode: TransitMode): Int = when (mode) {
        TransitMode.metro -> 0
        TransitMode.rer -> 1
        TransitMode.train -> 2
        TransitMode.tram -> 3
        else -> 4
    }
}
