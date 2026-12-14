package com.anthoff.ligne.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max

// Les voyageurs à bord rendent la carte et les horaires exacts pour tous : pendant un trajet guidé, s'ils l'ont
// accepté, l'app envoie la position GPS de leur rame (sans compte ni identifiant de l'appareil : un identifiant tiré
// au hasard pour chaque section). Le serveur recale ce véhicule et décale ses heures de passage suivantes.

/** La position de la rame, envoyée pendant un trajet guidé. */
@Serializable
data class CrowdProbe(
    /** Identifiant tiré au hasard pour cette section du trajet. */
    val ride: String,
    /** Ligne (« C01742 »). */
    val line: String,
    /** Numéro du train (RER, Transilien), quand il est connu. */
    val trip: String?,
    /** Destination de la course. */
    val dest: String?,
    val points: List<Point>,
) {
    @Serializable
    data class Point(val t: Double, val lat: Double, val lon: Double, val acc: Double)
}

/** L'affluence à bord, d'après un voyageur (PRIM ne la donne pas). */
@Serializable(with = CrowdLevelSerializer::class)
enum class CrowdLevel(val raw: Int) {
    seats(1), standing(2), full(3);

    val id: Int get() = raw

    val title: String
        get() = when (this) {
            seats -> tr("Places assises")
            standing -> tr("Debout")
            full -> tr("Bondé")
        }

    /** Nom du symbole (SF Symbols sur iOS) : l'app Android choisit l'icône d'après lui. */
    val symbol: String
        get() = when (this) {
            seats -> "person"
            standing -> "person.2"
            full -> "person.3"
        }

    companion object {
        fun of(raw: Int): CrowdLevel? = entries.firstOrNull { it.raw == raw }
    }
}

object CrowdLevelSerializer : KSerializer<CrowdLevel> {
    override val descriptor = PrimitiveSerialDescriptor("CrowdLevel", PrimitiveKind.INT)
    override fun serialize(encoder: Encoder, value: CrowdLevel) = encoder.encodeInt(value.raw)
    override fun deserialize(decoder: Decoder): CrowdLevel {
        val raw = decoder.decodeInt()
        return CrowdLevel.of(raw) ?: throw SerializationException("Affluence inconnue : $raw")
    }
}

/** L'affluence signalée d'un toucher, à bord : la ligne, l'arrêt de descente et l'heure d'arrivée qui y est prévue. */
@Serializable
data class CrowdingReport(
    val ride: String?,
    val line: String,
    val stop: String,
    val at: Int,
    val level: Int,
    val trip: String?,
) {
    companion object {
        /** Le signalement pour la section où l'on est à bord, ou null (ligne ou arrêt inconnus). */
        fun make(leg: Leg, level: CrowdLevel, ride: String?): CrowdingReport? {
            if (leg.kind != Leg.Kind.transit) return null
            val line = CrowdCorrection.lineCode(leg.line?.id) ?: return null
            val alighting = leg.stops.lastOrNull() ?: return null
            val stop = CrowdCorrection.stopKey(alighting.id) ?: return null
            return CrowdingReport(ride, line, stop, alighting.arrival.seconds.toInt(), level.raw, leg.tripName)
        }
    }
}

/** Un véhicule dont des voyageurs à bord ont donné des nouvelles : recalé sur un GPS et/ou avec l'affluence signalée. */
@Serializable
data class ObservedVehicle(
    val id: String,
    val line: String,
    val dest: String,
    val trip: String? = null,
    /** Recalé sur le GPS d'un voyageur (heures corrigées), sinon null. */
    val observed: Observation? = null,
    /** Affluence signalée à bord, sinon null. */
    val crowd: Crowd? = null,
    val calls: List<Call>,
) {
    @Serializable
    data class Call(
        /** Arrêt : « Q:22084 » (quai) ou « SP:45739 » (gare). */
        val key: String,
        val name: String,
        /** Heure corrigée (s). */
        val at: Int,
        /** Heure annoncée par les horaires en temps réel (s), pour retrouver ce passage. */
        val was: Int,
    )

    @Serializable
    data class Observation(val at: Int, val shift: Int)

    @Serializable
    data class Crowd(val level: Int, val at: Int)

    val crowdLevel: CrowdLevel? get() = crowd?.let { CrowdLevel.of(it.level) }
}

