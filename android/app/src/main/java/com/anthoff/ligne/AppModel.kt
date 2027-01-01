package com.anthoff.ligne

import android.app.Application
import com.anthoff.ligne.account.AndroidAccount
import com.anthoff.ligne.account.SessionVault
import kotlinx.coroutines.cancel
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.core.CrowdClient
import com.anthoff.ligne.core.CrowdCorrectedService
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.DemoService
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.core.JourneyVariety
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.LineStatus
import com.anthoff.ligne.core.MyLines
import com.anthoff.ligne.core.Net
import com.anthoff.ligne.core.Place
import com.anthoff.ligne.core.PrimClient
import com.anthoff.ligne.core.TrafficFeed
import com.anthoff.ligne.core.TrafficRow
import com.anthoff.ligne.core.TransitError
import com.anthoff.ligne.core.TransitService
import com.anthoff.ligne.core.TripAlerts
import com.anthoff.ligne.core.VehicleClient
import com.anthoff.ligne.core.naming
import com.anthoff.ligne.core.tr
import com.anthoff.ligne.data.FavoritePlace
import com.anthoff.ligne.data.Store
import com.anthoff.ligne.data.TripHistory
import com.anthoff.ligne.guidance.GuidanceSession
import com.anthoff.ligne.guidance.Reminders
import com.anthoff.ligne.location.LocationService
import com.anthoff.ligne.map.LiveMapStore
import com.anthoff.ligne.ui.Toasts
import com.anthoff.ligne.ui.t
import com.anthoff.ligne.voice.VoiceGuide
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer

/** Où en est un chargement : rien, en cours, fini, ou raté (avec le message à montrer). */
sealed class LoadState {
    object Idle : LoadState()
    object Loading : LoadState()
    object Loaded : LoadState()
    data class Failed(val message: String) : LoadState()

    val isLoading: Boolean get() = this == Loading
    val errorMessage: String? get() = (this as? Failed)?.message
}

enum class JourneySort(val key: String) {
    fastest("Plus rapide"), lessWalking("Moins de marche"), fewerTransfers("Moins de changements");

    val title: String get() = t(key)
}

/** Les deux lieux fixes du voyageur. */
enum class PlaceField { origin, destination, home, work, favorite }

/** État partagé de l'app : recherche, résultats, favoris, trafic et guidage en cours (le même rôle que sur l'iPhone). */
class AppModel(val app: Application) {
    val config = AppConfig.load()
    private val session = SessionVault.read(app)
    val store = Store(app, session?.suffix.orEmpty())
    val liveMap = LiveMapStore(store, config.accountURL?.let { VehicleClient(it, config.proxyToken) })
    val location = LocationService(app)
    val voice = VoiceGuide(app)
    val history = TripHistory(app, session?.suffix.orEmpty())
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    var service by mutableStateOf<TransitService>(makeService(config))
        private set
    var introduction by mutableStateOf(!store.bool("accueil.vu") && session == null && store.prefs.all.isEmpty())
    var news by mutableStateOf(false)
    val usage = com.anthoff.ligne.settings.Usage(store)
    var effects by mutableStateOf(store.string("effets") ?: "auto")
    var batterySaver by mutableStateOf(app.getSystemService(android.os.PowerManager::class.java).isPowerSaveMode)
    val reducedEffects get() = effects == "light" || (effects == "auto" && batterySaver) ||
        !android.animation.ValueAnimator.areAnimatorsEnabled()
    var haptics by mutableStateOf(store.bool("vibrations", true))
    var shareRide by mutableStateOf(store.bool("partage.rame"))
    fun toggleDemo(demo: Boolean) {
        if (guidance != null) return
        service = if (demo) DemoService() else makeService(config)
        updates?.configure()
        journeys = emptyList()
        journeyLoad = LoadState.Idle
        destination = null
        origin = null
        statuses = emptyList()
        trafficFeed = null
        trafficUpdated = null
        trafficFeedFetchedAt = null
        refreshTrafficSoon()
    }
    val isDemo: Boolean get() = service.isDemo

    // Recherche

