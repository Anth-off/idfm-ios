package com.anthoff.ligne.guidance

import androidx.compose.runtime.mutableIntStateOf
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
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
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.automirrored.rounded.ListAlt
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.border
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.RadioButtonChecked
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.history.notePassage
import androidx.compose.material.icons.rounded.CreditCard
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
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
import com.anthoff.ligne.core.RailMission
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
    var confirmStop by remember(session) { mutableStateOf(false) }
    var setup by remember(session) { mutableStateOf(false) }
    val recording = session.diagnostics.active
    var markerHeight by remember(session) { mutableIntStateOf(0) }
    var detail by remember(session) { mutableStateOf(false) }
    var transfer by remember(session) { mutableStateOf(false) }
    var stations by remember(session) { mutableStateOf(false) }
    var signals by remember(session) { mutableStateOf<com.anthoff.ligne.core.LineInfo?>(null) }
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
        val markerLimit = if (recording) maxHeight * (if (expanded) 0.25f else 0.38f) else 0.dp
        val reserved = if (landscape) 0 else bottom + (if (recording) markerHeight else 0) + with(LocalDensity.current) { controls.roundToPx() }
        if (hasMap) {
            RouteCanvas(session.journey, p, true, top, reserved, behindPanel = true,
                stopState = session.stopState, now = session.now, reduced = model.reducedEffects) { wholeMap = true }
        } else {
            RouteDiagram(session.journey, p, top, reserved)
        }
        val panelHeight = when {
            landscape -> maxHeight - controls - markerLimit
            recording && expanded -> maxHeight * 0.43f - controls
            recording -> maxHeight * 0.31f
            expanded -> maxHeight * 0.66f - controls
            else -> maxHeight * 0.42f
        }
        // Le contenu du panneau varie avec la situation et la taille de police.
        // Seule la hauteur réellement occupée doit réduire la consigne du haut.
        val limit = if (landscape) maxHeight else (maxHeight - with(LocalDensity.current) { reserved.toDp() }).coerceAtLeast(70.dp)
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
            Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 14.dp, bottom = 10.dp).heightIn(max = 46.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                // Hors du panneau défilant, y compris pendant le calibrage.
                BoxWithConstraints(Modifier.weight(1f)) {
                    val showStopLabel = maxWidth >= 92.dp && LocalDensity.current.fontScale <= 1.3f
                    val stopLabel = t(if (session.hasArrived) "Terminer le guidage" else "Arrêter le guidage")
                    Row(Modifier.clip(CircleShape).background(Palette.surfaceRaised)
                        .pressable(haptic = true) { confirmStop = true }
                        .height(44.dp).padding(horizontal = 10.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(Icons.Rounded.Stop, stopLabel, tint = Palette.blocked, modifier = Modifier.size(22.dp))
                        if (showStopLabel) {
                            Text(t("Arrêter"), color = Palette.blocked, fontSize = 14.sp, fontWeight = FontWeight.Bold,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                if (hasMap) CircleButton(Icons.Rounded.Fullscreen, t("Agrandir la carte"), size = 42.dp) { wholeMap = true }
                if (BuildConfig.PASS_PREVIEW && !recording && !session.hasArrived && session.journey.transitLegs.isNotEmpty()) {
                    CircleButton(Icons.Rounded.RadioButtonChecked, t("Enregistrer le trajet"), size = 44.dp,
                        tint = Palette.blocked) { setup = true }
                }
                CircleButton(Icons.Rounded.Shield, t("Sécurité"), size = 42.dp, tint = Palette.warning) { safety = true }
                CircleButton(if (model.voice.isEnabled) Icons.AutoMirrored.Rounded.VolumeUp else Icons.AutoMirrored.Rounded.VolumeOff,
                    t("Guidage vocal"), size = 42.dp) { model.voice.setVoiceEnabled(!model.voice.isEnabled) }
            }
            if (recording) RecordingPanel(model, session, Modifier.heightIn(max = markerLimit)
                .onSizeChanged { markerHeight = it.height }.padding(horizontal = 12.dp).padding(bottom = 6.dp))
            Column(Modifier.fillMaxWidth().heightIn(max = panelHeight.coerceAtLeast(96.dp))
                .onSizeChanged { bottom = if (landscape) 0 else it.height }
                .shadow(14.dp, RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(Palette.surface)
                .navigationBarsPadding().padding(horizontal = 18.dp)) {
                PanelHandle(session, expanded, ::panel, { share = true }, { signals = it })
                Column(Modifier.fillMaxWidth().verticalScroll(androidx.compose.runtime.key(expanded) { rememberScrollState() }).padding(bottom = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    RideSummary(session, expanded, { panel(!expanded) }, { detail = true })
                    val railAction = session.railLeg != null && (session.canDenyBoarding || session.canConfirmBoarding)
                    if (railAction) {
                        if (expanded) Actions(session)
                        else QuickCorrection(model, session) { stations = true }
                    }
                    session.railLeg?.let { leg ->
                        if (session.checkingMission) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Spinner()
                                Text(t("Vérification du train…"), color = Palette.muted, fontSize = 14.sp)
                            }
                        } else {
                            val label = RailMission.code(leg)?.let { t("Mission %@ · changer de train", it) }
                                ?: t("Choisir mon train")
                            ChipButton(label, icon = Icons.Rounded.Train) { session.findMissions() }
                        }
                    }
                    if (session.hasArrived && session.correctionSection != null) {
                        ChipButton(t("Pas à la bonne station ? Je suis à…")) { stations = true }
                    }
                    if (!expanded && !recording && !railAction) QuickCorrection(model, session) { stations = true }
                    if (expanded) {
                        GuidanceContents(model, session, railAction, { share = true }, { transfer = true })
                        if (session.hasArrived) PrimaryButton(t("Terminer le guidage"), icon = Icons.Rounded.Flag) { model.stopGuidance() }
                        else {
                            com.anthoff.ligne.ui.ScrollingChips {
                                ChipButton(t("Arrêter le guidage"), icon = Icons.Rounded.Stop) { confirmStop = true }
                                ChipButton(t("Réduire le guidage"), isOn = false) { model.minimizeGuidance() }
                            }
                        }
                    }
                }
            }
        }
    }

    if (setup) RecordingSetupSheet(model, session, false, { setup = false }) {
        setup = false
        expanded = false
    }
    if (detail) com.anthoff.ligne.journeys.JourneyDetailScreen(model, session.journey, { detail = false }, session)
    if (transfer) ConnectionScreen(session) { transfer = false }
    if (stations) StationChoices(session) { stations = false }
    signals?.let { com.anthoff.ligne.traffic.LineDetails(model, it) { signals = null } }
    if (confirmStop) StopGuidanceDialog(model, session) { confirmStop = false }
    if (session.missionChoices.isNotEmpty()) MissionDialog(session)
}

@Composable
private fun MissionDialog(session: GuidanceSession) {
    AlertDialog(
        onDismissRequest = session::dismissMissions,
        title = { Text(t("Choisir mon train")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(t("Vérifie le code mission et les arrêts sur l’afficheur de la rame."))
                for (train in session.missionChoices) {
                    val title = RailMission.code(train) ?: train.line?.displayName.orEmpty()
                    val calls = train.stops.drop(1).joinToString(" · ") { LigneFormat.shortName(it.name) }
                    TextButton(onClick = { session.useMission(train) }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.fillMaxWidth()) {
                            Text("$title · ${LigneFormat.time(train.departure)}", fontWeight = FontWeight.Bold)
                            Text(calls, fontSize = 13.sp, fontWeight = FontWeight.Normal)
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = session::dismissMissions) { Text(t("Annuler")) } },
    )
}

/** Même confirmation depuis la carte et depuis le bandeau réduit. */
@Composable
private fun StopGuidanceDialog(model: AppModel, session: GuidanceSession, dismiss: () -> Unit) {
    val action = t(if (session.hasArrived) "Terminer le guidage" else "Arrêter le guidage")
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(t("Arrêter le guidage ?")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(t("Le suivi sur l'écran verrouillé et le partage s'arrêteront aussi."))
                if (session.diagnostics.active) Text(t("L’enregistrement de calibrage sera arrêté et conservé."))
            }
        },
        confirmButton = {
            TextButton(onClick = {
                dismiss()
                if (model.guidance === session) model.stopGuidance(undoable = true)
            }) { Text(action, color = Palette.blocked, fontWeight = FontWeight.Bold) }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text(t("Continuer"), color = Palette.text) } },
        containerColor = Palette.surfaceRaised,
        titleContentColor = Palette.text,
        textContentColor = Palette.textSecondary,
    )
}

@Composable
private fun Instruction(model: AppModel, session: GuidanceSession, compact: Boolean) {
    val texts = session.texts
    val p = session.progress
    val line = texts.line
    val accent = line?.let { hex(it.colorHex) } ?: Palette.text
    val small = compact || LocalDensity.current.fontScale > 1.15f
    val last = session.approachingExit
    val pulse = if (!last || model.reducedEffects) 1f else {
        val transition = rememberInfiniteTransition(label = "descente")
        transition.animateFloat(1f, 0.35f, infiniteRepeatable(tween(800), RepeatMode.Reverse), label = "approche").value
    }
    val shape = RoundedCornerShape(26.dp)
    Card(Modifier.fillMaxWidth().shadow(14.dp, shape)
        .then(if (last) Modifier.border(2.dp, accent.copy(alpha = pulse), shape) else Modifier),
        padding = if (small) 12.dp else 16.dp,
        radius = 26.dp, color = Color(0xF6252A33)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (texts.bigValue.isNotBlank()) {
                Row(Modifier.widthIn(max = if (small) 108.dp else 128.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(texts.bigValue, style = Fonts.display(if (small || texts.bigValue.length > 2) 42.sp else 60.sp),
                        modifier = Modifier.alignByBaseline())
                    Text(texts.bigUnit, color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.Medium,
                        modifier = Modifier.alignByBaseline(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            } else PhaseIcon(p.phase, line)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(texts.caption, color = Palette.muted, fontSize = 12.sp)
                Text(texts.headline, color = Palette.text, fontSize = if (small) 17.sp else 19.sp,
                    fontWeight = FontWeight.Bold, lineHeight = 22.sp)
                if (line != null) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (!p.awaitingBoarding) LineBadge(line, 21.dp)
                    Text(if (line.shortDirection.isBlank()) line.displayName else t("dir. %@", line.shortDirection),
                        color = Palette.muted, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
            CircleButton(Icons.Rounded.KeyboardArrowDown, t("Réduire le guidage"), modifier = Modifier.align(Alignment.Top),
                size = 36.dp, background = Palette.track, tint = Palette.muted) { model.minimizeGuidance() }
        }
        if (p.phase == Phase.riding) StationStrip(p, session.stopState, accent, session.now)
        else (p.currentInstruction?.takeIf { it.isNotBlank() } ?: texts.next)?.let {
            Text(it, color = Palette.textSecondary, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
        }
    }
}

@Composable
private fun PanelHandle(session: GuidanceSession, expanded: Boolean, change: (Boolean) -> Unit, share: () -> Unit,
                        report: (com.anthoff.ligne.core.LineInfo) -> Unit) {
    Box(Modifier.fillMaxWidth().heightIn(min = 46.dp).pointerInput(expanded) {
        var distance = 0f
        detectVerticalDragGestures(onDragStart = { distance = 0f }, onDragEnd = {
            if (kotlin.math.abs(distance) > 18.dp.toPx()) change(distance < 0)
        }) { event, dy -> event.consume(); distance += dy }
    }, contentAlignment = Alignment.Center) {
        val label = t(if (expanded) "Réduire le panneau" else "Afficher les prochains arrêts")
        Box(Modifier.fillMaxWidth().height(46.dp).semantics { contentDescription = label }
            .pressable { change(!expanded) }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(40.dp, 5.dp).background(Palette.faint.copy(alpha = 0.42f), CircleShape))
        }
        if (!session.isDemo && !session.hasArrived) {
            Row(Modifier.align(Alignment.CenterStart), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (session.isReplanning) Spinner(20.dp, Palette.muted)
                else CircleButton(Icons.Rounded.Refresh, t("Recalculer"), size = 38.dp,
                    background = Palette.surfaceRaised) { session.replan() }
                val line = if (session.progress.phase == Phase.riding) session.progress.leg?.line else session.upcomingTransit?.line
                if (line != null) CircleButton(Icons.Rounded.Flag, t("Signaler"), size = 38.dp,
                    background = Palette.surfaceRaised) { report(line) }
            }
        }
        Row(Modifier.align(Alignment.CenterEnd).clip(CircleShape).background(Palette.surfaceRaised)
            .pressable(onClick = share).padding(10.dp, 7.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(Icons.Rounded.Share, null, tint = Palette.text, modifier = Modifier.size(15.dp))
            Text(t(if (session.sharing.link != null) "En direct" else "Partager"), color = if (session.sharing.link != null) Palette.live else Palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun RideSummary(session: GuidanceSession, expanded: Boolean, toggle: () -> Unit, detail: () -> Unit) {
    val p = session.progress
    val late = session.journey.arrival.timeIntervalSince(session.plannedArrival)
    Row(Modifier.fillMaxWidth().pointerInput(expanded) {
        var distance = 0f
        detectVerticalDragGestures(onDragStart = { distance = 0f }, onDragEnd = {
            if (if (expanded) distance > 30.dp.toPx() else distance < -30.dp.toPx()) toggle()
        }) { event, dy -> event.consume(); distance += dy }
    }.pressable(onClick = toggle), verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text((if (p.awaitingBoarding) "≈ " else "") + LigneFormat.time(p.arrival), style = Fonts.display(if (expanded) 44.sp else 34.sp),
                color = if (late >= 90) Palette.warning else Palette.text)
            val dest = session.journey.destination?.let { LigneFormat.shortName(it.name) }
            Text(listOfNotNull(t("Arrivée"), dest).joinToString(" · "), fontSize = 13.sp, color = Palette.muted,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(Modifier.pressable(onClick = detail).padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.AutoMirrored.Rounded.ListAlt, null, tint = Palette.text, modifier = Modifier.size(15.dp))
                Text(t(if (session.hasArrived) "Bilan du trajet" else "Détail du trajet"), fontSize = 13.sp,
                    color = Palette.text, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f, fill = false))
                Icon(Icons.Rounded.ChevronRight, null,
                    tint = Palette.text, modifier = Modifier.size(18.dp))
            }
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(if (session.hasArrived) t("Terminé") else LigneFormat.duration(p.remaining.coerceAtLeast(0.0)),
                color = Palette.text, fontSize = 20.sp, fontWeight = FontWeight.Bold)
            val live = (if (p.phase == Phase.riding) p.leg else p.nextTransitLeg)?.isRealtime == true
            when {
                late >= 90 -> Text("+" + LigneFormat.minutes(late) + " min", color = Palette.warning, fontSize = 12.sp)
                session.isDemo -> DemoBadge()
                p.phase == Phase.riding -> Text(t(if (p.positionIsEstimated) "Position estimée" else "Position GPS"),
                    color = if (p.positionIsEstimated) Palette.muted else Palette.live, fontSize = 12.sp)
                p.phase == Phase.waiting && p.positionIsEstimated ->
                    Text(t("Position estimée"), color = Palette.muted, fontSize = 12.sp)
                live -> com.anthoff.ligne.ui.LiveBadge()
                else -> Text(t("Horaires prévus"), fontSize = 12.sp, color = Palette.muted)
            }
        }
    }
}

@Composable
private fun GuidanceContents(model: AppModel, session: GuidanceSession, actionsShown: Boolean, share: () -> Unit, showTransfer: () -> Unit) {
    val p = session.progress
    val accent = session.texts.line?.let { hex(it.colorHex) } ?: Palette.text
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        JourneyRail(session)
        when (p.phase) {
            Phase.riding -> StopTimeline(session, accent)
            Phase.arrived -> Text(t("Bonne journée ! Le suivi s’arrête tout seul dans quelques minutes."),
                color = Palette.textSecondary, fontSize = 14.sp)
            else -> session.upcomingTransit?.let { target ->
                target.line?.let { line ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        LineBadge(line, 34.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(line.displayName + " · " + t("dir. %@", line.shortDirection), color = Palette.text,
                                fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            val station = LigneFormat.shortName(target.boardingStop?.name.orEmpty())
                            Text(if (p.awaitingBoarding) station else t("Départ de %@ à %@", station, LigneFormat.time(target.departure)),
                                color = Palette.muted, fontSize = 13.sp)
                            session.boarding?.let { info ->
                                val hints = listOfNotNull(info.platform?.let { t("Voie %@", it) }, info.mission, info.stopCode)
                                if (hints.isNotEmpty()) Text(hints.joinToString(" · "), color = Palette.live, fontSize = 13.sp)
                            }
                        }
                    }
                }
            }
        }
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
        if (!actionsShown) Actions(session)
        PassageAction(model, session)
        ConnectionLink(session, showTransfer)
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

    }
}

@Composable
private fun StopTimeline(session: GuidanceSession, color: Color) {
    val p = session.progress
    val stops = p.upcomingStops.take(3)
    Column {
        stops.forEachIndexed { index, stop ->
            val end = p.leg?.alightingStop?.id == stop.id
            Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.width(20.dp).fillMaxHeight(), contentAlignment = Alignment.Center) {
                    if (index > 0) Box(Modifier.align(Alignment.TopCenter).width(4.dp).fillMaxHeight(0.5f).background(color))
                    if (index < stops.lastIndex) Box(Modifier.align(Alignment.BottomCenter).width(4.dp).fillMaxHeight(0.5f).background(color))
                    Box(Modifier.size(if (end || index == 0) 16.dp else 12.dp).background(if (end) Palette.text else Palette.surface, CircleShape)
                        .border(3.dp, color, CircleShape))
                }
                Text(LigneFormat.shortName(stop.name), color = if (index == 0 || end) Palette.text else Palette.textSecondary,
                    modifier = Modifier.weight(1f).padding(vertical = 8.dp), fontSize = 15.sp,
                    fontWeight = if (index == 0 || end) FontWeight.Bold else FontWeight.Normal)
                Text(if (end) t("Descente") else LigneFormat.upcomingTime(stop.arrival, session.now),
                    color = if (end) Palette.live else Palette.muted, fontSize = 13.sp)
            }
        }
    }
}

@Composable
private fun PassageAction(model: AppModel, session: GuidanceSession) {
    val kind = session.suggestedPass ?: return
    ChipButton(passTitle(kind), icon = Icons.Rounded.CreditCard, isOn = false) {
        if (model.notePassage(kind) == null) session.notice = t("Passage déjà enregistré")
    }
}

@Composable
private fun QuickCorrection(model: AppModel, session: GuidanceSession, station: () -> Unit) {
    com.anthoff.ligne.ui.ScrollingChips {
        if (session.canDenyBoarding) ChipButton(t("Je ne suis pas à bord"), isOn = false) { session.denyRide() }
        if (session.canConfirmBoarding) {
            val target = if (session.progress.phase == Phase.riding) session.progress.leg else session.upcomingTransit
            target?.line?.let { line ->
                ChipButton(t("Je suis dans le %@", line.displayName), icon = Icons.Rounded.Train) { session.boarded() }
            }
        }
        PassageAction(model, session)
        if (session.canCorrectStation) ChipButton(t("Je suis à…"), isOn = false, onClick = station)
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
        if (session.canDenyBoarding) ChipButton(t("Je ne suis pas à bord"), isOn = false) { session.denyRide() }
        if (line != null && session.canConfirmBoarding) {
            ChipButton(t("Je suis dans le %@", line.displayName), icon = Icons.Rounded.Train) { session.boarded() }
        }
        if (p.phase == Phase.riding) {
            ChipButton(t("Je suis descendu"), icon = Icons.Rounded.Stop) { session.alighted() }
        }
    }
}

@Composable
internal fun DepartureRow(departure: Departure, session: GuidanceSession) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.width(64.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (departure.isRealtime) LiveDot(size = 6.dp)
                Text(
                    LigneFormat.upcomingTime(departure.time, session.now),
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
    var confirmStop by remember(session) { mutableStateOf(false) }
    val texts = session.texts
    val progress = session.progress
    Box(modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)
        .clip(RoundedCornerShape(22.dp)).background(Palette.surfaceRaised)) {
        // Deux zones indépendantes : la croix ne doit jamais rouvrir le guidage.
        Row(Modifier.fillMaxWidth().padding(end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).pressable(0.98f) { model.expandGuidance() }
                .semantics { contentDescription = t("Trajet en cours : %@ %@. Revenir au guidage", texts.caption, texts.headline) }
                .heightIn(min = 56.dp).padding(start = 12.dp, top = 7.dp, bottom = 7.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PhaseIcon(progress.phase, texts.line)
                Column(Modifier.weight(1f)) {
                    Text(texts.caption, color = Palette.muted, fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(texts.headline, color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (!session.hasArrived && texts.bigValue.isNotEmpty()) {
                    Row(Modifier.widthIn(max = 92.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(texts.bigValue, color = Palette.text, fontSize = 21.sp, fontWeight = FontWeight.ExtraBold,
                            modifier = Modifier.alignByBaseline(), maxLines = 1)
                        if (texts.bigUnit.isNotEmpty()) Text(texts.bigUnit, color = Palette.muted, fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold, modifier = Modifier.alignByBaseline(),
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                Icon(Icons.Rounded.KeyboardArrowUp, null, tint = Palette.muted, modifier = Modifier.size(18.dp))
            }
            Box(Modifier.size(48.dp).clip(CircleShape).pressable(haptic = true) { confirmStop = true },
                contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Close, t(if (session.hasArrived) "Terminer le guidage" else "Arrêter le guidage"),
                    tint = Palette.text, modifier = Modifier.size(32.dp).background(Palette.track, CircleShape).padding(7.dp))
            }
        }
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 18.dp)
            .height(3.dp).clip(CircleShape).background(Palette.track)) {
            Box(Modifier.fillMaxHeight().fillMaxWidth(progress.journeyFraction.toFloat().coerceIn(0f, 1f))
                .background(texts.line?.let { hex(it.colorHex) } ?: Palette.position, CircleShape))
        }
    }
    if (confirmStop) StopGuidanceDialog(model, session) { confirmStop = false }
}