object ObservedVehicles {
    /** Une liste illisible ne fait pas échouer la correction : les véhicules lisibles servent. */
    fun decode(body: String): List<ObservedVehicle> {
        val root = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return emptyList()
        val vehicles = root["vehicles"] as? JsonArray ?: return emptyList()
        return vehicles.mapNotNull { element ->
            runCatching { Http.json.decodeFromJsonElement(ObservedVehicle.serializer(), element) }.getOrNull()
        }
    }
}

object CrowdCorrection {
    /** Écart toléré entre l'heure d'un passage dans l'app et l'heure annoncée que le serveur a corrigée. */
    const val departureTolerance: TimeInterval = 90.0
    /** Les itinéraires (Navitia) arrondissent et lissent un peu plus. */
    const val journeyTolerance: TimeInterval = 120.0

    private val linePattern = Regex("C\\d{5}")
    private val monomodal = Regex("monomodalStopPlace:\\d+")
    private val stopArea = Regex("(StopArea:SP|SP):\\d+")
    private val stopPoint = Regex("(StopPoint:Q|Q):\\d+")
    private val idfm = Regex("IDFM:\\d+$")

    /** « line:IDFM:C01742 » → « C01742 ». */
    fun lineCode(id: String?): String? = id?.let { linePattern.find(it)?.value }

    /** L'arrêt au format du serveur : « stop_point:IDFM:22084 » → « Q:22084 » ; « …monomodalStopPlace:45739 » → « SP:45739 ». */
    fun stopKey(id: String?): String? {
        if (id == null) return null
        monomodal.find(id)?.let { return "SP:" + it.value.split(":").last() }
        stopArea.find(id)?.let { return "SP:" + it.value.split(":").last() }
        stopPoint.find(id)?.let { return "Q:" + it.value.split(":").last() }
        idfm.find(id)?.let { return "Q:" + it.value.split(":").last() }
        return null
    }

    /** Le passage de ce véhicule à cet arrêt qui correspond à un horaire de l'app. */
    fun call(vehicle: ObservedVehicle, stop: String, time: Date, trip: String?, tolerance: TimeInterval): ObservedVehicle.Call? {
        val candidates = vehicle.calls.filter { it.key == stop }
        val vehicleTrip = vehicle.trip
        if (trip != null && vehicleTrip != null) {
            if (!trip.equals(vehicleTrip, ignoreCase = true)) return null
            return candidates.minByOrNull { abs(it.was - time.seconds) }
        }
        return candidates.filter { abs(it.was - time.seconds) <= tolerance }.minByOrNull { abs(it.was - time.seconds) }
    }

    /** Prochains passages corrigés par les véhicules recalés. Chaque véhicule ne corrige qu'un passage par arrêt. */
    @JvmName("applyDepartures")
    fun apply(observed: List<ObservedVehicle>, departures: List<Departure>): List<Departure> {
        if (observed.isEmpty()) return departures
        val used = HashSet<String>()
        val result = departures.toMutableList()
        for (index in result.indices) {
            val departure = result[index]
            val code = lineCode(departure.line.id) ?: continue
            val key = stopKey(departure.stopPointID) ?: continue
            var best: Pair<ObservedVehicle, ObservedVehicle.Call>? = null
            for (vehicle in observed) {
                if (vehicle.line != code || "${vehicle.id}|$key" in used) continue
                val call = call(vehicle, key, departure.time, departure.tripName, departureTolerance) ?: continue
                val current = best
                if (current == null || abs(call.was - departure.time.seconds) < abs(current.second.was - departure.time.seconds)) {
                    best = vehicle to call
                }
            }
            val (vehicle, call) = best ?: continue
            used.add("${vehicle.id}|$key")
            var updated = departure
            vehicle.observed?.let { obs ->
                updated = updated.copy(time = Date(call.at.toDouble()), isRealtime = true, observedAt = Date(obs.at.toDouble()))
            }
            vehicle.crowdLevel?.let { updated = updated.copy(crowding = it) }
            result[index] = updated
        }
        return result.sortedBy { it.time }
    }