    /** null : la position actuelle. */
    var origin by mutableStateOf<Place?>(null)
    private var destinationState by mutableStateOf<Place?>(null)
    var destination: Place?
        get() = destinationState
        set(value) {
            // Nouvelle destination : on repart sans ligne évitée.
            if (value?.id != destinationState?.id) avoidedLines = emptyList()
            destinationState = value
        }

    /** null : maintenant. */
    var date by mutableStateOf<Date?>(null)
    var timeMode by mutableStateOf(JourneyRequest.TimeMode.departure)

    /** Itinéraires sans escaliers (fauteuil, poussette, valise) : mémorisé, respecté dans tous les calculs. */
    private var wheelchairState by mutableStateOf(store.bool(KEY_WHEELCHAIR))
    var wheelchair: Boolean
        get() = wheelchairState
        set(value) {
            wheelchairState = value
            store.setBool(KEY_WHEELCHAIR, value)
        }

    /** Plan B : lignes évitées dans la recherche en cours (interrompues ou perturbées). */
    var avoidedLines by mutableStateOf<List<LineInfo>>(emptyList())

    // Résultats

    var journeys by mutableStateOf<List<Journey>>(emptyList())
        private set
    var journeyLoad by mutableStateOf<LoadState>(LoadState.Idle)
        private set
    var isLoadingMore by mutableStateOf(false)
        private set
    private var lastSearchOrigin: Place? = null
    var journeyError by mutableStateOf<TransitError?>(null)
        private set
    var sort by mutableStateOf(JourneySort.fastest)
    var selectedJourneyID by mutableStateOf<String?>(null)

    /** Demande d'ouvrir les résultats (une recherche lancée d'ailleurs que l'accueil). */
    var resultsRequest by mutableIntStateOf(0)
        private set

    // Trafic

    var statuses by mutableStateOf<List<LineStatus>>(emptyList())
        private set
    var trafficLoad by mutableStateOf<LoadState>(LoadState.Idle)
        private set
    var trafficUpdated by mutableStateOf<Date?>(null)
        private set

    /** L'info trafic de toutes les lignes, bus compris (serveur de l'app) : complète l'état officiel des lignes. */
    var trafficFeed by mutableStateOf<TrafficFeed?>(null)
        private set
    private var trafficFeedFetchedAt: Date? = null

    // Favoris et lieux récents

    private var homeState by mutableStateOf(store.load(KEY_HOME, Place.serializer()))
    var home: Place?
        get() = homeState
        set(value) {
            homeState = value
            store.save(KEY_HOME, value, Place.serializer())
        }
    private var workState by mutableStateOf(store.load(KEY_WORK, Place.serializer()))
    var work: Place?
        get() = workState
        set(value) {
            workState = value
            store.save(KEY_WORK, value, Place.serializer())
        }
    var favorites by mutableStateOf(store.load(KEY_FAVORITES, ListSerializer(FavoritePlace.serializer())) ?: emptyList())
        private set
    var recents by mutableStateOf(store.load(KEY_RECENTS, ListSerializer(Place.serializer())) ?: emptyList())
        private set

    // Guidage

    var guidance by mutableStateOf<GuidanceSession?>(null)
        private set

    /** Faux quand le guidage est réduit : le trajet continue, une barre en bas permet d'y revenir. */
    var isGuidanceExpanded by mutableStateOf(true)

    /** Où l'on était à la fin du dernier guidage (gare estimée), pour repartir de là sans GPS. */
    private var lastTripPlace: Pair<Place, Date>? = null

    /** Partage à bord et horaires corrigés par les voyageurs : le serveur de l'app. */
    val crowdClient: CrowdClient? get() = makeCrowdClient(config)
    val preferences = com.anthoff.ligne.account.TravelPreferences(store)
    internal val archive = com.anthoff.ligne.guidance.RideArchive(app, session?.suffix.orEmpty())
    val account = AndroidAccount(this, session)
    internal val updates = if (BuildConfig.BUILD_TYPE == "prive")
        com.anthoff.ligne.updates.PrivateUpdates(this, session) else null
    val community = com.anthoff.ligne.traffic.Community(this)
    var alertPolling by mutableStateOf(store.bool("alertes.fond"))
    var showAlerts by mutableStateOf(false)
    var showProfile by mutableStateOf(false)
    var showPass by mutableStateOf(false)
    var calendarEnabled by mutableStateOf(store.bool("agenda.actif"))
    var mapFocus by mutableStateOf<com.anthoff.ligne.core.Coordinate?>(null)
    var showMap by mutableStateOf(false)
    var detailRequest by mutableStateOf<Journey?>(null)
    fun focusMap(point: com.anthoff.ligne.core.Coordinate) {
        mapFocus = point
        showMap = true
    }

