package com.anthoff.ligne.guidance

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.core.BoardingInfo
import com.anthoff.ligne.core.BoardingGuard
import com.anthoff.ligne.core.OnBoard
import com.anthoff.ligne.core.Stillness
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.departed
import com.anthoff.ligne.core.Continuation
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.Departure
import com.anthoff.ligne.core.GuidanceLifetime
import com.anthoff.ligne.core.GuidanceProjection
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.core.Leg
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.Missed
import com.anthoff.ligne.core.Place
import com.anthoff.ligne.core.Platforms
import com.anthoff.ligne.core.Realtime
import com.anthoff.ligne.core.TimeInterval
import com.anthoff.ligne.core.TransitError
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.core.TripAlerts
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.core.TripProgress.Phase
import com.anthoff.ligne.core.TripRecord
import com.anthoff.ligne.core.TripTexts
import com.anthoff.ligne.core.TripTracker
import com.anthoff.ligne.core.VoiceScript
import com.anthoff.ligne.core.alightedManually
import com.anthoff.ligne.core.boardedManually
import com.anthoff.ligne.core.boardingRetimed
import com.anthoff.ligne.core.correctionSection
import com.anthoff.ligne.core.holdingRide
import com.anthoff.ligne.core.naming
import com.anthoff.ligne.core.readyTime
import com.anthoff.ligne.core.withRideForecast
import com.anthoff.ligne.location.Fix
import com.anthoff.ligne.ui.t
import com.anthoff.ligne.ui.ts
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * Un trajet guidé, seconde par seconde : où l'on en est (horaires, GPS, temps réel), ce qu'il faut annoncer, les alertes
 * avant la descente, la notification du trajet et l'enregistrement dans « Mes trajets ». Les capteurs prennent le
 * relais du GPS sous terre. Les gestes de confirmation restent prioritaires.
 */
class GuidanceSession(initial: Journey, private val model: AppModel, resume: ActiveRide? = null) {
    private val context: Context = model.app
    private val resumed = resume != null
    private var logging = false
    private var lastJournalSample = Date.distantPast
    private var journalState: String? = null
    internal val diagnostics = RideDiagnostics(model, this)
    private val sensors = RideSensors(context, diagnostics)
    private val guard = BoardingGuard()
    private val projection = GuidanceProjection()
    private val tunnel = com.anthoff.ligne.core.TunnelPower()
    var gpsSaving by mutableStateOf(false)
        private set
    internal val stepsAllowed get() = sensors.stepsAllowed
    internal fun recordingChanged(enabled: Boolean) {
        if (isDemo) return
        if (enabled && !runningSensors) {
            sensors.start()
            runningSensors = true
        }
        sensors.recording(enabled)
        if (enabled) {
            gpsSaving = false
            if (model.location.isAuthorized) model.location.start(precise = true)
        } else if (hasArrived || stopped) {
            sensors.stop()
            runningSensors = false
            model.location.stop()
        }
    }

    private val dock = StationGuidance()
    var stopState by mutableStateOf<StopState>(StopState.Moving)
        private set
    val sharing = TripSharing(model, this)

    var journey by mutableStateOf(initial)
        private set
    var now by mutableStateOf(Date.now())
        private set
    private val boardedLegs = resume?.boarded?.toMutableSet() ?: mutableSetOf()
    private var rejectedAt = Date.distantPast
    private fun progressAt(time: Date, fix: Fix? = null): TripProgress =
        TripTracker.progress(journey, time, fix?.coordinate, fix?.accuracy, if (isDemo) null else boardedLegs)
    var progress: TripProgress by mutableStateOf(progressAt(now))
        private set
    var texts by mutableStateOf(TripTexts.make(progress, initial, Date.now()))
        private set

    /** Prochains passages au quai de la prochaine ligne (avant d'y monter). */
    var departures by mutableStateOf<List<Departure>>(emptyList())
        private set
    var boarding by mutableStateOf<BoardingInfo?>(null)
        private set

    /** Un message à montrer en haut du guidage (recalcul, rame ratée…). */
    var notice by mutableStateOf<String?>(null)
    var isReplanning by mutableStateOf(false)
        private set

    /** L'arrivée prévue au départ du guidage (pour dire l'avance ou le retard). */
    val plannedArrival: Date = resume?.plannedArrival ?: initial.arrival
    val isDemo: Boolean get() = model.isDemo
    val hasArrived: Boolean get() = progress.phase == Phase.arrived

    /** Le guidage s'est arrêté de lui-même (trajet fini depuis longtemps, ou pas suivi). */
    var onEnded: (() -> Unit)? = null

    private var job: Job? = null
    private var stepKey: String? = null
    private val said = mutableSetOf<String>()
    private val alerted = mutableSetOf<String>()
    private val validated = resume?.entries.orEmpty().toMutableMap()
    private val exitTimes = resume?.exits.orEmpty().toMutableMap()
    private var revision = -1
    private var lastExchange = Date.distantPast
    private val handled = mutableSetOf<Date>()
    private val past = resume?.past.orEmpty().toMutableList()
    internal val alternatives = Alternatives(model, this)
    private var persisted = Date.distantPast
    private val clock = if (model.isDemo) TripClock(tripStart = initial.departure, speed = 8.0) else null
    private var recorder = CrowdRecorder()
    private var checkedAt = Date.distantPast
    private var wrongSince: Date? = null
    private var lastMiss: String? = null
    private var runningSensors = false
    val needsSensors get() = !isDemo && !hasArrived && GuidanceLifetime.sensorsNeeded(Date.now(), journey.departure)
    val motion get() = sensors.motion(now)
    internal fun hasVehicleFix(fix: Fix) = now - fix.at in 0.0..14.0 && sensors.measuredSpeed(fix) != null
    val isConfirmed get() = progress.leg?.id in boardedLegs
    private val exitReminder = ExitReminder()
    var approachingExit by mutableStateOf(false)
        private set
    private var undo: Pair<Journey, Set<String>>? = null
    var canUndo by mutableStateOf(false)
        private set
    private val missedLegs = mutableSetOf<String>()
    private val realtimeTracked = mutableSetOf<String>()
    private var missionPlan = initial
    private val checkedMissions = mutableSetOf<String>()
    private val missionAttempts = mutableMapOf<String, Date>()
    private val attemptedTwice = mutableSetOf<String>()
    private var missionChoiceLeg: String? = null
    private var missionRequest = 0
    var missionChoices by mutableStateOf<List<Leg>>(emptyList())
        private set
    var checkingMission by mutableStateOf(false)
        private set
    private val plannedDepartures = mutableMapOf<String, Date>()
    private val arrivalChange = ArrivalChange(initial.arrival)
    private var realtimeFetchedAt = Date.distantPast
    private var departuresFetchedAt = Date.distantPast
    private var departuresKey: String? = null
    private var milestone: String? = null
    private var arrivedAt: Date? = null
    private var recorded = false
    private var missedInARow = 0
    private var guidanceRevision = 0
    private var fetching = false
    private var stopped = false