    /** Itinéraires corrigés : chaque ligne à prendre dont le véhicule est recalé part (et arrive) à l'heure corrigée. */
    @JvmName("applyJourneys")
    fun apply(observed: List<ObservedVehicle>, journeys: List<Journey>): List<Journey> {
        if (observed.isEmpty()) return journeys
        return journeys.map { apply(observed, it) }
    }

    fun apply(observed: List<ObservedVehicle>, journey: Journey): Journey {
        var copy = journey
        for (index in journey.legs.indices) {
            if (journey.legs[index].kind != Leg.Kind.transit) continue
            val leg = copy.legs[index]
            val code = lineCode(leg.line?.id) ?: continue
            val boarding = leg.stops.firstOrNull() ?: continue
            val key = stopKey(boarding.id) ?: continue
            var match: Pair<ObservedVehicle, ObservedVehicle.Call>? = null
            for (vehicle in observed) {
                if (vehicle.line != code) continue
                val call = call(vehicle, key, leg.departure, leg.tripName, journeyTolerance)
                if (call != null) {
                    match = vehicle to call
                    break
                }
            }
            val (vehicle, call) = match ?: continue
            vehicle.crowdLevel?.let { level -> copy = copy.withLeg(index) { it.copy(crowding = level) } }
            val obs = vehicle.observed ?: continue
            val delta = call.at.toDouble() - leg.departure.seconds
            if (abs(delta) >= 1) copy = copy.delayed(delta, index)
            copy = copy.withLeg(index) { it.copy(isRealtime = true, observedAt = Date(obs.at.toDouble())) }
            // L'arrivée, si le véhicule la connaît, à son heure corrigée à elle.
            val arrivalKey = leg.stops.lastOrNull()?.let { stopKey(it.id) }
            val arrival = arrivalKey?.let { k -> vehicle.calls.firstOrNull { it.key == k && it.at >= call.at } }
            if (arrival != null) {
                val arrivalDelta = arrival.at.toDouble() - copy.legs[index].arrival.seconds
                if (abs(arrivalDelta) >= 1) copy = copy.delayed(arrivalDelta, index, max(0, leg.stops.size - 1))
            }
        }
        return copy
    }

    /** Les lignes (« C01742 ») de ces horaires et itinéraires, pour ne demander que les véhicules utiles. */
    @JvmName("linesOfDepartures")
    fun lines(departures: List<Departure>): Set<String> = departures.mapNotNull { lineCode(it.line.id) }.toSet()

    @JvmName("linesOfJourneys")
    fun lines(journeys: List<Journey>): Set<String> =
        journeys.flatMap { it.transitLegs }.mapNotNull { lineCode(it.line?.id) }.toSet()
}

/**
 * Les positions de la rame à envoyer pendant une section du trajet : un vrai GPS seulement, une position toutes les
 * 5 s au plus, envoyées par lots toutes les 20 s. Un nouvel identifiant tiré au hasard à chaque section.
 */
class CrowdRecorder {
    data class Fix(val coordinate: Coordinate, val accuracy: Double, val at: Date)

    companion object {
        const val pointSpacing: TimeInterval = 5.0
        const val sendEvery: TimeInterval = 20.0
        const val maxAccuracy: Double = 50.0
        private fun newRide(): String = UUID.randomUUID().toString().lowercase()
    }

    var ride: String = newRide(); private set
    private var legID: String? = null
    private var points = ArrayList<CrowdProbe.Point>()
    private var lastSent: Date? = null