    fun showRoute(route: Journey) {
        origin = route.origin?.takeUnless { it.kind == Place.Kind.currentLocation }
        destination = route.destination
        journeys = listOf(route)
        lastSearchOrigin = route.origin
        selectedJourneyID = route.id
        journeyLoad = LoadState.Loaded
        detailRequest = route
    }

    fun receiveFavorites(places: List<FavoritePlace>) {
        favorites = places
        saveFavorites()
    }

    fun close() {
        guidance?.stop()
        voice.close()
        location.stop()
        scope.cancel()
        updates?.close()
    }

    // Départ

    /** Le départ réel : le lieu choisi, sinon la position GPS ; sans GPS, la gare du dernier trajet, puis une position approximative. */
    val resolvedOrigin: Place?
        get() {
            origin?.let { return it }
            location.coordinate?.let { return Place.currentLocation(it) }
            estimatedOrigin?.let { return it }
            location.approximateCoordinate?.let { return Place.currentLocation(it) }
            return if (isDemo) DemoService.oberkampf else null
        }

    private val estimatedOrigin: Place?
        get() {
            guidance?.let { session -> if (!isDemo) session.estimatedPlace?.let { return it } }
            val last = lastTripPlace ?: return null
            return if (Date.now().timeIntervalSince(last.second) < 1200) last.first else null
        }

    val originLabel: String
        get() {
            origin?.let { return it.label }
            if (isDemo && location.coordinate == null) return t("Ma position · Oberkampf (démo)")
            if (location.coordinate == null) {
                estimatedOrigin?.let { return t("Ma position · %@", LigneFormat.shortName(it.name)) }
            }
            return if (location.isDenied) t("Choisir un point de départ") else t("Ma position")
        }

    val sortedJourneys: List<Journey>
        get() = when (sort) {
            JourneySort.fastest -> journeys.sortedBy { it.arrival }
            JourneySort.lessWalking -> journeys.sortedWith(compareBy<Journey> { it.walkingDuration }.thenBy { it.arrival })
            JourneySort.fewerTransfers -> journeys.sortedWith(compareBy<Journey> { it.transfers }.thenBy { it.arrival })
        }

    val selectedJourney: Journey?
        get() = sortedJourneys.firstOrNull { it.id == selectedJourneyID } ?: sortedJourneys.firstOrNull()

    /** L'état des lignes tel qu'affiché : l'info trafic d'abord (plus fraîche), l'état officiel sinon. */
    val shownStatuses: List<LineStatus> get() = TrafficRow.merged(statuses, trafficFeed)

    val worstStatuses: List<LineStatus>
        get() = shownStatuses.filter { it.level != com.anthoff.ligne.core.TrafficLevel.normal }.sortedByDescending { it.level.raw }

    /** Les lignes du voyageur : les plus prises lors de ses trajets des trois derniers mois. */
    val myLines: List<LineInfo> get() = MyLines.from(history.trips, Date.now())

    // Actions

    fun swapPlaces() {
        val currentOrigin = origin ?: location.coordinate?.let { Place.currentLocation(it) }
        origin = destination
        destination = currentOrigin
    }

    var offline by mutableStateOf(false)
    private var revision = 0

    fun search(keepSelection: Boolean = false) {
        scope.launch { searchJourneys(keepSelection) }
    }

