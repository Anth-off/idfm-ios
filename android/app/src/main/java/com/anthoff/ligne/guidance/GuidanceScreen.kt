package com.anthoff.ligne.guidance

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Departure
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.TripProgress.Phase
import com.anthoff.ligne.core.tr
import com.anthoff.ligne.ui.Card
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.DemoBadge
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LegChain
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.LiveDot
import com.anthoff.ligne.ui.NoticeBanner
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.PrimaryButton
import com.anthoff.ligne.ui.Spinner
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

/** Le guidage plein écran : l'étape en cours en grand, la suite, les prochains passages, et les boutons du trajet. */
@Composable
fun GuidanceScreen(model: AppModel, session: GuidanceSession) {
    BackHandler { model.minimizeGuidance() }
    var confirmStop by remember { mutableStateOf(false) }
    var share by remember { mutableStateOf(false) }
    if (share) ShareDialog(session) { share = false }
    val p = session.progress
    val texts = session.texts
    val line = texts.line
    val accent = line?.let { hex(it.colorHex) } ?: Palette.text

    Column(
        Modifier
            .fillMaxSize()
            .background(Palette.background)
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp)
            .padding(top = 8.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            CircleButton(Icons.Rounded.ExpandMore, t("Réduire le guidage"), size = 40.dp) { model.minimizeGuidance() }
            Column(Modifier.weight(1f)) {
                Eyebrow(t("Guidage"))
                Text(
                    session.journey.destination?.let { LigneFormat.shortName(it.name) } ?: t("Votre trajet"),
                    color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            CircleButton(Icons.Rounded.Share, t("Partager le trajet"), size = 40.dp) { share = true }
            CircleButton(
                if (model.voice.isEnabled) Icons.AutoMirrored.Rounded.VolumeUp else Icons.AutoMirrored.Rounded.VolumeOff,
                t("Guidage vocal"), size = 40.dp,
            ) { model.voice.setVoiceEnabled(!model.voice.isEnabled) }
            CircleButton(Icons.Rounded.Close, t("Arrêter le guidage"), size = 40.dp) { confirmStop = true }
        }

        if (model.offline && !session.isDemo) com.anthoff.ligne.ui.SmallText(t("Hors connexion · Le guidage continue avec les dernières données reçues."))
        session.notice?.let { NoticeBanner(it, isInfo = true) { session.notice = null } }

        // L'étape en cours, en grand.
        Card(Modifier.fillMaxWidth(), padding = 20.dp, radius = 28.dp) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PhaseIcon(p.phase, line)
                Text(texts.caption, color = Palette.muted, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            }
            Spacer(Modifier.height(8.dp))
            AnimatedContent(texts.headline, transitionSpec = { fadeIn() togetherWith fadeOut() }, label = "étape") { headline ->
                Text(headline, color = Palette.text, fontSize = 28.sp, fontWeight = FontWeight.Bold, lineHeight = 32.sp)
            }
            if (texts.bigValue.isNotEmpty()) {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(texts.bigValue, style = Fonts.display(84.sp), color = accent)
                    if (texts.bigUnit.isNotEmpty()) {
                        Text(texts.bigUnit, color = Palette.textSecondary, fontSize = 22.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 16.dp))
                    }
                }
            }
            if (p.phase == Phase.riding) StationStrip(p, session.stopState, accent)
            texts.next?.let { Text(it, color = Palette.textSecondary, fontSize = 15.sp,
                modifier = Modifier.padding(top = if (p.phase == Phase.riding) 8.dp else 0.dp)) }
            Spacer(Modifier.height(14.dp))
            val fraction by animateFloatAsState(p.journeyFraction.toFloat().coerceIn(0f, 1f), label = "progression")
            LinearProgressIndicator(
                progress = { fraction },
                modifier = Modifier.fillMaxWidth().height(6.dp).clip(CircleShape),
                color = accent,
                trackColor = Palette.track,
                strokeCap = StrokeCap.Round,
                drawStopIndicator = {},
            )
            Spacer(Modifier.height(8.dp))
            Row {
                Text(
                    t("Arrivée prévue à") + " " + LigneFormat.time(session.journey.arrival),
                    color = Palette.muted, fontSize = 13.sp, modifier = Modifier.weight(1f),
                )
                val late = session.journey.arrival.timeIntervalSince(session.plannedArrival)
                if (kotlin.math.abs(late) >= 60) {
                    Text(
                        if (late > 0) "+${LigneFormat.minutes(late)} min" else "−${LigneFormat.minutes(-late)} min",
                        color = if (late > 0) Palette.warning else Palette.live, fontSize = 13.sp, fontWeight = FontWeight.Bold,
                    )
                }
            }
        }

        if (session.sharing.link != null) {
            ChipButton(t(if (session.sharing.stale) "Partage interrompu" else "Partage en direct actif")) { share = true }
        }
        if (model.config.mapboxToken != null) com.anthoff.ligne.map.RouteMap(session.journey, p)
        // Les boutons restent accessibles si la détection a raté un arrêt.
        if (session.sharing.pending != null) {
            com.anthoff.ligne.ui.ScrollingChips {
                ChipButton(t("Prévenir mes proches")) { share = true }
                ChipButton(t("Plus tard"), isOn = false) { session.sharing.acknowledge() }
            }
        }
        Actions(session)
        RideTools(model, session)
        if (p.phase == Phase.riding && model.crowdClient != null && p.leg?.vehicleJourneyID != null) {
            var report by remember { mutableStateOf(false) }
            ChipButton(t("Signaler l’affluence à bord"), isOn = report) { report = !report }
            if (report) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (level in com.anthoff.ligne.core.CrowdLevel.entries) {
                        ChipButton(level.title) { report = false; session.reportCrowding(level) }
                    }
                }
            }
        }

        // Prochains passages au quai de la prochaine ligne.
        val upcoming = session.upcomingTransit
        val upcomingLine = upcoming?.line
        if (upcoming != null && upcomingLine != null) {
            Card(Modifier.fillMaxWidth().animateContentSize()) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(upcomingLine, 26.dp)
                    Column(Modifier.weight(1f)) {
                        Text(
                            session.boarding?.title ?: tr("direction %@", upcomingLine.shortDirection).replaceFirstChar { it.uppercase() },
                            color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            LigneFormat.shortName(upcoming.boardingStop?.name ?: ""),
                            color = Palette.muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                if (session.departures.isEmpty()) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Spinner(14.dp, Palette.muted)
                        Text(t("Recherche des prochains passages…"), color = Palette.muted, fontSize = 13.sp)
                    }
                } else {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (departure in session.departures.take(4)) DepartureRow(departure, session)
                    }
                }
            }
        }

        // Le trajet entier.
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Votre trajet"))
            Spacer(Modifier.height(10.dp))
            LegChain(session.journey)
            Spacer(Modifier.height(10.dp))
            Text(
                "${LigneFormat.time(session.journey.departure)} → ${LigneFormat.time(session.journey.arrival)} · ${LigneFormat.duration(session.journey.duration)}",
                color = Palette.textSecondary, fontSize = 14.sp,
            )
        }

        if (session.hasArrived) {
            PrimaryButton(t("Terminer le guidage"), icon = Icons.Rounded.Flag) { model.stopGuidance() }
        }
    }

    if (confirmStop) {
        AlertDialog(
            onDismissRequest = { confirmStop = false },
            title = { Text(t("Arrêter le guidage ?")) },
            confirmButton = {
                TextButton({
                    confirmStop = false
                    model.stopGuidance(undoable = true)
                }) { Text(t("Arrêter le guidage")) }
            },
            dismissButton = { TextButton({ confirmStop = false }) { Text(t("Annuler")) } },
            containerColor = Palette.surfaceRaised,
        )
    }
}

