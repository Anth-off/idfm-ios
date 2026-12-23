package com.anthoff.ligne.journeys

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.NotificationsActive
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
import androidx.compose.ui.text.style.TextAlign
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
import com.anthoff.ligne.ui.CircleButton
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
fun JourneyDetailScreen(model: AppModel, journey: Journey, onBack: () -> Unit, onStartGuidance: (Journey) -> Unit) {
    BackHandler(onBack = onBack)
    val steps = remember(journey) { RouteSteps.make(journey) }
    var expanded by remember { mutableStateOf(setOf<String>()) }

    Box(Modifier.fillMaxSize()) {
        Column(
            Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(top = 8.dp, bottom = 130.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                CircleButton(Icons.AutoMirrored.Rounded.ArrowBack, t("Retour"), size = 40.dp, onClick = onBack)
                Text(t("Détail du trajet"), color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold,
                    textAlign = TextAlign.Center, modifier = Modifier.weight(1f))
                journey.destination?.takeIf { place -> model.favorites.none { it.place.id == place.id } }?.let { place ->
                    CircleButton(Icons.Rounded.StarBorder, t("Ajouter aux favoris"), size = 40.dp) {
                        model.addFavorite(place)
                        Toasts.show(t("« %@ » ajouté aux favoris", LigneFormat.shortName(place.name)))
                    }
                }
            }
            Summary(journey)
            if (model.config.mapboxToken != null) com.anthoff.ligne.map.RouteMap(journey)
            var focus by remember { mutableStateOf<com.anthoff.ligne.core.LineInfo?>(null) }
            focus?.let { com.anthoff.ligne.traffic.LineDetails(model, it) { focus = null } }
            com.anthoff.ligne.ui.ScrollingChips {
                for (line in journey.lines.distinctBy { it.id ?: it.code }) {
                    com.anthoff.ligne.ui.ChipButton(line.displayName, isOn = false) { focus = line }
                }
            }
            Card(Modifier.fillMaxWidth(), padding = 18.dp, radius = 24.dp) {
                steps.forEachIndexed { index, step ->
                    val leg = step.legIndex?.let { journey.legs.getOrNull(it) }
                    StepRow(
                        step = step,
                        leg = leg,
                        isLast = index == steps.size - 1,
                        isExpanded = step.id in expanded,
                        onToggle = { expanded = if (step.id in expanded) expanded - step.id else expanded + step.id },
                    )
                }
            }
            com.anthoff.ligne.home.NearbyBikes(model, journey.destination?.coordinate)
        }
        Row(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(Palette.background.copy(alpha = 0.96f))
                .padding(horizontal = 20.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            CircleButton(Icons.Rounded.NotificationsActive, t("Me prévenir quand partir"), size = 56.dp, border = true) {
                Toasts.show(model.scheduleLeaveReminder(journey))
            }
            PrimaryButton(t("Démarrer le guidage"), Modifier.weight(1f), icon = Icons.Rounded.Navigation) { onStartGuidance(journey) }
        }
    }
}

@Composable
private fun Summary(journey: Journey) {
    val walking = journey.legs.filter { it.kind == Leg.Kind.walk || it.kind == Leg.Kind.transfer }.sumOf { it.duration }
    val riding = journey.transitLegs.sumOf { it.duration }
    Card(Modifier.fillMaxWidth(), padding = 18.dp, radius = 24.dp) {
        Text(t("Arrivée prévue à"), color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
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
        Spacer(Modifier.height(14.dp))
        Row(Modifier.fillMaxWidth()) {
            Fact(t("Durée"), LigneFormat.duration(journey.duration), Modifier.weight(1f))
            Fact(t("Changements"), if (journey.transitLegs.size <= 1) t("Direct") else "${journey.transitLegs.size - 1}", Modifier.weight(1f))
            Fact(t("À pied"), "${LigneFormat.duration(walking)} · ${formatDistance(journey.walkingDistance)}", Modifier.weight(1.4f))
        }
        Spacer(Modifier.height(12.dp))
        Row(Modifier.fillMaxWidth()) {
            Fact(t("Attente"), if (journey.waitingDuration >= 60) LigneFormat.duration(journey.waitingDuration) else t("Aucune"), Modifier.weight(1f))
            Fact(t("En transport"), "${LigneFormat.duration(riding)} · ${formatDistance(journey.transitDistance)}", Modifier.weight(1f))
            Fact(
                if (journey.fareCents == null) t("Horaires") else t("Tarif"),
                journey.fareCents?.let { LigneFormat.fare(it) } ?: if (journey.legs.any { it.isRealtime }) t("Temps réel") else t("Théoriques"),
                Modifier.weight(1.4f),
            )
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
private fun StepRow(step: RouteStep, leg: Leg?, isLast: Boolean, isExpanded: Boolean, onToggle: () -> Unit) {
    val color = step.line?.let { hex(it.colorHex) } ?: Palette.walk
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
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
            Text(step.title, color = Palette.text, fontSize = 16.sp, fontWeight = FontWeight.Bold)
            val line = step.line
            if (step.kind == RouteStep.Kind.ride && line != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LineBadge(line, 24.dp)
                    Text(line.displayName, color = Palette.textSecondary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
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
                    if (isExpanded) t("Masquer les %lld arrêts intermédiaires", count) else t("Voir les %lld arrêts intermédiaires", count),
                    isExpanded, onToggle,
                )
                if (isExpanded) {
                    for (stop in leg.intermediateStops) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(LigneFormat.time(stop.arrival), color = Palette.muted, fontSize = 13.sp)
                            Text(LigneFormat.shortName(stop.name), color = Palette.textSecondary, fontSize = 13.sp)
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
        )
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
        Text(title, color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        Icon(Icons.Rounded.ExpandMore, null, tint = Palette.muted, modifier = Modifier.size(16.dp).rotate(if (isExpanded) 180f else 0f))
    }
}