    /** À chaque mise à jour du guidage : `leg` est la section où l'on est à bord (null sinon). Un lot à envoyer, ou null. */
    fun record(leg: Leg?, fix: Fix?, hasGPS: Boolean, now: Date): CrowdProbe? {
        val line = leg?.takeIf { it.kind == Leg.Kind.transit }?.let { CrowdCorrection.lineCode(it.line?.id) }
        if (leg == null || line == null) {
            legID = null
            points = ArrayList()
            lastSent = null
            return null
        }
        if (leg.id != legID) {
            legID = leg.id
            ride = newRide()
            points = ArrayList()
            lastSent = null
        }
        if (fix != null && hasGPS && fix.accuracy <= maxAccuracy && now.timeIntervalSince(fix.at) < 15 &&
            (points.lastOrNull()?.let { fix.at.seconds - it.t >= pointSpacing } ?: true)
        ) {
            points.add(CrowdProbe.Point(fix.at.seconds, fix.coordinate.latitude, fix.coordinate.longitude, fix.accuracy))
        }
        val first = points.firstOrNull() ?: return null
        val last = points.last()
        if (now.timeIntervalSince(lastSent ?: Date.distantPast) < sendEvery) return null
        // Le premier lot montre au moins 10 s de route (le serveur en déduit le sens de marche).
        if (lastSent == null && last.t - first.t < 10) return null
        // Rien de nouveau depuis le dernier lot (sous terre) : on attend.
        if (lastSent != null && points.size < 2) return null
        val probe = CrowdProbe(ride, line, leg.tripName, leg.line?.shortDirection, points.toList())
        // La dernière position reste : le lot suivant part d'elle.
        points = arrayListOf(last)
        lastSent = now
        return probe
    }
}

/** La ponctualité habituelle d'une ligne à un arrêt, pour ce créneau d'une heure, mesurée par le serveur. */
@Serializable
data class Reliability(
    /** Passages mesurés (pondérés : les plus récents comptent plus). */
    val n: Int,
    /** Retard moyen (s). */
    val delay: Int,
    /** Part des passages en retard de 5 min ou plus (0 à 1). */
    val late: Double,
) {
    val isOftenLate: Boolean get() = delay >= 180 || late >= 0.25
    val isDependable: Boolean get() = delay < 60 && late <= 0.05

    /** « D'habitude 4 min de retard à cette heure (23 % de retards de 5 min ou plus) ». */
    val label: String
        get() {
            val minutes = (delay / 60.0).roundToIntSwift()
            val share = (late * 100).roundToIntSwift()
            if (minutes == 0) {
                return if (share >= 5) tr("D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus)", share)
                else tr("D'habitude à l'heure à cette heure-ci")
            }
            return tr("D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus)", minutes, share)
        }

    companion object {
        /** La clé d'une section : sa ligne, son arrêt de montée et l'heure de départ (« C01742|SP:45739@1796112000 »). */
        fun key(leg: Leg): String? {
            if (leg.kind != Leg.Kind.transit) return null
            val line = CrowdCorrection.lineCode(leg.line?.id) ?: return null
            val boarding = leg.boardingStop ?: return null
            val stop = CrowdCorrection.stopKey(boarding.id) ?: return null
            val time = boarding.baseDeparture ?: boarding.departure
            return "$line|$stop@${time.seconds.toLong()}"
        }
    }
}

/** Client du partage à bord (serveur de l'app, jeton de l'app comme pour la carte). */
class CrowdClient(val baseURL: String, token: String?) {
    private val token: String? = token?.takeIf { it.isNotEmpty() }

    /** Envoie les positions de la rame ; une erreur est sans conséquence. */
    suspend fun send(probe: CrowdProbe) {
        val url = Net.url(baseURL, "v1/probes") ?: throw TransitError.NotConfigured
        val (status, _) = Net.send(url, "POST", Http.json.encodeToString(CrowdProbe.serializer(), probe), token)
        if (status !in 200..299) throw TransitError.Server(tr("Position non envoyée"))
    }

    /** Signale l'affluence à bord (sans position). */
    suspend fun report(crowding: CrowdingReport) {
        val url = Net.url(baseURL, "v1/crowding") ?: throw TransitError.NotConfigured
        val (status, _) = Net.send(url, "POST", Http.json.encodeToString(CrowdingReport.serializer(), crowding), token)
        if (status !in 200..299) throw TransitError.Server(tr("Affluence non envoyée"))
    }

