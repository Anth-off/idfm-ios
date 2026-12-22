package com.anthoff.ligne.map

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DirectionsBus
import androidx.compose.material.icons.rounded.Subway
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material.icons.rounded.Tram
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LiveBox
import com.anthoff.ligne.core.LiveMapPolicy
import com.anthoff.ligne.core.LiveTrack
import com.anthoff.ligne.core.LiveVehicles
import com.anthoff.ligne.core.TransitError
import com.anthoff.ligne.core.VehicleClient
import com.anthoff.ligne.data.Store
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.IOException

/** Les modes que l'on peut afficher sur la carte en temps réel. */
enum class LiveMapFilter(val key: String) {
    metro("metro"), rer("rer"), tram("tram"), bus("bus");

    val title: String
        get() = when (this) {
            metro -> t("Métro")
            rer -> t("RER · Train")
            tram -> t("Tram")
            bus -> t("Bus")
        }

    val icon: ImageVector
        get() = when (this) {
            metro -> Icons.Rounded.Subway
            rer -> Icons.Rounded.Train
            tram -> Icons.Rounded.Tram
            bus -> Icons.Rounded.DirectionsBus
        }
}

/** Ce que la carte suit : votre position, ou le véhicule dont la fiche est ouverte. */
sealed interface LiveMapFollow {
    data object User : LiveMapFollow
    data class Vehicle(val id: String) : LiveMapFollow
}

/**
 * La zone de la carte à l'écran, pour le serveur : son centre, la taille de la zone (degrés) et l'échelle de la carte
 * (sa largeur vue d'aplomb, en degrés de longitude), qui décide des bus.
 */
data class LiveMapRegion(val center: Coordinate, val latitudeSpan: Double, val longitudeSpan: Double, val scaleSpan: Double)

sealed interface LiveMapStatus {
    data object Idle : LiveMapStatus
    data object Loading : LiveMapStatus
    data class Live(val count: Int, val truncated: Boolean) : LiveMapStatus
    data class Failed(val message: String) : LiveMapStatus
    data object Unavailable : LiveMapStatus
}

/**
 * L'état de la carte en temps réel (comme sur iPhone) : la zone affichée, les modes choisis et la dernière réponse du
 * serveur. Le serveur n'est interrogé que pendant que la carte est à l'écran : toutes les 30 s (15 s avec la fiche
 * d'un véhicule ouverte), et quand la zone change.
 */
class LiveMapStore(private val store: Store, val client: VehicleClient?) {
    var relief by mutableStateOf(store.bool("carte.relief", true))
    var weather by mutableStateOf(store.bool("carte.meteo", true))
    var light by mutableStateOf(store.string("carte.lumiere") ?: "auto")

    private data class Query(val box: LiveBox, val modes: Set<String>, val date: Date, val truncated: Boolean)
    private data class Flight(val box: LiveBox, val modes: Set<String>, val sequence: Int)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** La dernière réponse ; `generation` change à chaque nouvelle réponse, et la carte l'applique alors. */
    var response by mutableStateOf(LiveVehicles.empty)
        private set
    var generation by mutableIntStateOf(0)
        private set
    var status by mutableStateOf<LiveMapStatus>(if (client == null) LiveMapStatus.Unavailable else LiveMapStatus.Idle)
        private set
    /** Bus choisis, mais carte trop large pour les montrer (des milliers de véhicules). */
    var busesNeedZoom by mutableStateOf(false)
        private set
    var selected by mutableStateOf(loadModes())
        private set

    /** La carte à l'écran et l'app au premier plan. */
    var isActive = false
        private set
    /** Le véhicule dont la fiche est ouverte : chaque réponse du serveur le contient, même hors de la zone. */
    private var opened: String? = null
    var region: LiveMapRegion? = null
        private set
    private var lastQuery: Query? = null
    private var pending: Job? = null
    private var sequence = 0
    private var inFlight: Flight? = null

    fun setActive(active: Boolean) {
        isActive = active
        if (!active) pending?.cancel()
    }

    fun toggle(filter: LiveMapFilter) {
        selected = if (filter.key in selected) selected - filter.key else selected + filter.key
        store.setString(MODES_KEY, selected.sorted().joinToString(","))
        scheduleRefresh(force = true, delayMillis = 0)
    }

