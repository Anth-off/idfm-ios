package com.anthoff.ligne.guidance

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.core.BoardingInfo
import com.anthoff.ligne.core.BoardingGuard
import com.anthoff.ligne.core.DockHold
import com.anthoff.ligne.core.OnBoard
import com.anthoff.ligne.core.Stillness
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.departed
import com.anthoff.ligne.core.stopState
import com.anthoff.ligne.core.Continuation
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.Departure
import com.anthoff.ligne.core.GuidanceLifetime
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
import com.anthoff.ligne.core.delayed
import com.anthoff.ligne.core.naming
import com.anthoff.ligne.core.readyTime
import com.anthoff.ligne.core.realtimeShiftStart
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
    internal val diagnostics = RideDiagnostics(model.archive)
    private val sensors = RideSensors(context, diagnostics)
    private val guard = BoardingGuard()
    private val tunnel = com.anthoff.ligne.core.TunnelPower()
    var gpsSaving by mutableStateOf(false)
        private set
    private val dock = DockHold()
    var stopState by mutableStateOf<StopState>(StopState.Moving)
        private set
    val sharing = TripSharing(model, this)

    var journey by mutableStateOf(initial)
        private set
    var now by mutableStateOf(Date.now())
        private set
    var progress by mutableStateOf(TripTracker.progress(initial, Date.now()))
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
    private val boardedLegs = resume?.boarded?.toMutableSet() ?: mutableSetOf()
    private val past = resume?.past.orEmpty().toMutableList()
    internal val alternatives = Alternatives(model, this)
    private var passed: PassedStop? = null
    private var persisted = Date.distantPast
    private val clock = if (model.isDemo) TripClock(tripStart = initial.departure, speed = 8.0) else null
    private var recorder = CrowdRecorder()
    private var checkedAt = Date.distantPast
    private var wrongSince: Date? = null
    private var lastMiss: String? = null
    private var runningSensors = false
    val needsSensors get() = !isDemo && !hasArrived && GuidanceLifetime.sensorsNeeded(Date.now(), journey.departure)
    val motion get() = sensors.motion(now)
    val isConfirmed get() = progress.leg?.id in boardedLegs
    private var undo: Pair<Journey, Set<String>>? = null
    var canUndo by mutableStateOf(false)
        private set
    private val missedLegs = mutableSetOf<String>()
    private val realtimeTracked = mutableSetOf<String>()
    private val plannedDepartures = mutableMapOf<String, Date>()
    private var announcedArrival: Date = initial.arrival
    private var realtimeFetchedAt = Date.distantPast
    private var departuresFetchedAt = Date.distantPast
    private var departuresKey: String? = null
    private var milestone: String? = null
    private var arrivedAt: Date? = null
    private var recorded = false
    private var missedInARow = 0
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
                    val passed = leg.stops.lastOrNull { it.arrival <= now } ?: leg.boardingStop ?: return null
                    Continuation.replanStart(passed)
                }
                Phase.waiting, Phase.transfer -> p.nextTransitLeg?.boardingStop?.let { Continuation.replanStart(it) }
                else -> null
            }
        }

    /** La prochaine ligne à prendre (pas celle où l'on est). */
    val upcomingTransit: Leg?
        get() {
            val p = progress
            if (p.phase == Phase.riding || p.phase == Phase.arrived) return null
            return p.nextTransitLeg
        }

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
        diagnostics.finish()
        // Monté (bouton) mais pas arrivé : le trajet fait jusqu'ici compte quand même.
        if (!recorded && boardedLegs.isNotEmpty()) record(Date.now())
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
        model.store.save("guidage.enCours", ActiveRide(journey, plannedArrival, boardedLegs.toSet(), now, past.toList()), ActiveRide.serializer())
    }

    fun correctStation(index: Int) {
        val section = progress.legIndex ?: return
        val leg = progress.leg ?: return
        if (progress.phase != Phase.riding || index !in leg.stops.indices) return
        undo = journey to boardedLegs.toSet()
        canUndo = true
        passed = if (index == 0) null else PassedStop(leg.id, leg.stops[index].id)
        boardedLegs += leg.id
        val time = now
        apply(journey.confirmedStation(section, index, time))
        diagnostics.label("gare", leg.stops[index])
        sensors.correct(journey.legs[section], index, time)
        dock.reset()
        notice = t("Position recalée") + " · " + leg.stops[index].name
        tick()
        saveActive(true)
    }

    fun denyRide() {
        val index = progress.legIndex ?: return
        val leg = progress.leg ?: return
        if (progress.phase != Phase.riding || leg.stops.size < 2) return
        undo = journey to boardedLegs.toSet()
        canUndo = true
        boardedLegs.remove(leg.id)
        passed = null
        sensors.reset()
        dock.reset()
        guard.reset()
        apply(journey.departed(index, 0, now + 60))
        departuresKey = null
        notice = t("En attente du prochain départ")
        tick()
        saveActive(true)
    }

    fun undoCorrection() {
        val (route, confirmed) = undo ?: return
        if (hasArrived) return
        canUndo = false
        undo = null
        notice = null
        boardedLegs.clear()
        boardedLegs.addAll(confirmed)
        sensors.reset()
        guard.reset()
        dock.reset()
        passed = null
        apply(route)
        tick()
        saveActive(true)
    }

    fun acceptAlternative() {
        val option = alternatives.proposal ?: return
        if (!option.valid(progress, now) || stopped) return
        replaceRoute(option.journey)
        notice = t("Itinéraire recalculé")
        say(VoiceScript.start(journey, now), force = true)
        tick()
    }

    private fun replaceRoute(best: Journey) {
        past += journey.transitLegs.filter { old -> old.id in boardedLegs && best.legs.none { it.id == old.id } && past.none { it.id == old.id } }
        alternatives.reset()
        journey = best
        sharing.check(rerouted = true)
        if (!isDemo) model.voice.prepare(best)
        sensors.reset()
        guard.reset()
        dock.reset()
        passed = null
        stepKey = null
        canUndo = false
        undo = null
        said.clear()
        realtimeFetchedAt = Date.distantPast
        departuresKey = null
        boarding = null
        departures = emptyList()
        announcedArrival = best.arrival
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

    /** « Je suis dans le RER B » : cette rame est la nôtre, partie maintenant (ou à son heure si elle est proche). */
    fun boarded() {
        val p = progress
        val index = (if (p.phase == Phase.riding) p.legIndex else p.nextTransitLeg?.let { leg -> journey.legs.indexOfFirst { it.id == leg.id } })
            ?: return
        if (index < 0) return
        val leg = journey.legs[index]
        boardedLegs += leg.id
        missedInARow = 0
        val at = Date.now()
        val boarded = journey.boardedManually(index, at)
        apply(if (boarded.legs[index].departure > at) boarded.departed(index, 0, at) else boarded)
        sensors.boarded(journey.legs[index], at)
        leg.line?.let { notice = t("Vous êtes dans le %@ : le trajet suit votre rame.", it.displayName) }
        tick()
    }

    /** « Je suis descendu » : la section se termine maintenant. */
    fun alighted() {
        val index = progress.legIndex ?: return
        if (progress.phase != Phase.riding) return
        boardedLegs += journey.legs[index].id
        apply(journey.alightedManually(index, Date.now()))
        sensors.reset()
        tick()
    }

    /** Nouvel itinéraire : depuis l'arrêt donné, sinon depuis la position (ou la gare estimée). */
    fun replan(fromStop: Place? = null, announce: Boolean = true) {
        if (isReplanning) return
        val to = journey.destination ?: return
        isReplanning = true
        model.scope.launch {
            try {
                val here = model.location.coordinate?.let { Place.currentLocation(it) }
                val from = fromStop ?: here ?: estimatedPlace ?: journey.origin ?: return@launch
                val request = JourneyRequest(from = from, to = to, wheelchair = model.wheelchair)
                val found = model.service.journeys(request).map { it.naming(from, to) }
                val time = Date.now()
                val best = found.filter { it.departure >= time - 60 }.minByOrNull { it.arrival.seconds } ?: found.firstOrNull()
                if (best == null) {
                    notice = t("Recalcul impossible : %@", AppModel.message(TransitError.NoSolution))
                    return@launch
                }
                if (stopped) return@launch
                replaceRoute(best)
                notice = if (fromStop == null && here != null) t("Itinéraire recalculé depuis votre position") else t("Itinéraire recalculé")
                if (announce) say(VoiceScript.start(best, time), force = true)
                tick()
            } catch (error: Exception) {
                notice = t("Recalcul impossible : %@", AppModel.message(error))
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
        val fix = if (isDemo) null else freshFix
        var p = TripTracker.progress(journey, time, fix?.coordinate, fix?.accuracy)
        if (!isDemo && arrivedAt == null && p.phase != Phase.arrived) {
            val adjusted = adjustBoarding(p, time, fix)
            if (adjusted != journey) {
                apply(adjusted)
                p = TripTracker.progress(journey, time, fix?.coordinate, fix?.accuracy)
            }
            val refined = sensors.refine(journey, p, fix, time, boardedLegs)
            if (refined != journey) {
                apply(refined)
                p = TripTracker.progress(journey, time, fix?.coordinate, fix?.accuracy)
            }
        }
        if (!isDemo) {
            if (passed?.legID != p.leg?.id) passed = null
            passed = TripTracker.passedStop(p, fix?.coordinate, fix?.accuracy, passed) ?: passed
            TripTracker.keepPassed(p, passed)
        }
        progress = p
        sharing.check()
        saveActive()
        if (runningSensors && !hasArrived && model.location.isAuthorized) {
            val saving = tunnel.update(time, p.phase == Phase.riding, p.leg?.line?.mode, p.position,
                p.stopsRemaining, fix != null && fix.accuracy <= 150 && fix.at >= time - 5)
            if (saving != gpsSaving) {
                gpsSaving = saving
                model.location.start(precise = !saving, saving = saving)
            }
        }
        stopState = currentStop(p, time, fix)
        diagnostics.sample(p, fix, motion, stopState)
        texts = TripTexts.make(p, journey, time)
        announce(p, time)
        alertBeforeAlighting(p, time)
        if (p.phase == Phase.arrived) {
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
        val key = p.milestone + "|" + texts.bigValue + "|" + texts.headline
        if (key != milestone) {
            milestone = key
            GuidanceNotifications.update(context, this)
        }
    }

    private fun broadcastVehicle(p: TripProgress, time: Date, fix: Fix?) {
        val ride = p.leg?.takeIf { model.shareRide && p.phase == Phase.riding && it.id in boardedLegs }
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
        if (recent != null && time - checkedAt > 4 && (speed ?: 0.0) >= 4 && walking < 2) {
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
        return guard.adjust(journey, p, time, boardedLegs,
            recent?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) }, speed, walking,
            sensors.motion(time), if (key == departuresKey) departures else emptyList())
    }

    private fun currentStop(p: TripProgress, time: Date, fix: Fix?): StopState {
        val leg = p.leg
        if (p.phase != Phase.riding || leg == null) {
            dock.reset()
            return StopState.Moving
        }
        val fresh = fix?.takeIf { !isDemo && time - it.at in 0.0..14.0 && it.accuracy <= 50 }
        val speed = sensors.measuredSpeed(fresh)
        return dock.apply(TripTracker.stopState(p, time, fresh?.coordinate, speed, fresh?.speedAccuracy),
            leg, time, fresh?.coordinate, fresh?.accuracy, speed, fresh?.speedAccuracy,
            sensors.motion(time), sensors.motionSince)
    }

    private fun announce(p: TripProgress, time: Date) {
        val key = "${p.phase.name}-${p.legIndex ?: -1}"
        val previous = stepKey
        stepKey = key
        // Le message de départ a déjà dit la première étape.
        if (previous == null && p.phase != Phase.arrived) return
        if (key != previous) {
            VoiceScript.step(p, journey, boarding, time)?.let { say(it) }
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
                    model.voice.say(VoiceScript.spoken(it), interrupt = left == 0)
                }
            }
            val departed = state is StopState.Departing && left == 1
            val moving = state == StopState.Moving && p.stopsRemaining == 1 &&
                (isDemo || motion == TrainMotionPhase.moving || (freshFix?.speed ?: 0.0) > 3.0)
            if ((departed || moving) && said.add("descente-${leg.id}")) say(VoiceScript.nextIsAlighting(arrival))
        }
        upcomingTransit?.let { leg ->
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
    private fun alertBeforeAlighting(p: TripProgress, time: Date) {
        if (p.phase != Phase.riding) return
        for (alert in TripAlerts.alighting(journey)) {
            if (alert.date <= time && alert.date > time - 120.0 && alerted.add(alert.id)) {
                GuidanceNotifications.alert(context, alert.id, alert.title, alert.body)
            }
        }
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
        replan(leg.boardingStop?.let { Continuation.replanStart(it) }, announce = true)
    }

    private fun arrived(time: Date) {
        val at = arrivedAt
        if (at == null) {
            arrivedAt = time
            alternatives.reset()
            model.store.setString("guidage.enCours", null)
            sensors.stop()
            diagnostics.finish()
            record(time)
            model.location.stop()
            return
        }
        // Dix minutes après l'arrivée, le guidage se ferme tout seul.
        if (time.timeIntervalSince(at) > 600) end()
    }

    private fun record(time: Date) {
        if (recorded || isDemo) return
        recorded = true
        val route = if (past.isEmpty()) journey else journey.copy(legs = past + journey.legs)
        val passes = RidePasses().completed(model.account.validations, route, time)
        val records = TripRecord.records(route, time, passes, boardedLegs)
        for (record in records) {
            val previous = model.history.trips.firstOrNull { it.id == record.id }
            model.history.add(if (previous == null) record else record.keepingExit(previous))
        }
    }

    private fun say(text: String, force: Boolean = false) {
        model.voice.say(VoiceScript.spoken(text), force = force)
    }

    /** Un horaire recalé (temps réel, bouton) : l'arrivée annoncée si elle bouge de 3 minutes ou plus. */
    private fun apply(updated: Journey) {
        if (stopped) return
        journey = updated
        val change = updated.arrival.timeIntervalSince(announcedArrival)
        if (abs(change) >= 180 && progress.phase != Phase.arrived) {
            announcedArrival = updated.arrival
            say(VoiceScript.arrivalChanged(updated, change))
        }
    }

    // Temps réel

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
        if (progress.phase != Phase.riding || progress.legIndex != index || journey.legs.getOrNull(index)?.id != leg.id) return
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
        if (abs(delta) < 30) return
        // Le temps réel ne clôt jamais la section : une avance qui ferait arriver dans moins de 30 s vient d'une autre rame.
        if (delta < 0 && current.stops[last].arrival + delta < time + 30.0) return
        val fix = freshFix
        if (fix != null && !Realtime.isPlausibleOnTheRoad(current.stops[last].arrival + delta, current, fix.coordinate, fix.accuracy, time)) return
        val nextStop = current.stops.indexOfFirst { it.arrival > time }.let { if (it < 0) last else it }
        val from = current.realtimeShiftStart(nextStop, delta, time)
        if (from > last) return
        apply(journey.delayed(delta, index, from))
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
        if (boarding == null) boarding = BoardingInfo.make(leg, departures)
        val key = "${stop.id}|${leg.line?.id ?: ""}"
        if (key == departuresKey && Date.now().timeIntervalSince(departuresFetchedAt) < 30) return
        if (key != departuresKey) departures = emptyList()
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
        val time = Date.now()
        departures = found.filter { it.time >= time - 60.0 }
        boarding = BoardingInfo.make(leg, found)
        val index = journey.legs.indexOfFirst { it.id == leg.id }
        if (index < 0) return
        val delta = departureCorrection(index, found) ?: return
        if (abs(delta) < 30) return
        val departs = journey.legs[index].departure + delta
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