    /** La ponctualité habituelle de ces sections (clés de `Reliability.key`), au plus 30. */
    suspend fun reliability(keys: Set<String>): Map<String, Reliability> {
        if (keys.isEmpty()) return emptyMap()
        val url = Net.url(baseURL, "v1/reliability", listOf("keys" to keys.sorted().take(30).joinToString(","))) ?: return emptyMap()
        val (status, body) = Net.send(url, token = token, timeoutSeconds = 4)
        if (status !in 200..299) return emptyMap()
        return runCatching {
            val results = (Http.json.parseToJsonElement(body) as? JsonObject)?.get("results") as? JsonObject ?: return emptyMap()
            results.mapNotNull { (key, value) ->
                runCatching { key to Http.json.decodeFromJsonElement(Reliability.serializer(), value) }.getOrNull()
            }.toMap()
        }.getOrDefault(emptyMap())
    }

    @Serializable
    private data class TracksPayload(val sections: List<RailTrack.Section>)

    /** Le tracé réel de ces sections (au plus 12), dans l'ordre ; null pour une section hors des voies connues. */
    suspend fun tracks(sections: List<RailTrack.Section>): List<List<Coordinate>?> {
        if (sections.isEmpty()) return emptyList()
        val url = Net.url(baseURL, "v1/tracks") ?: throw TransitError.NotConfigured
        val payload = Http.json.encodeToString(TracksPayload.serializer(), TracksPayload(sections))
        val (status, body) = Net.send(url, "POST", payload, token, timeoutSeconds = 4)
        if (status !in 200..299) throw TransitError.Server(tr("Tracés indisponibles"))
        val list = (runCatching { Http.json.parseToJsonElement(body) }.getOrNull() as? JsonObject)?.get("sections") as? JsonArray
            ?: throw TransitError.Decoding
        if (list.size != sections.size) throw TransitError.Decoding
        return list.map { element ->
            val g = (element as? JsonObject)?.get("g") as? JsonArray ?: return@map null
            RailTrack.decode(g.mapNotNull { it.jsonPrimitive.intOrNull })
        }
    }

    /** Les véhicules recalés de ces lignes (au plus 30). */
    suspend fun observed(lines: Set<String>): List<ObservedVehicle> {
        if (lines.isEmpty()) return emptyList()
        val url = Net.url(baseURL, "v1/observed", listOf("lines" to lines.sorted().take(30).joinToString(","))) ?: return emptyList()
        val (status, body) = Net.send(url, token = token, timeoutSeconds = 4)
        if (status !in 200..299) return emptyList()
        return ObservedVehicles.decode(body)
    }
}

/** Les véhicules recalés déjà demandés, gardés 15 s ; après un échec, une minute sans interroger le serveur. */
class ObservedCache {
    private val mutex = Mutex()
    private val entries = HashMap<String, Pair<Date, List<ObservedVehicle>>>()
    private var pausedUntil = Date.distantPast

    suspend fun vehicles(lines: Set<String>, now: Date, fetch: suspend (Set<String>) -> List<ObservedVehicle>): List<ObservedVehicle> {
        if (lines.isEmpty() || now < mutex.withLock { pausedUntil }) return emptyList()
        val key = lines.sorted().joinToString(",")
        mutex.withLock { entries[key] }?.let { if (now.timeIntervalSince(it.first) < 15) return it.second }
        return try {
            val vehicles = fetch(lines)
            mutex.withLock {
                entries[key] = now to vehicles
                if (entries.size > 50) entries.entries.removeAll { now.timeIntervalSince(it.value.first) >= 15 }
            }
            vehicles
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            mutex.withLock { pausedUntil = now + 60.0 }
            emptyList()
        }
    }
}

/** La ponctualité habituelle déjà demandée, gardée une heure ; après un échec, une minute de pause. */
class ReliabilityCache {
    private val mutex = Mutex()
    private val entries = HashMap<String, Pair<Date, Reliability?>>()
    private var pausedUntil = Date.distantPast