    /** La gare où l'on se trouve d'après le trajet (pour repartir de là sans GPS). */
    val estimatedPlace: Place?
        get() {
            val p = progress
            return when (p.phase) {
                Phase.arrived -> journey.destination
                Phase.riding -> {
                    val leg = p.leg ?: return null
                    val passed = leg.stops.getOrNull(leg.stops.lastIndex - (p.stopsRemaining ?: 0))
                        ?: leg.boardingStop ?: return null
                    Continuation.replanStart(passed)
                }
                Phase.waiting, Phase.transfer -> p.nextTransitLeg?.boardingStop?.let { Continuation.replanStart(it) }
                else -> null
            }
        }

    /** La prochaine ligne à prendre (pas celle où l'on est). */
    val connection get() = com.anthoff.ligne.core.Connection.next(journey, progress)
    val upcomingTransit: Leg? get() = connection?.target
    val canConfirmBoarding: Boolean
        get() {
            if (progress.phase == Phase.riding) {
                val leg = progress.leg ?: return false
                return !isDemo && !isConfirmed && leg.stops.size >= 2 &&
                    progress.stopsRemaining == leg.stops.lastIndex && now - leg.departure in 0.0..180.0
            }
            val next = upcomingTransit ?: return false
            if (isDemo || next.id in boardedLegs) return false
            return next.departure - now < 900 || (next.line?.mode?.isFrequent == true && freshFix?.speed == null)
        }
    val canDenyBoarding: Boolean
        get() {
            val leg = progress.leg ?: return false
            if (progress.phase == Phase.riding && canConfirmBoarding) return true
            if (!isDemo && progress.phase == Phase.riding && RailMission.supported(leg) &&
                progress.stopsRemaining == leg.stops.lastIndex) return true
            return !isDemo && progress.phase == Phase.riding && leg.line?.mode?.sharesTheRoad == true &&
                !isConfirmed && now - leg.departure < 900 && (progress.stopsRemaining ?: 0) >= 2
        }
    val canCorrectStation: Boolean get() = !isDemo && progress.phase == Phase.riding &&
        (progress.leg?.stops?.size ?: 0) >= 3
    val correctionSection: Int? get() = journey.correctionSection(progress, diagnostics.active)

    private val freshFix: Fix?
        get() = model.location.fix?.takeIf { Date.now().timeIntervalSince(it.at) < 30 }

    fun start() {
        val time = Date.now()
        say(VoiceScript.start(journey, time), force = true)
        GuidanceService.start(context)
        if (!isDemo) model.voice.prepare(journey)
        if (!isDemo && !needsSensors) {
            TripAlerts.leaveNow(journey)?.let { alarm ->
                if (alarm.date > time && Reminders.canNotify(context)) Reminders.schedule(context, alarm.copy(id = "guidage.depart"))
            }
        }
        saveActive(true)
        job = model.scope.launch {
            while (isActive) {
                tick()
                delay(1000)
            }
        }
    }

    /** Arrêt voulu (bouton, notification, app balayée) : plus de GPS, de notification, d'annonce. */
    fun stop() {
        if (stopped) return
        stopped = true
        alternatives.reset()
        model.store.setString("guidage.enCours", null)
        Reminders.cancel(context, "guidage.depart")
        job?.cancel()
        sharing.close()
        sensors.stop()
        diagnostics.finish("fin du guidage")
        if (logging && model.store.bool("mesures.journal")) model.archive.log("Fin du guidage")
        // Monté (bouton) mais pas arrivé : le trajet fait jusqu'ici compte quand même.
        if (!recorded && (boardedLegs.isNotEmpty() || validated.isNotEmpty() || exitTimes.isNotEmpty())) record(Date.now())
        model.voice.stop()
        model.location.stop()
        GuidanceService.stop(context)
    }

    private fun end() {
        stop()
        onEnded?.invoke()
    }

    fun saveActive(force: Boolean = false) {
        if (isDemo || stopped || hasArrived || (!force && now - persisted < 30)) return
        persisted = now
        model.store.save("guidage.enCours", ActiveRide(journey, plannedArrival, boardedLegs.toSet(), now, past.toList(),
            validated.toMap(), exitTimes.toMap()), ActiveRide.serializer())
    }

    fun correctStation(index: Int) {
        val section = correctionSection ?: return
        val leg = journey.legs[section]
        if (stopped || index !in leg.stops.indices) return
        if (hasArrived) {
            if (index !in 1 until leg.stops.lastIndex) return
            // Conserver l'enregistrement et l'identifiant du trajet. La prochaine fin actualisera son bilan.
            arrivedAt = null
            recorded = false
            sharing.cancelArrival()
            undo = null
            canUndo = false
        } else {
            undo = journey to boardedLegs.toSet()
            canUndo = true
        }
        guidanceRevision++
        boardedLegs += leg.id
        val time = Date.now()
        apply(journey.confirmedStation(section, index, time))
        exitReminder.reset()
        said.remove("descente-${leg.id}")
        alerted.remove("${TripAlerts.alightPrefix}$section")
        diagnostics.lifecycle("correction-guidage")
        sensors.correct(journey.legs[section], index, time)
        if (progress.legIndex != section || (stopState as? StopState.Docked)?.s?.id != leg.stops[index].id) {
            projection.reset()
        }
        dock.confirm(journey.legs[section], index, time)
        notice = t("Position recalée") + " · " + leg.stops[index].name
        tick()
        saveActive(true)
    }