    suspend fun searchJourneys(keepSelection: Boolean = false) {
        val previous = selectedJourney.takeIf { keepSelection }
        val requestId = ++revision
        isLoadingMore = false
        journeyError = null
        val to = destination ?: run {
            journeyLoad = LoadState.Failed(t("Choisissez une destination."))
            return
        }
        journeyLoad = LoadState.Loading
        var start = resolvedOrigin
        if (start == null && location.isAuthorized) {
            // Pas encore de position : on la demande et on l'attend quelques secondes.
            location.start(precise = location.isPrecise)
            location.waitForCoordinate()?.let { start = Place.currentLocation(it) }
        }
        if (requestId != revision) return
        val from = start ?: run {
            journeyLoad = LoadState.Failed(
                if (location.isAuthorized) t("Position introuvable pour l'instant (sous terre ?). Choisissez un point de départ, par exemple votre station.")
                else t("Activez la localisation ou choisissez un point de départ."),
            )
            return
        }
        try {
            val request = JourneyRequest(
                from = from, to = to, date = date, timeMode = timeMode, wheelchair = wheelchair,
                avoidLines = avoidedLines.mapNotNull { it.id }, variety = true,
            )
            // L'info trafic sert au plan B (« éviter cette ligne ») : relue si elle date.
            if (Date.now().timeIntervalSince(trafficUpdated ?: Date.distantPast) > 600) scope.launch { refreshTraffic() }
            val found = service.journeys(request).map { it.naming(from, to) }
            if (requestId != revision) return
            if (found.isEmpty()) throw TransitError.NoSolution
            journeys = found
            lastSearchOrigin = from
            selectedJourneyID = previous?.let { route ->
                found.firstOrNull { it.id == route.id } ?: found.filter { candidate ->
                    candidate.lines.map { it.id ?: it.code } == route.lines.map { it.id ?: it.code }
                }.minByOrNull { kotlin.math.abs(it.departure - route.departure) }
            }?.id ?: sortedJourneys.firstOrNull()?.id
            journeyLoad = LoadState.Loaded
            remember(to)
        } catch (error: Exception) {
            if (requestId != revision || error is kotlinx.coroutines.CancellationException) return
            journeys = emptyList()
            journeyError = error as? TransitError ?: TransitError.Network
            journeyLoad = LoadState.Failed(message(error))
        }
    }

    /** « Plus tard » (« Plus tôt » pour une arrivée) : la même recherche juste après le dernier départ proposé. */
    fun searchMore() {
        val to = destination ?: return
        val from = lastSearchOrigin ?: resolvedOrigin ?: return
        if (isLoadingMore || journeyLoad != LoadState.Loaded || journeys.isEmpty()) return
        val at = if (timeMode == JourneyRequest.TimeMode.arrival) {
            journeys.minOf { it.arrival.seconds }.let { Date(it - 60) }
        } else {
            journeys.maxOf { it.departure.seconds }.let { Date(it + 60) }
        }
        val requestId = revision
        isLoadingMore = true
        scope.launch {
            try {
                val request = JourneyRequest(
                    from = from, to = to, date = at, timeMode = timeMode, wheelchair = wheelchair,
                    avoidLines = avoidedLines.mapNotNull { it.id }, variety = true,
                )
                val found = runCatching { service.journeys(request) }.getOrNull() ?: return@launch
                if (requestId != revision) return@launch
                val named = found.map { it.naming(from, to) }
                journeys = JourneyVariety.merge(listOf(journeys, named), limit = 48)
            } finally {
                if (requestId == revision) isLoadingMore = false
            }
        }
    }

    // Plan B

    /** Les lignes des itinéraires proposés qui sont interrompues ou perturbées en ce moment, pas encore évitées. */
    val disruptedLinesInResults: List<LineStatus>
        get() {
            val lines = journeys.flatMap { it.lines }
            return worstStatuses.filter { status ->
                lines.any { sameLine(it, status.line) } && avoidedLines.none { sameLine(it, status.line) }
            }
        }

    fun planB(line: LineInfo) {
        if (destination == null) return
        resultsRequest++
        avoid(line)
    }

    fun avoid(line: LineInfo) {
        if (avoidedLines.none { sameLine(it, line) }) avoidedLines = avoidedLines + line
        search()
    }

    fun stopAvoiding(line: LineInfo) {
        avoidedLines = avoidedLines.filterNot { sameLine(it, line) }
        search()
    }

    // Trafic

