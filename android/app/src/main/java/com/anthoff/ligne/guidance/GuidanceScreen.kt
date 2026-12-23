package com.anthoff.ligne.guidance

import androidx.compose.runtime.mutableIntStateOf
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Departure
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.TripProgress.Phase
import com.anthoff.ligne.core.tr
import com.anthoff.ligne.map.RouteCanvas
import com.anthoff.ligne.settings.SafetyPage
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
    val hasMap = model.config.mapboxToken != null
    var expanded by remember(session) { mutableStateOf(model.store.bool("guidage.panneau")) }
    var confirmStop by remember { mutableStateOf(false) }
    var share by remember { mutableStateOf(false) }
    var safety by remember { mutableStateOf(false) }
    var wholeMap by remember { mutableStateOf(false) }
    var top by remember { mutableIntStateOf(0) }
    var bottom by remember { mutableIntStateOf(0) }
    val p = session.progress
    fun panel(open: Boolean) {
        expanded = open
        model.store.setBool("guidage.panneau", open)
    }
    BackHandler { if (expanded) panel(false) else model.minimizeGuidance() }
    if (share) ShareDialog(session) { share = false }
    if (safety) SafetyPage(model) { safety = false }
    LaunchedEffect(session.alternatives.proposal, session.alternatives.warning, session.sharing.pending, session.hasArrived) {
        if (session.alternatives.proposal != null || session.alternatives.warning != null ||
            session.sharing.pending != null || session.hasArrived) expanded = true
    }
    if (wholeMap) Dialog(onDismissRequest = { wholeMap = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        RouteCanvas(session.journey, p, true) { wholeMap = false }
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(Palette.background)
        .windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal))) {
        val landscape = maxWidth > maxHeight
        val compact = landscape || maxHeight < 610.dp
        // Réserver la hauteur des commandes même lorsque l'utilisateur agrandit la police.
        val controls = 60.dp
        val reserved = if (landscape) 0 else bottom + with(LocalDensity.current) { controls.roundToPx() }
        if (hasMap) {
            RouteCanvas(session.journey, p, true, top, reserved, behindPanel = true) { wholeMap = true }
        } else {
            RouteDiagram(session.journey, p, top, reserved)
        }
        val panelHeight = when {
            landscape -> maxHeight - controls
            expanded -> maxHeight * 0.66f - controls
            else -> maxHeight * 0.42f
        }
        val limit = if (landscape) maxHeight else maxHeight - panelHeight - controls
        Column(Modifier.align(Alignment.TopStart).fillMaxWidth(if (landscape) 0.48f else 1f)
            .heightIn(max = limit).onSizeChanged { top = if (landscape) 0 else it.height }
            .statusBarsPadding().verticalScroll(rememberScrollState()).padding(12.dp, 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Instruction(model, session, compact)
            if (model.offline && !session.isDemo) Text(t("Hors connexion · Le guidage continue avec les dernières données reçues."),
                color = Palette.warningText, fontSize = 13.sp, modifier = Modifier.fillMaxWidth()
                    .background(Palette.warningBackground, RoundedCornerShape(14.dp)).padding(12.dp))
            session.notice?.let { NoticeBanner(it, isInfo = true) { session.notice = null } }
        }

        Column(Modifier.align(Alignment.BottomEnd).fillMaxWidth(if (landscape) 0.51f else 1f),
            horizontalAlignment = Alignment.End) {
            Row(Modifier.padding(end = 14.dp, bottom = 10.dp).heightIn(max = 46.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                if (hasMap) CircleButton(Icons.Rounded.Fullscreen, t("Agrandir la carte"), size = 42.dp) { wholeMap = true }
                else if (session.isDemo) DemoBadge()
                CircleButton(Icons.Rounded.Shield, t("Sécurité"), size = 42.dp, tint = Palette.warning) { safety = true }
                CircleButton(if (model.voice.isEnabled) Icons.AutoMirrored.Rounded.VolumeUp else Icons.AutoMirrored.Rounded.VolumeOff,
                    t("Guidage vocal"), size = 42.dp) { model.voice.setVoiceEnabled(!model.voice.isEnabled) }
            }
            Column(Modifier.fillMaxWidth().heightIn(max = panelHeight)
                .onSizeChanged { bottom = if (landscape) 0 else it.height }
                .shadow(14.dp, RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(Palette.surface)
                .navigationBarsPadding().padding(horizontal = 18.dp)) {
                PanelHandle(expanded, ::panel, { share = true })
                Column(Modifier.fillMaxWidth().verticalScroll(androidx.compose.runtime.key(expanded) { rememberScrollState() }).padding(bottom = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    RideSummary(session, expanded) { panel(!expanded) }
                    if (expanded) {
                        if (session.hasArrived) PrimaryButton(t("Terminer le guidage"), icon = Icons.Rounded.Flag) { model.stopGuidance() }
                        else {
                            com.anthoff.ligne.ui.ScrollingChips {
                                ChipButton(t("Arrêter le guidage"), icon = Icons.Rounded.Stop) { confirmStop = true }
                                ChipButton(t("Réduire le guidage"), isOn = false) { model.minimizeGuidance() }
                            }
                        }
                        GuidanceContents(model, session) { share = true }
                    }
                }
            }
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
private fun Instruction(model: AppModel, session: GuidanceSession, compact: Boolean) {
    val texts = session.texts
    val p = session.progress
    val line = texts.line
    val accent = line?.let { hex(it.colorHex) } ?: Palette.text
    val small = compact || LocalDensity.current.fontScale > 1.15f
    Card(Modifier.fillMaxWidth().shadow(12.dp, RoundedCornerShape(26.dp)), padding = if (small) 12.dp else 16.dp,
        radius = 26.dp, color = Color(0xF6252A33)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (texts.bigValue.isNotBlank()) {
                Column(Modifier.widthIn(max = if (small) 82.dp else 108.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(texts.bigValue, style = Fonts.display(if (small || texts.bigValue.length > 2) 44.sp else 60.sp))
                    Text(texts.bigUnit, color = Palette.muted, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                }
            } else PhaseIcon(p.phase, line)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(texts.caption, color = Palette.muted, fontSize = 13.sp)
                Text(texts.headline, color = Palette.text, fontSize = if (small) 17.sp else 19.sp,
                    fontWeight = FontWeight.Bold, lineHeight = 22.sp)
                if (line != null) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    LineBadge(line, 21.dp)
                    Text(if (line.shortDirection.isBlank()) line.displayName else t("dir. %@", line.shortDirection),
                        color = Palette.muted, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
            CircleButton(Icons.Rounded.Close, t("Réduire le guidage"), modifier = Modifier.align(Alignment.Top),
                size = 36.dp, background = Palette.track, tint = Palette.muted) { model.minimizeGuidance() }
        }
        if (p.phase == Phase.riding) StationStrip(p, session.stopState, accent)
        else texts.next?.let {
            Text(it, color = Palette.textSecondary, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
        }
    }
}

@Composable
private fun PanelHandle(expanded: Boolean, change: (Boolean) -> Unit, share: () -> Unit) {
    Box(Modifier.fillMaxWidth().heightIn(min = 46.dp).pointerInput(expanded) {
        var distance = 0f
        detectVerticalDragGestures(onDragStart = { distance = 0f }, onDragEnd = {
            if (kotlin.math.abs(distance) > 18.dp.toPx()) change(distance < 0)
        }) { event, dy -> event.consume(); distance += dy }
    }, contentAlignment = Alignment.Center) {
        val label = t(if (expanded) "Réduire le panneau" else "Détail du trajet")
        Box(Modifier.fillMaxWidth().height(46.dp).semantics { contentDescription = label }
            .pressable { change(!expanded) }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(40.dp, 5.dp).background(Palette.faint.copy(alpha = 0.42f), CircleShape))
        }
        Row(Modifier.align(Alignment.CenterEnd).clip(CircleShape).background(Palette.surfaceRaised)
            .pressable(onClick = share).padding(10.dp, 7.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(Icons.Rounded.Share, null, tint = Palette.text, modifier = Modifier.size(15.dp))
            Text(t("Partager"), color = Palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun RideSummary(session: GuidanceSession, expanded: Boolean, toggle: () -> Unit) {
    val p = session.progress
    val late = session.journey.arrival.timeIntervalSince(session.plannedArrival)
    Row(Modifier.fillMaxWidth().pressable(onClick = toggle), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(LigneFormat.time(p.arrival), style = Fonts.display(32.sp))
            val dest = session.journey.destination?.let { LigneFormat.shortName(it.name) }
            Text(listOfNotNull(t("Arrivée"), dest).joinToString(" · "), fontSize = 13.sp, color = Palette.muted,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t(if (expanded) "Réduire le panneau" else "Détail du trajet"), fontSize = 13.sp,
                    color = Palette.text, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f, fill = false))
                Icon(if (expanded) Icons.Rounded.ExpandMore else Icons.Rounded.ChevronRight, null,
                    tint = Palette.text, modifier = Modifier.size(18.dp))
            }
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(LigneFormat.duration(p.remaining.coerceAtLeast(0.0)), color = Palette.text, fontSize = 20.sp, fontWeight = FontWeight.Bold)
            if (kotlin.math.abs(late) >= 60) Text((if (late > 0) "+" else "−") +
                LigneFormat.minutes(kotlin.math.abs(late)) + " min", color = if (late > 0) Palette.warning else Palette.live, fontSize = 13.sp)
            if (p.position != null) Text(t(if (p.positionIsEstimated) "Position estimée" else "Position GPS"),
                fontSize = 11.sp, color = Palette.muted)
        }
    }
}

@Composable
private fun GuidanceContents(model: AppModel, session: GuidanceSession, share: () -> Unit) {
    val p = session.progress
    val accent = session.texts.line?.let { hex(it.colorHex) } ?: Palette.text
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        LinearProgressIndicator(progress = { p.journeyFraction.toFloat().coerceIn(0f, 1f) },
            modifier = Modifier.fillMaxWidth().height(5.dp).clip(CircleShape), color = accent,
            trackColor = Palette.track, strokeCap = StrokeCap.Round, drawStopIndicator = {})
        if (session.sharing.link != null) {
            ChipButton(t(if (session.sharing.stale) "Partage interrompu" else "Partage en direct actif")) { share() }
        }
        // Les boutons restent accessibles si la détection a raté un arrêt.
        if (session.sharing.pending != null) {
            com.anthoff.ligne.ui.ScrollingChips {
                ChipButton(t("Prévenir mes proches")) { share() }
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
            Card(Modifier.fillMaxWidth().animateContentSize(), color = Palette.surfaceRaised) {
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
        Card(Modifier.fillMaxWidth(), color = Palette.surfaceRaised) {
            Eyebrow(t("Votre trajet"))
            Spacer(Modifier.height(10.dp))
            LegChain(session.journey)
            Spacer(Modifier.height(10.dp))
            Text(
                "${LigneFormat.time(session.journey.departure)} → ${LigneFormat.time(session.journey.arrival)} · ${LigneFormat.duration(session.journey.duration)}",
                color = Palette.textSecondary, fontSize = 14.sp,
            )
        }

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
    com.anthoff.ligne.ui.ScrollingChips {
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
