package com.anthoff.ligne.journeys

import androidx.compose.ui.draw.alpha
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.SwapHoriz
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LegStatus
import com.anthoff.ligne.core.TripProgress.Phase
import com.anthoff.ligne.core.distance
import com.anthoff.ligne.core.delay
import com.anthoff.ligne.guidance.GuidanceSession
import com.anthoff.ligne.ui.JourneySheet
import com.anthoff.ligne.ui.SegmentBar
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.Leg
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.RouteStep
import com.anthoff.ligne.core.RouteSteps
import com.anthoff.ligne.core.intermediateStops
import com.anthoff.ligne.core.transitDistance
import com.anthoff.ligne.core.waitingDuration
import com.anthoff.ligne.core.walkingDistance
import com.anthoff.ligne.ui.Card
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.LiveDot
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.PrimaryButton
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.Toasts
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import java.text.NumberFormat

/** Une distance lisible : « 350 m », « 1,2 km ». */
fun formatDistance(meters: Double): String {
    if (meters < 1000) return "${(Math.round(meters / 10.0) * 10).coerceAtLeast(10)} m"
    val format = NumberFormat.getNumberInstance(Texts.locale).apply { maximumFractionDigits = 1; minimumFractionDigits = 0 }
    return "${format.format(meters / 1000)} km"
}

/** Le détail d'un itinéraire : arrivée, chiffres clés, et chaque étape (ligne, arrêts, marche), puis le guidage. */
@Composable
fun JourneyDetailScreen(
    model: AppModel,
    journey: Journey,
    onBack: () -> Unit,
    session: GuidanceSession? = null,
    onStartGuidance: ((Journey) -> Unit)? = null,
) {
    val steps = remember(journey) { RouteSteps.make(journey) }
    var expanded by remember { mutableStateOf(setOf<String>()) }
    var focus by remember { mutableStateOf<com.anthoff.ligne.core.LineInfo?>(null) }
    val finished = session?.hasArrived == true
    val phase = session?.progress?.phase
    val now = session?.now
    JourneySheet(t(if (finished) "Bilan du trajet" else "Détail du trajet"), onBack) {
        Box(Modifier.fillMaxWidth().weight(1f)) {
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
                    .padding(top = 8.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                Summary(journey, finished, session?.plannedArrival)
                Column {
                    steps.forEachIndexed { index, step ->
                        val next = steps.getOrNull(index + 1)?.time ?: journey.arrival
                        val status = when {
                            finished -> LegStatus.done
                            now == null || phase == Phase.notStarted || step.kind == RouteStep.Kind.arrive -> LegStatus.upcoming
                            next <= now -> LegStatus.done
                            step.time <= now -> LegStatus.current
                            else -> LegStatus.upcoming
                        }
                        StepRow(step, step.legIndex?.let { journey.legs.getOrNull(it) }, index == steps.lastIndex,
                            status, now, step.id in expanded) {
                            expanded = if (step.id in expanded) expanded - step.id else expanded + step.id
                        }
                    }
                }
                val last = journey.legs.indexOfLast { it.kind == Leg.Kind.transit }
                if (!finished && last >= 0 && journey.legs.drop(last + 1).filter { it.kind == Leg.Kind.walk }.sumOf { it.duration } >= 480) {
                    journey.legs[last].alightingStop?.coordinate?.let { com.anthoff.ligne.home.NearbyBikes(model, it) }
                }
                // Les raccourcis Android restent disponibles sous le déroulé.
                com.anthoff.ligne.ui.ScrollingChips {
                    journey.lines.distinctBy { it.id ?: it.code }.forEach { line ->
                        com.anthoff.ligne.ui.ChipButton(line.displayName, isOn = false) { focus = line }
                    }
                    journey.destination?.takeIf { place -> model.favorites.none { it.place.id == place.id } }?.let { place ->
                        com.anthoff.ligne.ui.ChipButton(t("Ajouter aux favoris"), icon = Icons.Rounded.StarBorder) {
                            model.addFavorite(place)
                            Toasts.show(t("« %@ » ajouté aux favoris", LigneFormat.shortName(place.name)))
                        }
                    }
                }
                if (model.config.mapboxToken != null) com.anthoff.ligne.map.RouteMap(journey, session?.progress)
                if (onStartGuidance != null) {
                    PrimaryButton(t("Démarrer le guidage"), icon = Icons.Rounded.Navigation) { onStartGuidance(journey) }
                }
            }
            focus?.let { com.anthoff.ligne.traffic.LineDetails(model, it) { focus = null } }
        }
    }
}