@Composable
private fun PhaseIcon(phase: Phase, line: com.anthoff.ligne.core.LineInfo?) {
    when {
        phase == Phase.riding && line != null -> LineBadge(line, 26.dp)
        phase == Phase.walking || phase == Phase.transfer || phase == Phase.notStarted ->
            Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = Palette.text, modifier = Modifier.size(22.dp))
        phase == Phase.arrived -> Icon(Icons.Rounded.Flag, null, tint = Palette.live, modifier = Modifier.size(22.dp))
        line != null -> LineBadge(line, 26.dp)
        else -> Icon(Icons.Rounded.Train, null, tint = Palette.text, modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun Actions(session: GuidanceSession) {
    val p = session.progress
    if (p.phase == Phase.arrived) return
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        val line = if (p.phase == Phase.riding) p.leg?.line else session.upcomingTransit?.line
        if (p.phase == Phase.riding) {
            ChipButton(t("Je suis descendu"), icon = Icons.Rounded.Stop) { session.alighted() }
        } else if (line != null) {
            ChipButton(t("Je suis dans le %@", line.displayName), icon = Icons.Rounded.Train) { session.boarded() }
        }
        if (session.isReplanning) {
            Spinner(16.dp, Palette.muted)
        } else {
            ChipButton(t("Recalculer"), icon = Icons.Rounded.Refresh, isOn = false) { session.replan() }
        }
    }
}

@Composable
private fun DepartureRow(departure: Departure, session: GuidanceSession) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.width(64.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (departure.isRealtime) LiveDot(size = 6.dp)
                Text(
                    LigneFormat.countdown(departure.time, session.now),
                    color = if (departure.isRealtime) Palette.live else Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold,
                )
            }
        }
        Text(
            LigneFormat.shortName(departure.direction),
            color = Palette.textSecondary, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
        )
        departure.platform?.let {
            Text(
                t("Voie %@", it), color = Palette.text, fontSize = 12.sp, fontWeight = FontWeight.Bold,
                modifier = Modifier.clip(RoundedCornerShape(6.dp)).background(Palette.surfaceRaised).padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
        Text(LigneFormat.time(departure.time), color = Palette.muted, fontSize = 13.sp)
    }
}

/** Le guidage réduit : une barre en bas de l'app pour y revenir, avec l'étape en cours. */
@Composable
fun GuidanceBar(model: AppModel, session: GuidanceSession, modifier: Modifier = Modifier) {
    val texts = session.texts
    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(Palette.surfaceRaised)
            .pressable(0.98f) { model.expandGuidance() }
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        PhaseIcon(session.progress.phase, texts.line)
        Column(Modifier.weight(1f)) {
            Text(texts.caption, color = Palette.muted, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Text(texts.headline, color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (texts.bigValue.isNotEmpty()) {
            Text("${texts.bigValue} ${texts.bigUnit}".trim(), color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold)
        }
    }
}