    /** Appelé par la carte à la fin de chaque déplacement. */
    fun regionChanged(region: LiveMapRegion) {
        this.region = region
        // Le nombre affiché suit la carte tout de suite (après un zoom, la réponse couvre encore l'ancienne zone).
        (status as? LiveMapStatus.Live)?.let { live ->
            val count = visibleCount(response, region)
            if (count != live.count) status = LiveMapStatus.Live(count, live.truncated)
        }
        // Une demande en cours couvre déjà cette zone : la laisser aboutir.
        inFlight?.let { flight ->
            if (flight.sequence == sequence) {
                val modes = LiveMapPolicy.modes(selected, region.scaleSpan)
                if (flight.modes == modes && flight.box.contains(visibleBox(region))) return
            }
        }
        scheduleRefresh(force = false, delayMillis = 350)
    }

    /** Tant que la carte est à l'écran : une réponse fraîche toutes les 30 s ; toutes les 15 s, fiche ouverte. */
    suspend fun run() {
        while (true) {
            refresh(force = true)
            val interval = if (opened == null) LiveMapPolicy.refreshInterval else LiveMapPolicy.openedRefreshInterval
            delay((interval * 1000).toLong())
        }
    }

    fun retry() = scheduleRefresh(force = true, delayMillis = 0)

    /** Fiche ouverte (ou fermée) : sa position fraîche tout de suite, de la même réponse que sa fiche. */
    fun vehicleOpened(id: String?) {
        if (opened == id) return
        opened = id
        if (id != null) scheduleRefresh(force = true, delayMillis = 0)
    }

    private fun scheduleRefresh(force: Boolean, delayMillis: Long) {
        pending?.cancel()
        pending = scope.launch {
            if (delayMillis > 0) delay(delayMillis)
            refresh(force)
        }
    }

    private suspend fun refresh(force: Boolean) {
        val client = client ?: return
        val region = region ?: return
        if (!isActive) return
        val modes = LiveMapPolicy.modes(selected, region.scaleSpan)
        busesNeedZoom = "bus" in selected && "bus" !in modes
        if (modes.isEmpty()) {
            sequence += 1
            lastQuery = null
            publish(LiveVehicles.empty)
            status = LiveMapStatus.Idle
            return
        }
        val visible = visibleBox(region)
        // La zone visible est déjà couverte par une réponse récente et complète : rien à demander.
        val last = lastQuery
        if (!force && last != null && last.modes == modes && !last.truncated && last.box.contains(visible) &&
            Date.now().timeIntervalSince(last.date) < LiveMapPolicy.refreshInterval
        ) return
        val box = LiveMapPolicy.box(region.center.latitude, region.center.longitude, region.latitudeSpan, region.longitudeSpan)
        sequence += 1
        val request = sequence
        inFlight = Flight(box, modes, request)
        if (status !is LiveMapStatus.Live) status = LiveMapStatus.Loading
        try {
            val fresh = client.vehicles(box, modes, LiveMapPolicy.limit(modes), including = opened)
            if (request != sequence) return
            lastQuery = Query(box, modes, Date.now(), fresh.truncated)
            publish(fresh)
            // La zone a pu bouger pendant la demande : compter dans celle affichée maintenant.
            status = LiveMapStatus.Live(visibleCount(fresh, this.region ?: region), fresh.truncated)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            // Une demande remplacée par une plus récente n'est pas une panne.
            if (request != sequence) return
            status = LiveMapStatus.Failed(
                when (error) {
                    is TransitError, is IOException -> AppModel.message(error)
                    else -> t("La carte en temps réel est indisponible pour le moment.")
                },
            )
        } finally {
            if (inFlight?.sequence == request) inFlight = null
        }
    }

    private fun publish(fresh: LiveVehicles) {
        response = fresh
        generation += 1
    }

    private fun loadModes(): Set<String> {
        val saved = store.string(MODES_KEY) ?: return LiveMapFilter.entries.map { it.key }.toSet()
        return saved.split(",").filter { it.isNotEmpty() }.toSet()
    }

    companion object {
        private const val MODES_KEY = "liveMap.modes"

        private fun visibleBox(region: LiveMapRegion): LiveBox =
            LiveMapPolicy.box(region.center.latitude, region.center.longitude, region.latitudeSpan, region.longitudeSpan, margin = 0.0)

        /** Les véhicules de la réponse qui sont maintenant dans la partie visible de la carte. */
        fun visibleCount(response: LiveVehicles, region: LiveMapRegion, now: Date = Date.now()): Int {
            val visible = visibleBox(region)
            return response.vehicles.count { vehicle ->
                val position = LiveTrack(vehicle, response.step).position(now) ?: return@count false
                position.longitude >= visible.west && position.longitude <= visible.east &&
                    position.latitude >= visible.south && position.latitude <= visible.north
            }
        }
    }
}