    fun denyRide() {
        val index = progress.legIndex ?: return
        val leg = progress.leg ?: return
        if (progress.phase != Phase.riding || leg.stops.size < 2) return
        guidanceRevision++
        undo = journey to boardedLegs.toSet()
        canUndo = true
        boardedLegs.remove(leg.id)
        rejectedAt = Date.now()
        exitReminder.reset()
        said.remove("descente-${leg.id}")
        alerted.remove("${TripAlerts.alightPrefix}$index")
        checkedMissions.remove(leg.id)
        missionAttempts.remove(leg.id)
        attemptedTwice.remove(leg.id)
        dismissMissions()
        projection.reset()
        sensors.reset()
        dock.reset()
        guard.reset()
        if (!RailMission.supported(leg)) apply(journey.departed(index, 0, rejectedAt + 60))
        diagnostics.lifecycle("montee-refusee")
        departuresKey = null
        departures = emptyList()
        boarding = null
        tick()
        notice = if (progress.awaitingBoarding) null else t("En attente du prochain départ")
        saveActive(true)
    }

    fun undoCorrection() {
        val (route, confirmed) = undo ?: return
        if (hasArrived) return
        guidanceRevision++
        canUndo = false
        undo = null
        notice = null
        boardedLegs.clear()
        boardedLegs.addAll(confirmed)
        projection.reset()
        sensors.reset()
        guard.reset()
        dock.reset()
        apply(route)
        tick()
        saveActive(true)
    }

    fun acceptAlternative() {
        val option = alternatives.proposal ?: return
        if (!option.valid(progress, now) || stopped) return
        replaceRoute(option.journey, "alternative")
        notice = t("Itinéraire recalculé")
        say(VoiceScript.start(journey, now), force = true)
        tick()
    }

    private fun replaceRoute(proposal: Journey, reason: String) {
        val best = proposal.separateRides(boardedLegs + validated.keys + exitTimes.keys + journey.transitLegs.map { it.id })
        missionPlan = best
        checkedMissions.clear()
        missionAttempts.clear()
        attemptedTwice.clear()
        dismissMissions()
        diagnostics.lifecycle("recalcul-$reason")
        diagnostics.lifecycle("nouvel-itineraire")
        exitReminder.reset()
        guidanceRevision++
        past += journey.transitLegs.filter { old -> (old.id in boardedLegs || old.id in validated) && best.legs.none { it.id == old.id } && past.none { it.id == old.id } }
        alternatives.reset()
        journey = best
        diagnostics.routeChanged()
        projection.reset()
        sharing.check(rerouted = true)
        if (!isDemo) model.voice.prepare(best)
        sensors.reset()
        guard.reset()
        dock.reset()
        stepKey = null
        canUndo = false
        undo = null
        said.clear()
        alerted.clear()
        realtimeFetchedAt = Date.distantPast
        departuresKey = null
        boarding = null
        departures = emptyList()
        arrivalChange.reset(best.arrival)
        saveActive(true)
    }

    // Boutons

    fun reportCrowding(level: com.anthoff.ligne.core.CrowdLevel) {
        val client = model.crowdClient ?: return
        val leg = progress.leg ?: return
        val report = com.anthoff.ligne.core.CrowdingReport.make(leg, level, null) ?: return
        model.scope.launch {
            notice = runCatching { client.report(report) }.fold(
                onSuccess = { t("Merci pour votre signalement.") },
                onFailure = { t("Signalement non envoyé. Réessayez plus tard.") })
        }
    }

    /** La confirmation de la montée ne remet pas une rame déjà partie à son quai de départ. */
    fun boarded() {
        val p = progress
        val index = (if (p.phase == Phase.riding) p.legIndex else p.nextTransitLeg?.let { leg -> journey.legs.indexOfFirst { it.id == leg.id } })
            ?: return
        if (index < 0) return
        val leg = journey.legs[index]
        guidanceRevision++
        boardedLegs += leg.id
        missedInARow = 0
        val at = Date.now()
        if (p.phase != Phase.riding) {
            val boarded = journey.boardedManually(index, at)
            apply(if (boarded.legs[index].departure > at) boarded.departed(index, 0, at) else boarded)
        }
        diagnostics.lifecycle("montee-confirmee")
        dock.reset()
        sensors.boarded(journey.legs[index], at)
        leg.line?.let { notice = t("Vous êtes dans le %@ : le trajet suit votre rame.", it.displayName) }
        tick()
        saveActive(true)
    }

    /** « Je suis descendu » : la section se termine maintenant. */
    fun alighted() {
        val index = progress.legIndex ?: return
        if (progress.phase != Phase.riding) return
        guidanceRevision++
        undo = journey to boardedLegs.toSet()
        canUndo = true
        boardedLegs += journey.legs[index].id
        diagnostics.lifecycle("descente-confirmee")
        apply(journey.alightedManually(index, Date.now()))
        sensors.reset()
        tick()
        saveActive(true)
    }

    /** Nouvel itinéraire : depuis l'arrêt donné, sinon depuis la position (ou la gare estimée). */
    fun replan(fromStop: Place? = null, announce: Boolean = true, missedLeg: String? = null) {
        if (isReplanning) return
        val to = journey.destination ?: return
        val revisionAtRequest = guidanceRevision
        val section = progress.legIndex
        fun current() = !stopped && revisionAtRequest == guidanceRevision && section == progress.legIndex && !hasArrived &&
            (missedLeg == null || missedLeg !in boardedLegs)
        isReplanning = true
        model.scope.launch {
            try {
                val here = model.location.coordinate?.let { Place.currentLocation(it) }
                val from = fromStop ?: here ?: estimatedPlace ?: journey.origin ?: return@launch
                val request = JourneyRequest(from = from, to = to, wheelchair = model.wheelchair)
                val found = model.service.journeys(request).map { it.naming(from, to) }
                // Un recalcul lent ne doit pas écraser une correction ou la correspondance suivante.
                if (!current()) return@launch
                val time = Date.now()
                val best = found.filter { it.departure >= time - 60 }.minByOrNull { it.arrival.seconds } ?: found.firstOrNull()
                if (best == null) {
                    notice = t("Recalcul impossible : %@", AppModel.message(TransitError.NoSolution))
                    return@launch
                }
                replaceRoute(best, if (missedLeg == null) "demande" else "depart-manque")
                notice = if (fromStop == null && here != null) t("Itinéraire recalculé depuis votre position") else t("Itinéraire recalculé")
                if (announce) say(VoiceScript.start(best, time), force = true)
                tick()
            } catch (error: Exception) {
                if (current()) notice = t("Recalcul impossible : %@", AppModel.message(error))
            } finally {
                isReplanning = false
            }
        }
    }

    // La seconde

