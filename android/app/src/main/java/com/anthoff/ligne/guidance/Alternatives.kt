package com.anthoff.ligne.guidance

import androidx.compose.runtime.*
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.*

/** Surveille la correspondance, les travaux et les longues attentes sans remplacer un trajet à l'insu du voyageur. */
internal class Alternatives(private val model: AppModel, private val session: GuidanceSession) {
    var proposal by mutableStateOf<RideAlternative?>(null)
        private set
    var warning by mutableStateOf<String?>(null)
        private set
    private var ignored: String? = null
    private var last = Date.distantPast
    private var job: Job? = null
    private var step: Pair<TripProgress.Phase, String?>? = null

    fun dismiss() {
        ignored = proposal?.reason
        proposal = null
    }

    fun reset() {
        job?.cancel()
        job = null
        warning = null
        ignored = null
        proposal = null
        last = Date.distantPast
    }

    fun check(p: TripProgress, time: Date) {
        val currentStep = p.phase to p.leg?.id
        if (currentStep != step) {
            reset()
            step = currentStep
        }
        if (proposal?.valid(p, time) == false) proposal = null
        if (session.isDemo || time - last < 90 || session.isReplanning || job?.isActive == true || p.phase == TripProgress.Phase.arrived) return
        last = time
        val route = session.journey
        val destination = route.destination ?: return
        val current = p.legIndex ?: 0
        val riding = p.phase == TripProgress.Phase.riding
        val ride = p.leg?.takeIf { riding }
        val next = p.nextStop?.takeIf { riding }
        val index = if (ride == null || next == null) -1 else ride.stops.indexOfFirst { it.id == next.id }
        if (ride != null && index < 1) return
        val wait = EarlierOption.nextWait(route, time, if (riding) current else null)
        val broken = route.firstBrokenConnection(time) != null
        val fix = model.location.coordinate
        val approaching = if (ride == null) p.nextTransitLeg else null
        val target = approaching?.boardingStop?.coordinate
        val risk = fix != null && approaching != null && target != null &&
            (p.phase == TripProgress.Phase.walking || p.phase == TripProgress.Phase.transfer) &&
            Missed.walkingRisk(fix, target, approaching.line?.mode?.atStopTolerance ?: 40.0, approaching.departure, time)
        job = model.scope.launch {
            val traffic = runCatching { model.currentTrafficFeed() }.getOrNull()
            runCatching { model.community.refresh() }
            ensureActive()
            if (session.progress.phase != p.phase || session.progress.leg?.id != p.leg?.id) return@launch
            val lines = route.legs.drop(current).mapNotNull { it.line }
            val blocked = lines.firstOrNull { traffic?.line(it)?.level == TrafficLevel.blocked }
            val report = model.community.reports.firstOrNull { item ->
                item.confirmed && lines.any { item.concerns(it, it.direction) }
            }
            val reason = when {
                blocked != null -> t("Trafic interrompu") + " · " + blocked.displayName
                broken -> t("Correspondance compromise")
                risk -> t("Tu risques de manquer le prochain départ.")
                report != null -> report.summary
                else -> null
            }
            warning = reason
            if (reason == null && (wait?.second ?: 0.0) < EarlierOption.longWait) return@launch
            if (proposal != null || (reason != null && ignored == reason)) return@launch
            val start = next?.let { Continuation.replanStart(it) } ?: fix?.let(Place::currentLocation)
                ?: session.estimatedPlace ?: route.origin ?: return@launch
            val earliest = maxOf(time, next?.arrival ?: time)
            val request = JourneyRequest(start, destination, earliest, wheelchair = model.wheelchair,
                avoidLines = listOfNotNull(blocked?.id))
            val options = runCatching { model.service.journeys(request) }.getOrNull()?.filter {
                (it.transitLegs.firstOrNull()?.departure ?: it.departure) >= earliest - 30
            } ?: return@launch
            ensureActive()
            val best = when {
                reason == null -> EarlierOption.pick(options, route, earliest)
                ride != null -> Continuation.bestContinuation(options, ride, index)
                else -> options.minByOrNull { it.arrival }
            } ?: return@launch
            if (best.id == route.id || (reason == null && best.arrival > session.journey.arrival - EarlierOption.minGain)) return@launch
            val candidate = if (ride != null) route.splicing(ride, index, best) else best
            val message = reason ?: EarlierOption.reason(best, route)
            val alternative = RideAlternative(candidate.naming(if (ride != null) ride.from else start, destination),
                message, ride?.id, next?.id)
            if (message != ignored && alternative.valid(session.progress, Date.now())) proposal = alternative
        }
    }
}