    /** L'info trafic de toutes les lignes : relue au plus une fois par minute (le serveur la relit toutes les 2 min). */
    suspend fun refreshTrafficFeed(force: Boolean = false) {
        if (isDemo) return
        val base = config.accountURL ?: return
        val fetched = trafficFeedFetchedAt
        if (!force && fetched != null && Date.now().timeIntervalSince(fetched) < 60) return
        trafficFeedFetchedAt = Date.now()
        val url = Net.url(base, "v1/traffic") ?: return
        val feed = runCatching {
            val (status, body) = Net.send(url, timeoutSeconds = 12)
            if (status == 200) TrafficFeed.decode(body) else null
        }.getOrNull()
        if (feed != null) trafficFeed = feed
    }

    /** Pendant le guidage : l'info trafic de toutes les lignes, relue si elle date (rien en démo). */
    suspend fun currentTrafficFeed(): TrafficFeed? {
        if (isDemo) return null
        refreshTrafficFeed()
        return trafficFeed
    }

    suspend fun refreshTraffic() {
        if (trafficLoad.isLoading) return
        trafficLoad = LoadState.Loading
        try {
            statuses = service.lineStatuses()
            trafficUpdated = Date.now()
            trafficLoad = LoadState.Loaded
        } catch (error: Exception) {
            trafficLoad = LoadState.Failed(message(error))
        }
        refreshTrafficFeed()
    }

    fun refreshTrafficSoon() {
        scope.launch { refreshTraffic() }
    }

    // Guidage

    fun resumeIfNeeded() {
        if (guidance != null || isDemo) return
        val ride = store.load("guidage.enCours", com.anthoff.ligne.core.ActiveRide.serializer()) ?: return
        if (!ride.resumable(Date.now())) {
            store.setString("guidage.enCours", null)
            return
        }
        startGuidance(ride.journey, ride)
    }

    fun startGuidance(journey: Journey, resume: com.anthoff.ligne.core.ActiveRide? = null) {
        guidance?.stop()
        val session = GuidanceSession(journey, this, resume)
        session.onEnded = {
            if (guidance === session) endGuidance(session)
        }
        guidance = session
        isGuidanceExpanded = true
        session.start()
    }

    /** `undoable` : « Reprendre » pendant quelques secondes, au cas où (le même trajet repart). */
    fun stopGuidance(undoable: Boolean = false) {
        val session = guidance ?: return
        val journey = session.journey
        val arrived = session.hasArrived
        session.stop()
        endGuidance(session)
        if (!undoable || arrived) return
        Toasts.show(t("Guidage arrêté"), action = t("Reprendre")) {
            if (guidance == null) startGuidance(journey)
        }
    }

    private fun endGuidance(session: GuidanceSession) {
        session.estimatedPlace?.let { lastTripPlace = it to Date.now() }
        if (guidance === session) guidance = null
        isGuidanceExpanded = true
    }

    fun minimizeGuidance() {
        if (guidance != null) isGuidanceExpanded = false
    }

    fun expandGuidance() {
        if (guidance != null) isGuidanceExpanded = true
    }

    /** « Pars maintenant » : rappel 2 minutes avant l'heure de départ du trajet. */
    fun scheduleLeaveReminder(journey: Journey): String {
        val alert = TripAlerts.leaveNow(journey)
        if (alert == null || alert.date.timeIntervalSince(Date.now()) <= 30) return t("Départ trop proche pour un rappel.")
        if (!Reminders.canNotify(app)) return t("Autorisez les notifications de Mon Réseau IDF dans les réglages du téléphone.")
        Reminders.schedule(app, alert)
        return t("Rappel à %@", LigneFormat.time(alert.date))
    }

    // Lieux

    fun remember(place: Place) {
        if (place.kind == Place.Kind.currentLocation) return
        recents = (listOf(place) + recents.filterNot { it.id == place.id }).take(8)
        store.save(KEY_RECENTS, recents, ListSerializer(Place.serializer()))
    }

    fun clearRecents() {
        recents = emptyList()
        store.save(KEY_RECENTS, null, ListSerializer(Place.serializer()))
    }

    fun addFavorite(place: Place, name: String? = null) {
        if (place.kind == Place.Kind.currentLocation) return
        favorites = favorites + FavoritePlace(name = name ?: LigneFormat.shortName(place.name), place = place)
        saveFavorites()
    }