    suspend fun values(keys: Set<String>, now: Date, fetch: suspend (Set<String>) -> Map<String, Reliability>): Map<String, Reliability> {
        val missing = mutex.withLock { keys.filter { key -> entries[key]?.let { now.timeIntervalSince(it.first) >= 3600 } ?: true } }
        if (missing.isNotEmpty() && now >= mutex.withLock { pausedUntil }) {
            try {
                val found = fetch(missing.toSet())
                mutex.withLock {
                    for (key in missing) entries[key] = now to found[key]
                    if (entries.size > 2000) entries.entries.removeAll { now.timeIntervalSince(it.value.first) >= 3600 }
                }
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                mutex.withLock { pausedUntil = now + 60.0 }
            }
        }
        return mutex.withLock { keys.mapNotNull { key -> entries[key]?.second?.let { key to it } }.toMap() }
    }
}

/**
 * Un service de transport dont les horaires sont corrigés par les véhicules que des voyageurs à bord ont recalés :
 * prochains passages, arrivées, itinéraires (et donc le guidage).
 */
class CrowdCorrectedService(private val base: TransitService, private val client: CrowdClient) : TransitService {
    private val cache = ObservedCache()
    private val reliabilityCache = ReliabilityCache()
    private val trackCache = RailTrackCache()

    override val isDemo: Boolean get() = base.isDemo

    override suspend fun places(matching: String, near: Coordinate?): List<Place> = base.places(matching, near)

    override suspend fun journeys(request: JourneyRequest): List<Journey> = coroutineScope {
        val journeys = base.journeys(request)
        val corrected = CrowdCorrection.apply(observed(CrowdCorrection.lines(journeys)), journeys)
        // La voie réelle des RER, trains, métros et trams, en même temps que la ponctualité habituelle.
        val tracks = async { railTracks(corrected.flatMap { it.legs }) }
        val reliable = withReliability(corrected)
        val found = tracks.await()
        reliable.map { RailTrack.applying(found, it) }
    }

    override suspend fun railTracks(legs: List<Leg>): Map<String, List<Coordinate>> {
        val sections = legs.mapNotNull { RailTrack.section(it) }
        if (sections.isEmpty()) return emptyMap()
        return trackCache.tracks(sections, Date.now()) { batch -> client.tracks(batch) }
    }

    /** Chaque section en transport reçoit sa ponctualité habituelle. */
    private suspend fun withReliability(journeys: List<Journey>): List<Journey> {
        val keys = journeys.flatMap { it.legs }.mapNotNull { Reliability.key(it) }.toSet()
        if (keys.isEmpty()) return journeys
        val found = reliabilityCache.values(keys, Date.now()) { client.reliability(it) }
        if (found.isEmpty()) return journeys
        return journeys.map { journey ->
            journey.copy(legs = journey.legs.map { leg -> Reliability.key(leg)?.let { leg.copy(reliability = found[it]) } ?: leg })
        }
    }

    override suspend fun departures(stopPointID: String, lineID: String?, count: Int): List<Departure> {
        val departures = base.departures(stopPointID, lineID, count)
        return CrowdCorrection.apply(observed(CrowdCorrection.lines(departures)), departures)
    }

    override suspend fun arrivals(stopPointID: String, lineID: String, count: Int): List<Departure> {
        val arrivals = base.arrivals(stopPointID, lineID, count)
        return CrowdCorrection.apply(observed(CrowdCorrection.lines(arrivals)), arrivals)
    }

    override suspend fun platformHints(stopPointID: String): List<Departure> = base.platformHints(stopPointID)

    override suspend fun passages(stopPointID: String, line: LineInfo, arrivals: Boolean, count: Int): List<Departure> {
        val passages = base.passages(stopPointID, line, arrivals, count)
        return CrowdCorrection.apply(observed(CrowdCorrection.lines(passages)), passages)
    }

    override suspend fun lineStatuses(): List<LineStatus> = base.lineStatuses()

    private suspend fun observed(lines: Set<String>): List<ObservedVehicle> =
        cache.vehicles(lines, Date.now()) { client.observed(it) }
}
