package com.anthoff.ligne.core

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlin.math.max

/**
 * Le tracé réel des sections en métro, RER, train, tram et câble : la voie de la ligne d'un arrêt desservi au suivant,
 * d'après les tracés d'Île-de-France Mobilités (serveur de l'app, « POST /v1/tracks »).
 */
object RailTrack {
    /** Une section à demander : la ligne (« C01727 ») et ses arrêts desservis, dans l'ordre ([lat, lon], au mètre). */
    @Serializable
    data class Section(val line: String, val stops: List<List<Double>>) {
        /** La même ligne et les mêmes arrêts : le même tracé. */
        val key: String get() = line + "|" + stops.joinToString(";") { "${it[0]},${it[1]}" }
    }

    /** Les modes dont la voie est demandée. */
    val modes = setOf(TransitMode.metro, TransitMode.rer, TransitMode.train, TransitMode.tram, TransitMode.cable)
    const val maxStops = 80
    const val batchSize = 12
    /** Un arrêt à plus de cette distance du tracé reçu (m) : ce n'est pas la voie de cette section. */
    const val stopReach = 300.0

    /** La section à demander pour cette étape ; null pour la marche, les bus, ou une ligne sans identifiant d'IDFM. */
    fun section(leg: Leg): Section? {
        val mode = leg.line?.mode ?: return null
        if (leg.kind != Leg.Kind.transit || mode !in modes) return null
        val line = CrowdCorrection.lineCode(leg.line.id) ?: return null
        val stops = leg.stops.mapNotNull { it.coordinate }
        if (stops.size < 2 || stops.size != leg.stops.size || stops.size > maxStops) return null
        return Section(line, stops.map { listOf(rounded(it.latitude), rounded(it.longitude)) })
    }

    /** Les points d'une trajectoire compacte du serveur (« g ») : cent-millièmes de degré, relatifs au précédent. */
    fun decode(geometry: List<Int>): List<Coordinate> {
        val points = ArrayList<Coordinate>(geometry.size / 2)
        var lon = 0
        var lat = 0
        var index = 0
        while (index + 1 < geometry.size) {
            lon += geometry[index]
            lat += geometry[index + 1]
            points.add(Coordinate(lat / 1e5, lon / 1e5))
            index += 2
        }
        return points
    }

    /** Le tracé reçu passe près de chaque arrêt, dans l'ordre, sans grand détour. */
    fun fits(track: List<Coordinate>, leg: Leg): Boolean {
        if (track.size < 2) return false
        val stops = leg.stops.mapNotNull { it.coordinate }
        if (stops.size < 2) return false
        val cumulative = PolylineMath.cumulative(track)
        val length = cumulative.lastOrNull() ?: return false
        if (length <= 0) return false
        var straight = 0.0
        for (i in 1 until stops.size) straight += stops[i - 1].distance(stops[i])
        if (length > straight * 2 + 2000) return false
        var previous = Double.NEGATIVE_INFINITY
        for (stop in stops) {
            val along = PolylineMath.project(stop, track, cumulative)
            val point = PolylineMath.point(track, cumulative, along) ?: return false
            if (point.distance(stop) > stopReach || along < previous - 50) return false
            previous = max(previous, along)
        }
        return true
    }

    /** Le trajet avec la voie réelle de chaque section dont le tracé est connu (`tracks`, par clé de section). */
    fun applying(tracks: Map<String, List<Coordinate>>, journey: Journey): Journey {
        if (tracks.isEmpty()) return journey
        var copy = journey
        for (index in copy.legs.indices) {
            val key = section(copy.legs[index])?.key ?: continue
            val track = tracks[key] ?: continue
            if (track.size < 2 || copy.legs[index].path == track || !fits(track, copy.legs[index])) continue
            copy = copy.withLeg(index) { it.copy(path = track) }
        }
        return copy
    }

    private fun rounded(value: Double): Double = (value * 1e5).roundedSwift() / 1e5
}

/**
 * Les tracés déjà reçus, gardés tant que l'app tourne ; une section sans tracé n'est pas redemandée. Après un échec, le
 * serveur n'est plus interrogé pendant une minute.
 */
class RailTrackCache {
    private val mutex = Mutex()
    private var known = HashMap<String, List<Coordinate>>()
    private var pausedUntil = Date.distantPast

    suspend fun tracks(
        sections: List<RailTrack.Section>, now: Date,
        fetch: suspend (List<RailTrack.Section>) -> List<List<Coordinate>?>,
    ): Map<String, List<Coordinate>> {
        val unique = ArrayList<RailTrack.Section>()
        val seen = HashSet<String>()
        for (section in sections) if (seen.add(section.key)) unique.add(section)
        val missing = mutex.withLock { unique.filter { known[it.key] == null } }
        if (missing.isNotEmpty() && now >= mutex.withLock { pausedUntil }) {
            val batches = missing.chunked(RailTrack.batchSize)
            val replies = coroutineScope {
                batches.map { batch -> async { batch to runCatching { fetch(batch) }.getOrNull() } }.awaitAll()
            }
            mutex.withLock {
                for ((batch, results) in replies) {
                    if (results == null) {
                        pausedUntil = now + 60.0
                        continue
                    }
                    for ((section, track) in batch.zip(results)) known[section.key] = track ?: emptyList()
                }
                if (known.size > 500) known = HashMap(known.filterKeys { it in seen })
            }
        }
        return mutex.withLock {
            unique.mapNotNull { section -> known[section.key]?.takeIf { it.size >= 2 }?.let { section.key to it } }.toMap()
        }
    }
}