    fun renameFavorite(favorite: FavoritePlace, name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        favorites = favorites.map { if (it.id == favorite.id) it.copy(name = trimmed) else it }
        saveFavorites()
    }

    /** Retiré tout de suite, avec « Annuler » quelques secondes : il revient à sa place. */
    fun removeFavorite(favorite: FavoritePlace) {
        val index = favorites.indexOfFirst { it.id == favorite.id }
        favorites = favorites.filterNot { it.id == favorite.id }
        saveFavorites()
        Toasts.show(t("« %@ » retiré des favoris", favorite.name), action = t("Annuler")) {
            if (favorites.none { it.id == favorite.id }) {
                val list = favorites.toMutableList()
                list.add(index.coerceIn(0, list.size), favorite)
                favorites = list
                saveFavorites()
            }
        }
    }

    fun clearPlace(field: PlaceField) {
        when (field) {
            PlaceField.home -> {
                val old = home ?: return
                home = null
                Toasts.show(t("Maison retirée"), action = t("Annuler")) { if (home == null) home = old }
            }
            PlaceField.work -> {
                val old = work ?: return
                work = null
                Toasts.show(t("Travail retiré"), action = t("Annuler")) { if (work == null) work = old }
            }
            else -> Unit
        }
    }

    /** Ouvre les résultats d'une recherche lancée hors de l'accueil (favori touché, trajet refait). */
    fun searchTo(place: Place, from: Place? = null) {
        origin = from
        destination = place
        date = null
        timeMode = JourneyRequest.TimeMode.departure
        resultsRequest += 1
        search()
    }

    /** « Refaire ce trajet » : la destination d'un trajet passé, retrouvée par son nom (la gare d'abord). */
    fun searchTo(name: String) {
        scope.launch {
            val found = runCatching { service.places(name, location.coordinate) }.getOrNull() ?: emptyList()
            val place = found.firstOrNull { it.kind == Place.Kind.stopArea } ?: found.firstOrNull()
            if (place == null) {
                Toasts.show(t("Aucun lieu trouvé."))
                return@launch
            }
            searchTo(place)
        }
    }

    private fun saveFavorites() = store.save(KEY_FAVORITES, favorites, ListSerializer(FavoritePlace.serializer()))

    companion object {
        private const val KEY_WHEELCHAIR = "search.wheelchair"
        private const val KEY_HOME = "favorite.home"
        private const val KEY_WORK = "favorite.work"
        private const val KEY_FAVORITES = "favorites.places"
        private const val KEY_RECENTS = "recents"

        fun sameLine(a: LineInfo, b: LineInfo): Boolean =
            (a.id != null && a.id == b.id) || (a.mode == b.mode && a.code == b.code && a.code.isNotEmpty())

        /** Le message d'une erreur, dans la langue choisie maintenant (celui de l'erreur date de sa création). */
        fun message(error: Throwable): String = when (error) {
            TransitError.NotConfigured -> tr("Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo.")
            TransitError.NoSolution -> tr("Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci.")
            TransitError.Quota -> tr("Le service est très demandé en ce moment. Réessayez dans quelques minutes.")
            TransitError.Unauthorized -> tr("Le relais refuse la connexion. Vérifiez le jeton de l'app.")
            TransitError.Decoding -> tr("La réponse de PRIM est illisible. Réessayez plus tard.")
            is TransitError.Server -> error.text
            else -> tr("Pas de connexion. Vérifiez le réseau et réessayez.")
        }

        private fun makeCrowdClient(config: AppConfig): CrowdClient? {
            val url = config.accountURL ?: return null
            if (config.proxyToken == null) return null
            return CrowdClient(url, config.proxyToken)
        }

        private fun makeService(config: AppConfig): TransitService {
            val url = config.proxyURL ?: return DemoService()
            val prim = PrimClient(url, config.proxyToken)
            // Les horaires corrigés par les véhicules que des voyageurs à bord ont recalés (GPS).
            val crowd = makeCrowdClient(config) ?: return prim
            return CrowdCorrectedService(prim, crowd)
        }
    }
}