    private fun tick() {
        if (stopped) return
        val time = clock?.now() ?: Date.now()
        now = time
        if (!runningSensors && needsSensors) {
            model.location.start(precise = true)
            sensors.start()
            runningSensors = true
        }
        val fix = if (isDemo) null else freshFix?.takeIf { it.at > rejectedAt }
        if (!isDemo && arrivedAt == null) {
            processValidations(time)
            val held = journey.holdingRide(progress, stopState, time,
                fix?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) },
                fix?.speed?.takeIf { (fix.speedAccuracy ?: 0.0) <= 5.0 },
                sensors.motion(time), sensors.walkingSeconds(time) >= 2)
            if (held != journey) apply(held)
        }
        var p = progressAt(time, fix)
        if (!isDemo && arrivedAt == null && p.phase != Phase.arrived) {
            val adjusted = adjustBoarding(p, time, fix)
            if (adjusted != journey || p.phase != Phase.riding && p.nextTransitLeg?.id in boardedLegs) {
                apply(adjusted)
                p = progressAt(time, fix)
            }
            val refined = sensors.refine(journey, p, fix, time, boardedLegs)
            if (refined != journey || p.phase != Phase.riding && p.nextTransitLeg?.id in boardedLegs) {
                apply(refined)
                p = progressAt(time, fix)
            }
        }
        // Les positions réseau restent enregistrées et utilisables pour repérer les gares.
        // Seule une vitesse récente et mesurée permet d'annoncer une position GPS.
        val metro = sensors.metroState.takeIf { p.phase == Phase.riding && p.leg?.line?.mode == TransitMode.metro }
        val live = fix?.takeIf { metro == null && hasVehicleFix(it) }
        if (p.phase == Phase.riding && live == null && !p.positionIsEstimated) {
            p = progressAt(time)
        }
        stopState = dock.update(p, time, fix?.coordinate, fix?.accuracy, live?.speed, live?.speedAccuracy,
            fix?.at, sensors.motion(time), sensors.motionSince, p.leg?.let { sensors.dockedStop(it, time) },
            metro ?: sensors.regionalState)
        if (!isDemo) projection.update(journey, p, stopState, time,
            fix?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) }, live?.speed,
            if (metro != null) sensors.metroSegment else null, walking = sensors.walkingSeconds(time) >= 1.0)
        val moving = isDemo || metro is StopState.Departing || metro == StopState.Moving ||
            sensors.regionalState is StopState.Departing ||
            (live?.speed?.let { it >= 3 } ?: (sensors.motion(time) == TrainMotionPhase.moving))
        approachingExit = exitReminder.update(p, stopState, moving)
        progress = p
        val target = upcomingTransit
        if (missionChoiceLeg != null && missionChoiceLeg != railLeg?.id) dismissMissions()
        if (departuresKey != null && departuresKey != target?.let { "${it.boardingStop?.id}|${it.line?.id ?: ""}" }) {
            departuresKey = null
            departures = emptyList()
            boarding = null
        }
        sharing.check()
        saveActive()
        if (runningSensors && !hasArrived && !diagnostics.active && model.location.isAuthorized) {
            val saving = tunnel.update(time, p.phase == Phase.riding, p.leg?.line?.mode, p.position,
                p.stopsRemaining, fix != null && fix.accuracy <= 150 && fix.at >= time - 5)
            if (saving != gpsSaving) {
                gpsSaving = saving
                model.location.start(precise = !saving, saving = saving)
            }
        }
        diagnostics.sample(p, fix, motion, stopState)
        writeJournal(p, fix, time)
        texts = TripTexts.make(p, journey, time)
        announce(p, time)
        if (p.phase != Phase.arrived && !isDemo) announceArrivalChange(time)
        alertBeforeAlighting(p)
        if (p.phase == Phase.arrived) {
            if (arrivedAt == null) alternatives.reset()
            arrived(time)
        } else {
            checkMissed(p, time, fix)
            if (!isDemo) {
                broadcastVehicle(p, time, fix)
                alternatives.check(p, time)
                refreshIfNeeded()
            }
            when (GuidanceLifetime.verdict(time, journey.arrival, p.phase == Phase.riding, missedInARow)) {
                GuidanceLifetime.Verdict.keep -> Unit
                GuidanceLifetime.Verdict.notFollowed -> {
                    notice = t("Vous ne semblez pas suivre le trajet vers %@ : le guidage et la localisation sont coupés.", destinationName)
                    end()
                    return
                }
                GuidanceLifetime.Verdict.expired -> {
                    notice = t("Le trajet vers %@ est terminé depuis longtemps : le guidage et la localisation sont coupés.", destinationName)
                    end()
                    return
                }
            }
        }
        val key = p.milestone + "|" + texts.bigValue + "|" + texts.headline + "|" + suggestedPass +
            "|" + stopState.key + "|" + p.nextStop?.id + "|" + (p.arrival.seconds / 60).toLong() +
            "|" + (p.journeyFraction * 100).toInt() + "|" + p.currentInstruction
        if (key != milestone) {
            milestone = key
            GuidanceNotifications.update(context, this)
        }
    }

    /** Un seul journal sur le téléphone, distinct des archives envoyables et jamais téléversé. */
    private fun writeJournal(p: TripProgress, fix: Fix?, time: Date) {
        if (isDemo || !com.anthoff.ligne.BuildConfig.PASS_PREVIEW || !model.store.bool("mesures.journal")) {
            logging = false
            return
        }
        if (!logging) {
            logging = true
            val header = buildString {
                appendLine("Mon Réseau IDF · Android · " + com.anthoff.ligne.BuildConfig.VERSION_NAME)
                journey.legs.forEachIndexed { index, leg ->
                    appendLine("$index ${leg.line?.displayName ?: leg.kind.name} ${leg.departure.instant} → ${leg.arrival.instant}")
                }
            }
            model.archive.log(header, reset = !resumed || !model.archive.hasJournal)
        }
        val state = "${p.phase.name} · ${p.legIndex} · ${stopState.key} · ${motion.name} · ${p.stopsRemaining} · ${isConfirmed}"
        if (state == journalState && time - lastJournalSample < 5) return
        lastJournalSample = time
        journalState = state
        val gps = fix?.let { "${it.coordinate.latitude},${it.coordinate.longitude} ±${it.accuracy} m · ${it.speed ?: "-"} m/s" }
        model.archive.log("${time.instant} · $state · ${gps ?: "GPS absent"} · ${p.nextStop?.name.orEmpty()}")
    }

    private fun broadcastVehicle(p: TripProgress, time: Date, fix: Fix?) {
        val ride = p.leg?.takeIf { model.shareRide && p.phase == Phase.riding && it.id in boardedLegs &&
            !needsMissionCheck(it) }
        val sample = fix?.let { CrowdRecorder.Fix(it.coordinate, it.accuracy, it.at) }
        val probe = recorder.record(ride, sample, sensors.measuredSpeed(fix) != null, time) ?: return
        val client = model.crowdClient ?: return
        model.scope.launch { if (!stopped && model.shareRide) runCatching { client.send(probe) } }
    }

    private val destinationName: String
        get() = journey.destination?.let { LigneFormat.shortName(it.name) } ?: t("Destination")

    /** Un départ théorique ne suffit pas à compter les arrêts si on est encore sur le quai. */
    private fun adjustBoarding(p: TripProgress, time: Date, fix: Fix?): Journey {
        val leg = (if (p.phase == Phase.riding) p.leg else p.nextTransitLeg) ?: return journey
        val recent = fix?.takeIf { time - it.at in 0.0..14.0 && it.accuracy <= 50 }
        val speed = recent?.speed?.takeIf { (recent.speedAccuracy ?: 0.0) <= 5.0 }
        val walking = sensors.walkingSeconds(time)
        val regional = leg.line?.mode == TransitMode.rer || leg.line?.mode == TransitMode.train
        // Dès les premiers points fiables hors du quai, vérifier le sens sans attendre le cycle suivant.
        val checkingMetro = p.phase == Phase.waiting && leg.line?.mode == TransitMode.metro && leg.id !in boardedLegs
        if (!regional && recent != null && (time - checkedAt > 4 || checkingMetro && recent.at > checkedAt) &&
            (speed ?: 0.0) >= 4 && walking < 2) {
            checkedAt = time
            val detected = OnBoard.detect(journey, recent.coordinate, recent.course, speed, time, p.legIndex ?: 0)
            if (detected != null && journey.legs[detected.legIndex].id == leg.id && leg.id !in boardedLegs) {
                boardedLegs += leg.id
                missedInARow = 0
                return journey.boarding(detected.legIndex, detected.delta)
            }
            if (p.phase == Phase.riding && leg.line?.mode?.sharesTheRoad == true) {
                val wrong = OnBoard.roadState(leg, recent.coordinate, speed, recent.course, false) == OnBoard.RoadState.WrongWay
                wrongSince = if (wrong) wrongSince ?: time else null
                if (wrong && time - (wrongSince ?: time) >= 25 && lastMiss != leg.id) {
                    notice = t("Tu sembles t’éloigner de ta ligne. Vérifie la direction.")
                    lastMiss = leg.id
                }
            }
        }
        if (recent != null && leg.id !in boardedLegs &&
            (p.phase == Phase.riding || p.phase == Phase.waiting && leg.departure <= time + 180) &&
            OnBoard.roadState(leg, recent.coordinate, speed, recent.course, walking >= 2) is OnBoard.RoadState.Aboard
        ) {
            boardedLegs += leg.id
            missedInARow = 0
            if (leg.departure > time) return journey.departed(journey.legs.indexOfFirst { it.id == leg.id }, 0, time)
        }
        val key = "${leg.boardingStop?.id}|${leg.line?.id ?: ""}"
        val measured = if (regional) fix else recent
        return guard.adjust(journey, p, time, boardedLegs,
            fix?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) },
            measured?.speed?.takeIf { (measured.speedAccuracy ?: 0.0) <= 5 }, walking,
            sensors.motion(time), if (key == departuresKey) departures else emptyList(), measured?.speedAccuracy,
            sensors.recentPush(time), measured?.course) {
            boardedLegs += it
            dock.reset()
            sensors.boarded(leg, time, frozen = regional || (speed ?: 0.0) < 1 &&
                (leg.line?.mode == TransitMode.other || leg.line?.mode == TransitMode.metro && leg.stops.size == 2))
            missedInARow = 0
        }
    }

    private fun announce(p: TripProgress, time: Date) {
        // La fin du bloc « attente » ne constitue pas un nouveau départ de la même ligne.
        val key = if (p.phase == Phase.waiting) "waiting-${p.nextTransitLeg?.id}"
            else "${p.phase.name}-${p.legIndex ?: -1}"
        val previous = stepKey
        stepKey = key
        // Le message de départ a déjà dit la première étape.
        if (previous == null && p.phase != Phase.arrived) return
        if (key != previous) {
            VoiceScript.step(p, journey, boarding, time)?.let {
                diagnostics.lifecycle("annonce-etape")
                say(it)
            }
            return
        }
        if (p.phase == Phase.riding) {
            val leg = p.leg ?: return
            val arrival = leg.alightingStop ?: return
            val state = stopState
            val stop = state.stop
            val index = if (stop == null) -1 else leg.stops.indexOfFirst { it.id == stop.id }
            val left = leg.stops.lastIndex - index
            if (state is StopState.Docked && stop != null && index >= 0 && said.add("quai-${leg.id}-$index")) {
                VoiceScript.docked(stop, left, stop.id == arrival.id)?.let {
                    diagnostics.lifecycle("annonce-quai")
                    model.voice.say(VoiceScript.spoken(it), interrupt = left == 0)
                }
            }
            if (approachingExit && said.add("descente-${leg.id}")) {
                diagnostics.lifecycle("annonce-descente")
                say(VoiceScript.nextIsAlighting(arrival))
            }
        }
        upcomingTransit?.takeUnless { p.phase == Phase.riding }?.let { leg ->
            val quay = leg.boardingStop?.coordinate
            val here = freshFix?.takeIf { !isDemo && it.accuracy <= 80 }?.coordinate
            val wait = leg.departure.timeIntervalSince(time)
            if (wait in 0.0..40.0 && said.add("arrive-${leg.id}")) {
                VoiceScript.trainArriving(leg)?.let { model.voice.say(VoiceScript.spoken(it), interrupt = true) }
            } else if (wait > 40 && here != null && quay != null &&
                here.distance(quay) <= (leg.line?.mode?.atStopTolerance ?: 60.0) && said.add("attente-${leg.id}")) {
                VoiceScript.onPlatform(leg, boarding, time)?.let { say(it) }
            }
        }
        alternatives.proposal?.let { option ->
            if (said.add("alternative-" + option.reason)) say(option.reason + ". " + t("Un nouvel itinéraire vous est proposé."))
        }
    }

    /** « Prochain arrêt : … » : la notification qui vibre quand la rame quitte l'avant-dernier arrêt. */
    private fun alertBeforeAlighting(p: TripProgress) {
        if (!approachingExit) return
        val key = "${TripAlerts.alightPrefix}${p.legIndex}"
        if (key in alerted) return
        val alert = TripAlerts.alighting(journey).firstOrNull { it.id == key } ?: return
        alerted += key
        diagnostics.lifecycle(if (GuidanceNotifications.canPost(context)) "alerte-descente" else "alerte-indisponible")
        GuidanceNotifications.alert(context, alert.id, alert.title, alert.body)
    }

    /** Resté sur le quai après le départ : la rame est partie sans nous, on cherche la suivante depuis cet arrêt. */
    private fun checkMissed(p: TripProgress, time: Date, fix: Fix?) {
        if (p.phase != Phase.riding || isReplanning) return
        val index = p.legIndex ?: return
        val leg = journey.legs.getOrNull(index) ?: return
        if (leg.id in boardedLegs || leg.id in missedLegs || fix == null || fix.accuracy > 50) return
        if (!Missed.departure(leg, time, fix.coordinate, fix.speed)) return
        missedLegs += leg.id
        missedInARow += 1
        val name = leg.line?.displayName ?: ""
        notice = t("Vous avez peut-être raté le %@", name)
        say(ts("Vous avez peut-être raté le %@", name))
        replan(leg.boardingStop?.let { Continuation.replanStart(it) }, announce = true, missedLeg = leg.id)
    }

    private fun arrived(time: Date) {
        val at = arrivedAt
        if (at == null) {
            arrivedAt = time
            alternatives.reset()
            model.store.setString("guidage.enCours", null)
            if (diagnostics.active) {
                diagnostics.label("app-arrivee", t("L’app annonce l’arrivée"))
            } else {
                sensors.stop()
                model.location.stop()
            }
            record(time)
            return
        }
        // Dix minutes après l'arrivée, le guidage se ferme tout seul.
        if (time.timeIntervalSince(at) >= 600) {
            diagnostics.finish("dix minutes après l’arrivée annoncée")
            end()
        }
    }

    private fun unclaimed(): List<NavigoValidation> {
        val claimed = model.history.trips.filter { it.source == TripRecord.Source.guidance && it.journey != journey.id }
            .flatMap { it.validations.orEmpty() }
        return model.account.validations.filter { event -> claimed.none { abs(it - event.date) < 5 } }
    }

    /** Un événement reçu du compte jumelé peut également arriver en cours de guidage. */
    private fun processValidations(time: Date) {
        if (time - lastExchange >= 45 && needsSensors && model.account.connected) {
            lastExchange = time
            if (model.account.synced?.let { time - it < 30 } != true) model.account.syncOnTrip()
        }
        if (revision == model.account.validationRevision) return
        revision = model.account.validationRevision
        val entries = unclaimed()
        validated.entries.removeAll { item -> entries.none { abs(it.date - item.value) < 5 && it.isExit != true } }
        exitTimes.entries.removeAll { item -> entries.none { abs(it.date - item.value) < 5 && it.isExit == true } }
        for (entry in entries.filter { time - it.date in -5.0..300.0 }) {
            val changed = registerValidation(entry, NavigoSignals.Kind.unknown)
            if (changed != entry) model.account.saveValidation(changed)
        }
    }

    /** Un geste de confirmation, proposé à proximité du quai. Sans action ni confirmation
     * reçue, cette suggestion n'ajoute rien à l'historique. */
    internal val suggestedPass: NavigoSignals.Kind?
        get() {
            if (isDemo || stopped || hasArrived) return null
            val p = progress
            val leg = if (p.phase == Phase.riding) p.leg else upcomingTransit
            val mode = leg?.line?.mode ?: return null
            val atExit = p.phase == Phase.riding && mode.staysInRailNetwork &&
                p.stopsRemaining == 1 && leg.arrival - now < 90 && leg.id !in exitTimes
            if (atExit) return NavigoSignals.Kind.exit
            if (leg.id in validated || now - leg.departure !in -600.0..180.0) return null
            if (p.phase == Phase.riding && !mode.sharesTheRoad) return null
            if (p.phase == Phase.transfer && mode.sharesTheRoad) {
                val previous = connection?.previous
                if (previous != null && previous.line?.mode in setOf(TransitMode.train, TransitMode.rer) &&
                    previous.id !in exitTimes && now - previous.arrival in 0.0..180.0) return NavigoSignals.Kind.exit
            }
            val fix = freshFix
            val stop = leg.boardingStop?.coordinate
            if (fix != null && fix.accuracy < 70 && stop != null && fix.coordinate.distance(stop) > 400 &&
                p.phase != Phase.riding) return null
            return if (mode.sharesTheRoad) NavigoSignals.Kind.surface else NavigoSignals.Kind.gate
        }

    internal fun registerValidation(value: NavigoValidation, kind: NavigoSignals.Kind): NavigoValidation {
        if (isDemo || stopped || hasArrived || !handled.add(value.date)) return value
        if ((validated.values + exitTimes.values).any { abs(it - value.date) < 5 }) return value
        val at = value.date
        val match = NavigoPassage.match(value, journey, progress, Date.now(), freshFix?.speed,
            RidePasses(validated, exitTimes), kind) ?: return value
        diagnostics.lifecycle("validation-" + match.action.name)
        val leg = match.leg
        val index = journey.legs.indexOfFirst { it.id == leg.id }
        if (index < 0) return value
        match.leave?.let { last ->
            val previous = journey.legs.indexOfFirst { it.id == last.id }
            if (previous >= 0) {
                boardedLegs += last.id
                apply(journey.alightedManually(previous, at - 30))
                sensors.reset()
            }
        }
        if (match.action == NavigoPassage.Action.exit) {
            exitTimes[leg.id] = at
            notice = t("Passe validé : vous êtes sorti de la gare.")
        } else {
            validated[leg.id] = at
            departuresKey = null
            val name = leg.line?.displayName.orEmpty()
            if (match.action == NavigoPassage.Action.boardBus) {
                if (boardedLegs.add(leg.id)) {
                    // Déjà en mouvement, une validation tardive ne ramène pas au terminus de départ.
                    if (progress.leg?.id != leg.id || progress.phase != Phase.riding || at - leg.departure < 180) {
                        apply(journey.boardedBeforeDeparture(index, at))
                    }
                    sensors.boarded(journey.legs[index], at)
                    missedInARow = 0
                }
                notice = t("Passe validé · À bord du %@", name)
            } else notice = t("Passe validé : direction le quai du %@.", name)
        }
        saveActive(true)
        return match.enrich(value)
    }

    private fun record(time: Date) {
        if (recorded || isDemo) return
        recorded = true
        val route = if (past.isEmpty()) journey else journey.copy(legs = past + journey.legs)
        val stored = unclaimed().filter { it.date <= time }
        val passes = RidePasses(validated, exitTimes).completed(stored, route, time)
        val records = TripRecord.records(route, time, passes, boardedLegs, progress)
        for (record in records) {
            val previous = model.history.trips.firstOrNull { it.id == record.id }
            model.history.add(if (previous == null) record else record.keepingExit(previous))
        }
    }

    private fun say(text: String, force: Boolean = false) {
        model.voice.say(VoiceScript.spoken(text), force = force)
    }

    private fun apply(updated: Journey) {
        if (stopped) return
        journey = updated
    }

    private fun announceArrivalChange(time: Date) {
        val change = arrivalChange.update(journey.arrival, time) ?: return
        val docked = stopState as? StopState.Docked
        if (docked != null && !said.add("retard-${progress.leg?.id}-${docked.s.id}")) return
        diagnostics.lifecycle("annonce-horaire")
        say(VoiceScript.arrivalChanged(journey, change))
    }

    // Temps réel

    val railLeg: Leg?
        get() = (if (progress.phase == Phase.riding) progress.leg else upcomingTransit)
            ?.takeIf { !isDemo && !hasArrived && RailMission.supported(it) }

    private fun needsMissionCheck(leg: Leg): Boolean {
        if (!RailMission.supported(leg) || leg.id in checkedMissions || leg.id !in boardedLegs) return false
        val planned = missionPlan.legs.firstOrNull { it.id == leg.id } ?: return false
        return abs(leg.departure - planned.departure) >= 150
    }

    fun dismissMissions() {
        missionRequest++
        checkingMission = false
        missionChoiceLeg = null
        missionChoices = emptyList()
    }

    /** Rechercher les trains qui desservent réellement les deux quais. Une heure de passage
     * seule ne permet pas de déduire la liste des arrêts d'un train plus tôt ou plus tard. */
    fun findMissions(automatic: Boolean = false) {
        val leg = railLeg ?: return
        val from = leg.boardingStop ?: return
        val to = leg.alightingStop ?: return
        val observed = if (progress.phase == Phase.riding) leg.departure else now
        if (checkingMission || missionChoices.isNotEmpty()) return
        if (automatic && (leg.id in attemptedTwice || missionAttempts[leg.id]?.let { now - it < 60 } == true)) return
        val revision = guidanceRevision
        val request = ++missionRequest
        val planned = missionPlan.legs.firstOrNull { it.id == leg.id } ?: leg
        checkingMission = true
        if (automatic && missionAttempts.put(leg.id, now) != null) attemptedTwice += leg.id
        model.scope.launch {
            try {
                val journeys = model.service.journeys(JourneyRequest(
                    Continuation.replanStart(from), Continuation.replanStart(to),
                    date = observed - if (automatic) 150.0 else 300.0, wheelchair = model.wheelchair,
                ))
                if (stopped || missionRequest != request || revision != guidanceRevision || railLeg?.id != leg.id) return@launch
                val options = RailMission.options(leg, journeys)
                val match = if (automatic) RailMission.match(planned, observed, options) else null
                if (match != null && progress.phase == Phase.riding && match.departure <= now && match.arrival > now) {
                    useMission(match)
                } else if (!automatic) {
                    missionChoiceLeg = leg.id
                    missionChoices = options.filter { it.arrival > now && (progress.phase != Phase.riding || it.departure <= now) }
                    if (missionChoices.isEmpty()) notice = t("Aucun train compatible trouvé.")
                } else if (options.any { option ->
                        option.vehicleJourneyID == leg.vehicleJourneyID && option.isRealtime &&
                            abs(option.departure - observed) <= 100 &&
                            option.stops.map { it.id } == leg.stops.map { it.id }
                    }) {
                    checkedMissions += leg.id
                } else {
                    notice = t("Train à vérifier. Choisis ta mission pour confirmer les arrêts.")
                }
            } catch (_: Exception) {
                if (!stopped && missionRequest == request && revision == guidanceRevision && railLeg?.id == leg.id)
                    notice = t("Vérification du train indisponible. Réessaie dans un instant.")
            } finally {
                if (request == missionRequest) checkingMission = false
            }
        }
    }

    fun useMission(candidate: Leg) {
        val leg = railLeg ?: return
        val index = journey.legs.indexOfFirst { it.id == leg.id }
        val riding = progress.phase == Phase.riding
        dismissMissions()
        if (candidate.arrival <= now || riding && candidate.departure > now) {
            notice = t("Ce train ne circule pas à cet instant.")
            return
        }
        val updated = RailMission.replace(journey, index, candidate)
        if (updated == null) {
            notice = t("Correspondance incompatible. Recalcule l’itinéraire.")
            return
        }
        guidanceRevision++
        checkedMissions += leg.id
        realtimeTracked -= leg.id
        realtimeFetchedAt = Date.distantPast
        departuresKey = null
        boarding = null
        dock.reset()
        guard.reset()
        projection.newMission(updated)
        exitReminder.reset()
        alternatives.reset()
        recorder = CrowdRecorder()
        said.remove("descente-${leg.id}")
        alerted.remove("${TripAlerts.alightPrefix}$index")
        canUndo = false
        undo = null
        // Choisir la desserte depuis le quai n'est pas confirmer sa montée.
        if (riding) {
            boardedLegs += leg.id
            sensors.boarded(updated.legs[index], now, frozen = true)
        } else sensors.reset()
        apply(updated)
        diagnostics.routeChanged()
        diagnostics.lifecycle("changement-mission")
        notice = RailMission.code(candidate)?.let { t("Mission %@ · arrêts actualisés", it) } ?: t("Arrêts actualisés")
        model.voice.prepare(updated)
        sharing.check(rerouted = true)
        saveActive(true)
        tick()
    }

    private fun refreshIfNeeded() {
        if (fetching || isReplanning) return
        fetching = true
        model.scope.launch {
            try {
                refreshRideRealtime()
                refreshDepartures()
            } catch (_: Exception) {
            } finally {
                fetching = false
            }
        }
    }

    /** Dans la rame : l'heure d'arrivée à l'arrêt de descente, d'après les prochains passages (comme sur l'iPhone). */
    private suspend fun refreshRideRealtime() {
        val p = progress
        if (p.phase != Phase.riding) return
        val index = p.legIndex ?: return
        val currentRide = journey.legs.getOrNull(index) ?: return
        if (needsMissionCheck(currentRide)) {
            findMissions(automatic = true)
            return
        }
        val remaining = p.stopsRemaining ?: 9
        val interval = if (remaining <= 1) 20.0 else if (remaining <= 3) 30.0 else 60.0
        if (Date.now().timeIntervalSince(realtimeFetchedAt) < interval) return
        val leg = journey.legs.getOrNull(index) ?: return
        val line = leg.line ?: return
        val alight = leg.alightingStop ?: return
        if (line.id == null) return
        val frequent = line.mode.isFrequent
        if (!(frequent || alight.baseArrival != null || leg.vehicleJourneyID != null)) return
        realtimeFetchedAt = Date.now()
        val arrivals = runCatching { model.service.passages(alight.id, line, arrivals = true, count = 8) }.getOrNull() ?: return
        if (stopped || progress.phase != Phase.riding || progress.legIndex != index ||
            journey.legs.getOrNull(index) != leg) return
        val current = journey.legs[index]
        val last = current.stops.size - 1
        val time = Date.now()
        val correction: TimeInterval? = if (frequent) {
            // Métro, tram : la rame annoncée la plus proche de notre estimation, sans sauter d'une rame à l'autre.
            val estimate = current.stops[last].arrival
            Realtime.nearestPassage(estimate, current.line, arrivals)?.time?.timeIntervalSince(estimate)
        } else {
            if (Realtime.passage(current, last, passages = arrivals) != null) {
                realtimeTracked += current.id
            } else if (current.id in realtimeTracked && Realtime.hasPassed(current, last, arrivals, time)) {
                // Notre rame n'est plus annoncée : ce n'est pas une preuve qu'on est arrivé.
                return
            }
            Realtime.delta(current, last, passages = arrivals, realtimeOnly = true)
        }
        val delta = correction ?: return
        val updated = journey.withRideForecast(progress, stopState, delta, time,
            freshFix?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) })
        if (updated != journey) {
            diagnostics.lifecycle("horaire-recu")
            apply(updated)
        } else if (abs(delta) >= 30) diagnostics.lifecycle("horaire-ecarte")
    }

    /** Avant de monter : prochains passages et voie au quai de la prochaine ligne, toutes les 30 s ; le départ recalé. */
    private suspend fun refreshDepartures() {
        val leg = upcomingTransit
        val stop = leg?.boardingStop
        if (leg == null || stop == null) {
            if (departures.isNotEmpty()) departures = emptyList()
            boarding = null
            departuresKey = null
            return
        }
        val key = "${stop.id}|${leg.line?.id ?: ""}"
        if (key == departuresKey && Date.now().timeIntervalSince(departuresFetchedAt) < 30) return
        if (key != departuresKey) {
            departures = emptyList()
            boarding = BoardingInfo.make(leg, departures)
        }
        departuresKey = key
        departuresFetchedAt = Date.now()
        val line = leg.line
        var found = runCatching {
            if (line != null) model.service.passages(stop.id, line, arrivals = false, count = 4)
            else model.service.departures(stop.id, null, 4)
        }.getOrNull() ?: return
        if (line?.mode == TransitMode.rer || line?.mode == TransitMode.train) {
            runCatching { model.service.platformHints(stop.id) }.getOrNull()?.let { found = Platforms.enrich(found, it) }
        }
        if (stopped || departuresKey != key || upcomingTransit?.id != leg.id || leg.id in boardedLegs) return
        val time = now
        departures = found.filter { it.time >= time - 60.0 && Realtime.sameDirection(line, it) }.sortedBy { it.time }
        boarding = BoardingInfo.make(leg, departures)
        // Le tableau de la correspondance est consultable à bord, sans recaler la rame en cours.
        if (progress.phase == Phase.riding || isDemo) return
        val index = journey.legs.indexOfFirst { it.id == leg.id }
        if (index < 0) return
        val delta = departureCorrection(index, found) ?: return
        if (abs(delta) < 30) return
        val departs = journey.legs[index].departure + delta
        if (guard.awaitingDeparture(leg, time, departs)) return
        if (departs >= time - 30.0) apply(journey.boardingRetimed(index, departs))
    }

    /**
     * De combien décaler le départ de la section `index` d'après les prochains passages. RER, train, bus : l'heure réelle
     * de la rame de l'itinéraire. Métro, tram : la première rame qui part une fois qu'on est sur le quai.
     */
    private fun departureCorrection(index: Int, passages: List<Departure>): TimeInterval? {
        val leg = journey.legs[index]
        if (!(leg.line?.mode?.isFrequent ?: true)) {
            return Realtime.delta(leg, 0, arrival = false, passages = passages, realtimeOnly = true)
        }
        val planned = plannedDepartures.getOrPut(leg.id) { leg.departure }
        Realtime.catchableTrain(planned, readyToBoard(index), leg.line, passages)?.let { return it.time.timeIntervalSince(leg.departure) }
        return Realtime.delta(leg, 0, arrival = false, passages = passages, realtimeOnly = true)
    }

    /** L'heure à partir de laquelle on peut monter : fin de la section d'avant, ou plus tard si le GPS montre qu'on marche encore. */
    private fun readyToBoard(index: Int): Date {
        val time = Date.now()
        var ready = journey.readyTime(index, time)
        validated[journey.legs[index].id]?.let { return maxOf(time, it + 45) }
        val leg = journey.legs[index]
        val fix = freshFix
        val quay = leg.boardingStop?.coordinate
        val mode = leg.line?.mode
        val walking = progress.phase == Phase.walking || progress.phase == Phase.transfer || progress.phase == Phase.notStarted
        if (walking && fix != null && fix.accuracy <= 50 && quay != null && mode != null) {
            ready = maxOf(ready, time + Missed.walkingTime(fix.coordinate, quay, mode.atStopTolerance))
        }
        return ready
    }
}