@Composable
private fun Summary(journey: Journey, finished: Boolean, planned: Date?) {
    val walking = journey.legs.filter { it.kind == Leg.Kind.walk || it.kind == Leg.Kind.transfer }.sumOf { it.duration }
    val riding = journey.transitLegs.sumOf { it.duration }
    Card(Modifier.fillMaxWidth(), padding = 18.dp, radius = 24.dp) {
        Text(t(if (finished) "Arrivé à" else "Arrivée prévue à"), color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(LigneFormat.time(journey.arrival), style = Fonts.display(44.sp), color = Palette.text)
            journey.destination?.let { dest ->
                Text(LigneFormat.shortName(dest.name), fontSize = 17.sp, color = Palette.text, fontWeight = FontWeight.Bold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        Text(
            t("Départ %@%@", LigneFormat.time(journey.departure), journey.origin?.let { " · " + LigneFormat.shortName(it.name) } ?: ""),
            color = Palette.textSecondary, fontSize = 14.sp,
        )
        if (planned != null) {
            val delta = journey.arrival.timeIntervalSince(planned)
            LigneFormat.delay(delta)?.let { shift ->
                Text(t(if (delta > 0) "Retard de %@ sur l’heure annoncée au départ (%@)" else "Avance de %@ sur l’heure annoncée au départ (%@)",
                    shift.drop(1), LigneFormat.time(planned)), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    color = if (delta > 0) Palette.warning else Palette.live, modifier = Modifier.padding(top = 12.dp))
            }
        }
        SegmentBar(journey, Modifier.padding(vertical = 14.dp))
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Fact(t("Durée"), LigneFormat.duration(journey.duration), Modifier.weight(1f))
                Fact(t("Changements"), if (journey.transitLegs.size <= 1) t("Direct") else "${journey.transitLegs.size - 1}", Modifier.weight(1f))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Fact(t("À pied"), "${LigneFormat.duration(walking)} · ${LigneFormat.distance(journey.walkingDistance)}", Modifier.weight(1f))
                Fact(t("Attente"), if (journey.waitingDuration >= 60) LigneFormat.duration(journey.waitingDuration) else t("Aucune"), Modifier.weight(1f))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Fact(t("En transport"), "${LigneFormat.duration(riding)} · ${LigneFormat.distance(journey.transitDistance)}", Modifier.weight(1f))
                Fact(if (journey.fareCents == null) t("Horaires") else t("Tarif"),
                    journey.fareCents?.let { LigneFormat.fare(it) } ?: if (journey.legs.any { it.isRealtime }) t("Temps réel") else t("Prévus"),
                    Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun Fact(title: String, value: String, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, color = Palette.muted, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
        Text(value, color = Palette.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 2)
    }
}

/** Une étape : l'heure à gauche, le fil du trajet (couleur de la ligne, pointillés à pied), la phrase. */
@Composable
private fun StepRow(step: RouteStep, leg: Leg?, isLast: Boolean, status: LegStatus, now: Date?,
                    isExpanded: Boolean, onToggle: () -> Unit) {
    val color = step.line?.let { hex(it.colorHex) } ?: Palette.walk
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).alpha(if (status == LegStatus.done) 0.5f else 1f), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.width(46.dp).padding(top = 2.dp), horizontalAlignment = Alignment.End) {
            Text(LigneFormat.time(step.time), color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold)
            step.plannedTime?.let {
                Text(LigneFormat.time(it), color = Palette.muted, fontSize = 11.sp, textDecoration = TextDecoration.LineThrough)
            }
        }
        Rail(step, color, isLast)
        Column(
            Modifier.weight(1f).padding(bottom = if (isLast) 0.dp else 22.dp).animateContentSize(),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(step.title, color = Palette.text, fontSize = 16.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                when (status) {
                    LegStatus.done -> Icon(Icons.Rounded.CheckCircleOutline, t("Terminé"), tint = Palette.live, modifier = Modifier.size(17.dp))
                    LegStatus.current -> Text(t("En cours"), fontSize = 11.sp, color = Palette.background, fontWeight = FontWeight.Bold,
                        modifier = Modifier.background(Palette.live, CircleShape).padding(7.dp, 3.dp))
                    else -> Unit
                }
            }
            val line = step.line
            if (step.kind == RouteStep.Kind.ride && line != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LineBadge(line, 24.dp)
                    Text(line.displayName, color = Palette.textSecondary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
                leg?.crowding?.let { Text(it.title, color = Palette.textSecondary, fontSize = 13.sp) }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    if (leg?.observedAt != null) {
                        Text(t("Position réelle"), color = Palette.live, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                    } else if (leg?.isRealtime == true) {
                        LiveDot(size = 6.dp)
                        Text(t("Temps réel"), color = Palette.live, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            for (detail in step.details) Text(detail, color = Palette.textSecondary, fontSize = 14.sp)
            if (leg != null && step.kind == RouteStep.Kind.ride && leg.intermediateStops.isNotEmpty()) {
                val count = leg.intermediateStops.size
                Disclosure(
                    when {
                        count == 1 -> t(if (isExpanded) "Masquer l’arrêt intermédiaire" else "Voir l’arrêt intermédiaire")
                        isExpanded -> t("Masquer les %lld arrêts intermédiaires", count)
                        else -> t("Voir les %lld arrêts intermédiaires", count)
                    },
                    isExpanded, onToggle,
                )
                if (isExpanded) {
                    leg.stops.forEachIndexed { index, stop ->
                        val end = index == 0 || index == leg.stops.lastIndex
                        val passed = now != null && status != LegStatus.upcoming && stop.departure <= now
                        Row(Modifier.fillMaxWidth().alpha(if (passed) 0.5f else 1f).padding(vertical = 3.dp),
                            horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(9.dp).background(if (end) Palette.text else Palette.surface, CircleShape)
                                .border(2.dp, color, CircleShape))
                            Text(LigneFormat.shortName(stop.name), color = if (end) Palette.text else Palette.textSecondary,
                                fontSize = 14.sp, fontWeight = if (end) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                            Text(LigneFormat.time(if (index == 0) stop.departure else stop.arrival), color = Palette.muted, fontSize = 13.sp)
                        }
                    }
                }
            } else if (leg != null && step.kind != RouteStep.Kind.ride && leg.instructions.isNotEmpty()) {
                Disclosure(if (isExpanded) t("Masquer le chemin à pied") else t("Voir le chemin à pied"), isExpanded, onToggle)
                if (isExpanded) {
                    for (instruction in leg.instructions) Text("· $instruction", color = Palette.textSecondary, fontSize = 13.sp)
                }
            }
        }
    }
}

@Composable
private fun Rail(step: RouteStep, color: Color, isLast: Boolean) {
    Column(Modifier.width(24.dp).fillMaxHeight(), horizontalAlignment = Alignment.CenterHorizontally) {
        val filled = step.kind == RouteStep.Kind.ride || step.kind == RouteStep.Kind.arrive
        Box(
            Modifier
                .padding(top = 3.dp)
                .size(16.dp)
                .clip(CircleShape)
                .background(if (filled) Palette.text else Palette.surface)
                .border(4.dp, if (step.kind == RouteStep.Kind.arrive) Palette.text else color, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            if (!filled) Icon(if (step.kind == RouteStep.Kind.walk) Icons.AutoMirrored.Rounded.DirectionsWalk else Icons.Rounded.SwapHoriz,
                null, tint = Palette.text, modifier = Modifier.size(10.dp))
        }
        if (!isLast) {
            Canvas(Modifier.width(5.dp).weight(1f)) {
                if (step.kind == RouteStep.Kind.ride) {
                    drawLine(color, Offset(size.width / 2, 0f), Offset(size.width / 2, size.height), strokeWidth = size.width, cap = StrokeCap.Round)
                } else {
                    drawLine(
                        Palette.walk, Offset(size.width / 2, 4f), Offset(size.width / 2, size.height), strokeWidth = 3.dp.toPx(),
                        cap = StrokeCap.Round, pathEffect = PathEffect.dashPathEffect(floatArrayOf(1f, 6.dp.toPx())),
                    )
                }
            }
        }
    }
}

@Composable
private fun Disclosure(title: String, isExpanded: Boolean, onToggle: () -> Unit) {
    Row(Modifier.pressable(0.97f, onClick = onToggle), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, color = Palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f, fill = false).padding(vertical = 5.dp))
        Icon(Icons.Rounded.ExpandMore, null, tint = Palette.muted, modifier = Modifier.size(16.dp).rotate(if (isExpanded) 180f else 0f))
    }
}
