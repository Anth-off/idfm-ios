package com.anthoff.ligne.guidance

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ExitToApp
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*

internal fun elapsedLabel(seconds: Int) = if (seconds >= 3600)
    "%d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60)
else "%02d:%02d".format(seconds / 60, seconds % 60)

private class Words(mode: TransitMode?) {
    val bus = mode == TransitMode.bus
    val cable = mode == TransitMode.cable
    val stop = when (mode) {
        TransitMode.bus -> "arrêt"
        TransitMode.rer, TransitMode.train -> "gare"
        else -> "station"
    }
    val docked = when (mode) {
        TransitMode.bus -> "À l’arrêt"
        TransitMode.tram -> "À la station"
        TransitMode.cable -> "En station"
        else -> "À quai"
    }
    val stopped = when (mode) {
        TransitMode.bus -> "Feu ou bouchon"
        TransitMode.tram -> "Arrêt au feu"
        TransitMode.cable -> "Arrêt en ligne"
        else -> "Arrêt en pleine voie"
    }
    val vehicle = when (mode) {
        TransitMode.bus -> "le bus"
        TransitMode.tram -> "le tram"
        TransitMode.cable -> "la cabine"
        else -> "la rame"
    }
    val moving = if (cable) "avance" else "roule"
    fun situation(ground: Ground) = when (ground) {
        Ground.waiting -> if (docked == "À quai") "J’attends sur le quai" else "J’attends ${docked.lowercase()}"
        Ground.stopped -> "À bord, $vehicle est ${docked.lowercase()}"
        Ground.moving -> "À bord, $vehicle $moving"
        Ground.between -> "À bord, ${stopped.lowercase()}"
        Ground.off -> "Descendu"
    }
    val mistakes get() = listOf(
        "en-retard" to "${vehicle.replaceFirstChar { it.uppercase() }} est plus loin que l’app",
        "en-avance" to "L’app est en avance sur $vehicle",
        "faux-quai" to "L’app dit ${docked.lowercase()}, on $moving",
        "faux-depart" to "L’app dit qu’on $moving, on est ${docked.lowercase()}",
        "mauvaise-gare" to if (bus) "Mauvais arrêt affiché" else "Mauvaise $stop affichée",
        "carte" to "Position fausse sur la carte",
        "autre" to "Autre souci",
    )
}

@Composable
private fun Choice(label: String, current: String, options: List<Pair<String, String>>, change: (String) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        SettingRow(label, subtitle = options.firstOrNull { it.first == current }?.second, onClick = { menu = true })
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Palette.surfaceRaised) {
            for ((code, title) in options) DropdownMenuItem(text = {
                Text(title, color = if (current == code) Palette.live else Palette.text)
            }, onClick = { menu = false; change(code) })
        }
    }
}

@Composable
internal fun RecordingSetupSheet(model: AppModel, session: GuidanceSession, placeOnly: Boolean, close: () -> Unit,
                                 started: () -> Unit) {
    val recorder = session.diagnostics
    var choice by remember { mutableStateOf(if (placeOnly) recorder.ground else recorder.suggested()) }
    var setup by remember { mutableStateOf(choice.setup) }
    var upload by remember { mutableStateOf(false) }
    val legs = session.journey.transitLegs
    val leg = choice.leg
    val words = Words(leg?.line?.mode)
    fun confirm() {
        if (placeOnly) recorder.changePlace(setup)
        else recorder.begin(choice.copy(setup = setup), upload)
        started()
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { confirm() }
    JourneySheet(t(if (placeOnly) "Changer de place" else "Enregistrer le trajet"), close,
        t(if (placeOnly) "Valider" else "Démarrer"), onConfirm = {
            if (!placeOnly && !session.isDemo && Build.VERSION.SDK_INT >= 29 && !session.stepsAllowed)
                request.launch(Manifest.permission.ACTIVITY_RECOGNITION)
            else confirm()
        }) {
        Column(Modifier.fillMaxWidth().weight(1f).imePadding().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (!placeOnly) {
                SettingsGroup(t("Où êtes-vous ?"), t("Proposé d’après le guidage. Corrigez la situation et l’arrêt si besoin.")) {
                    if (legs.size > 1) {
                        Choice(t("Ligne"), leg?.id.orEmpty(), legs.map {
                            it.id to listOfNotNull(it.line?.displayName, it.line?.shortDirection).joinToString(" · ")
                        }) { id -> choice = choice.copy(leg = legs.firstOrNull { it.id == id }, index = 0) }
                        Divider()
                    }
                    Choice(t("Situation"), choice.ground.code, Ground.entries.filter { it != Ground.off }.map {
                        it.code to t(words.situation(it))
                    }) { key -> choice = choice.copy(ground = Ground.entries.first { it.code == key }) }
                    if (leg != null && leg.stops.isNotEmpty()) {
                        Divider()
                        val label = if (choice.ground == Ground.moving) {
                            if (words.bus) "Dernier arrêt passé" else "Dernière ${words.stop} quittée"
                        } else words.stop.replaceFirstChar { it.uppercase() }
                        Choice(t(label), choice.index.toString(), leg.stops.mapIndexed { i, stop -> i.toString() to stop.name }) {
                            choice = choice.copy(index = it.toInt())
                        }
                    }
                }
            }
            SettingsGroup(t("Dans ${words.vehicle}")) {
                if (!words.cable) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        SmallText(t(if (words.bus) "Où dans le bus" else "Voiture"))
                        SegmentedChoice(listOf("tete" to t(if (words.bus) "Avant" else "Tête"), "milieu" to t("Milieu"),
                            "queue" to t(if (words.bus) "Arrière" else "Queue"), "inconnue" to "?"), setup.car, pill = true) {
                            setup = setup.copy(car = it)
                        }
                    }
                    Divider()
                    Choice(t("Place"), setup.spot, listOf("portes" to t("Près des portes"), "milieu" to t("Entre deux portes"),
                        "bout" to t(if (words.bus) "Tout au fond ou tout devant" else "Au bout de la voiture"))) {
                        setup = setup.copy(spot = it)
                    }
                    Divider()
                }
                Choice(t("Téléphone"), setup.phone, listOf("main" to t("En main"), "poche-pantalon" to t("Poche de pantalon"),
                    "poche-veste" to t("Poche de veste"), "sac" to t("Dans un sac"), "pose" to t("Posé (siège, tablette)"))) {
                    setup = setup.copy(phone = it)
                }
                Divider()
                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    SmallText(t("Vous êtes"))
                    SegmentedChoice(listOf("debout" to t("Debout"), "assis" to t("Assis")), setup.posture, pill = true) {
                        setup = setup.copy(posture = it)
                    }
                }
            }
            OutlinedTextField(setup.note, { setup = setup.copy(note = it.take(500)) }, modifier = Modifier.fillMaxWidth(),
                label = { Text(t("Note (facultatif)")) }, maxLines = 4, shape = RoundedCornerShape(18.dp))
            if (!placeOnly) {
                if (session.isDemo) SmallText(t("Simulation locale, sans capteurs ni envoi automatique."))
                else {
                    SmallText(t("Positions GPS, capteurs jusqu’à 50 fois par seconde, pas, pression et prévisions du guidage. Le suivi continue au plus dix minutes après l’arrivée annoncée."))
                    if (model.account.connected) SettingsGroup(footer = t("Si activé, chaque tranche de cinq minutes est envoyée au serveur de diagnostic avec votre compte, y compris les positions et les notes.")) {
                        SwitchRow(t("Envoi automatique"), upload) { upload = it }
                    }
                    if (!upload) SmallText(t("Sur ce téléphone uniquement. Vous pourrez envoyer ou exporter le fichier depuis Réglages."))
                }
            }
            Spacer(Modifier.height(12.dp))
        }
    }
}

@Composable
private fun Marker(title: String, icon: ImageVector, modifier: Modifier = Modifier, color: Color = Palette.track,
                   textColor: Color = Palette.text, large: Boolean = false, onClick: () -> Unit) {
    Row(modifier.clip(RoundedCornerShape(if (large) 15.dp else 12.dp)).background(color)
        .pressable(haptic = true, onClick = onClick).heightIn(min = if (large) 54.dp else 40.dp).padding(8.dp, 5.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = textColor, modifier = Modifier.size(if (large) 21.dp else 16.dp))
        Text(title, fontSize = if (large) 16.sp else 13.sp, fontWeight = FontWeight.Bold, color = textColor)
    }
}

@Composable
internal fun RecordingPanel(model: AppModel, session: GuidanceSession, modifier: Modifier = Modifier) {
    val recorder = session.diagnostics
    val state = recorder.ground
    val leg = state.leg
    val words = Words(leg?.line?.mode)
    var compact by remember(recorder.id) { mutableStateOf(false) }
    var menu by remember { mutableStateOf("") }
    val now = recorder.seconds
    val stop = state.next
    val title = listOfNotNull(t(words.docked), stop?.name).joinToString(" · ")
    val last = state.station?.name
    val undo = recorder.canUndo
    val shape = RoundedCornerShape(20.dp)
    Column(modifier.fillMaxWidth().clip(shape).background(Palette.surface).border(1.dp, Palette.blocked.copy(alpha = 0.55f), shape)
        .animateContentSize().verticalScroll(rememberScrollState()).padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(9.dp).background(Palette.blocked, CircleShape))
            Text(elapsedLabel(now), color = Palette.text, fontSize = 14.sp, fontWeight = FontWeight.Bold)
            Column(Modifier.weight(1f)) {
                Text(recorder.lastLabel, color = Palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                val size = android.text.format.Formatter.formatShortFileSize(model.app, recorder.bytes)
                Text("$size · " + t(if (recorder.labels == 1) "%lld repère" else "%lld repères", recorder.labels), color = Palette.muted, fontSize = 11.sp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (undo) CircleButton(Icons.AutoMirrored.Rounded.Undo, t("Annuler le dernier repère"), size = 34.dp,
                background = Palette.surfaceRaised, onClick = recorder::undo)
            CircleButton(if (compact) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                t(if (compact) "Afficher les boutons" else "Réduire"), size = 34.dp, background = Palette.surfaceRaised) { compact = !compact }
            Text(t("Terminer"), color = Palette.text, fontWeight = FontWeight.Bold, fontSize = 13.sp,
                modifier = Modifier.clip(CircleShape).background(Palette.track).pressable { menu = "fin" }.padding(9.dp, 9.dp))
        }
        if (model.archive.failure) SmallText(t("Erreur de sauvegarde sur ce téléphone."))
        if (!compact) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                when (state.ground) {
                    Ground.waiting, Ground.off -> {
                        val following = if (state.ground == Ground.off) state.following(session.journey) else null
                        val label = following?.line?.let { t("Je monte · %@", it.displayName) }
                            ?: t(if (state.ground == Ground.waiting) "Je monte" else "Je remonte")
                        Marker(label, Icons.Rounded.ArrowCircleRight, Modifier.weight(1f), Palette.live, Palette.background, true) {
                            recorder.mark("montee", listOfNotNull(t("Monté"), following?.boardingStop?.name ?: last).joinToString(" · "))
                        }
                    }
                    Ground.stopped -> {
                        Marker(t("Départ"), Icons.Rounded.PlayArrow, Modifier.weight(1f), Palette.position, Color.White, true) {
                            recorder.mark("depart", listOfNotNull(t("Départ"), last).joinToString(" · "))
                        }
                        Marker(t("Je descends"), Icons.AutoMirrored.Rounded.ExitToApp, Modifier.weight(1f)) {
                            recorder.mark("descente", listOfNotNull(t("Descendu"), last).joinToString(" · "))
                        }
                    }
                    Ground.moving -> {
                        Marker(title, Icons.Rounded.Pause, Modifier.weight(1f), Palette.live, Palette.background, true) {
                            if (stop == null) menu = "gare" else recorder.mark("quai", title)
                        }
                        if (!words.bus) Marker(t(words.stopped), Icons.Rounded.Report, Modifier.weight(0.7f)) {
                            recorder.mark("arret-voie", t(words.stopped))
                        }
                    }
                    Ground.between -> {
                        Marker(t("Repart"), Icons.Rounded.PlayArrow, Modifier.weight(1f), Palette.position, Color.White, true) {
                            recorder.mark("repart-voie", t("Repart"))
                        }
                        Marker(title, Icons.Rounded.Pause, Modifier.weight(1f)) {
                            if (stop == null) menu = "gare" else recorder.mark("quai", title)
                        }
                    }
                }
            }
            if (words.bus && state.ground == Ground.moving) Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (stop != null) Marker(t("Passé sans s’arrêter"), Icons.Rounded.FastForward, Modifier.weight(1f)) {
                    recorder.mark("passe", t("Passé sans s’arrêter") + " · " + stop.name)
                }
                Marker(t(words.stopped), Icons.Rounded.Report, Modifier.weight(1f)) {
                    recorder.mark("arret-voie", t(words.stopped))
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Marker(t("L’app se trompe"), Icons.Rounded.Feedback, Modifier.weight(1.15f)) { menu = "erreur" }
                Marker(t("Autre ${words.stop}…"), Icons.Rounded.Place, Modifier.weight(1f)) { menu = "gare" }
                Marker(t("Ma place"), Icons.Rounded.Person, Modifier.weight(0.9f)) { menu = "place" }
            }
        }
    }
    val close = { menu = "" }
    when (menu) {
        "place" -> RecordingSetupSheet(model, session, true, close, close)
        "gare", "erreur" -> JourneySheet(t(if (menu == "gare") "Autre ${words.stop}…" else "L’app se trompe"), close) {
            Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(16.dp)) {
                if (menu == "gare") state.stationChoices(session.journey).forEach { section ->
                    val line = section.line
                    SettingsGroup(listOfNotNull(line?.displayName, line?.shortDirection?.takeIf { it.isNotBlank() }).joinToString(" · ")) {
                        section.stops.forEachIndexed { index, station ->
                            if (index > 0) Divider()
                            SettingRow(station.name, onClick = {
                                recorder.mark("gare", station.name, index, section = section)
                                close()
                            }) {
                                if (section.id == leg?.id && station.id == state.station?.id)
                                    Icon(Icons.Rounded.Check, null, tint = Palette.live)
                            }
                        }
                    }
                } else SettingsGroup {
                    words.mistakes.forEachIndexed { index, (code, title) ->
                        if (index > 0) Divider()
                        SettingRow(t(title), onClick = { recorder.mark("erreur", t(title), reason = code); close() })
                    }
                }
            }
        }
        "fin" -> AlertDialog(onDismissRequest = close, title = { Text(t("Terminer l’enregistrement ?")) },
            text = { Text(t("Le guidage continue.")) }, containerColor = Palette.surfaceRaised,
            dismissButton = { TextButton(close) { Text(t("Continuer")) } },
            confirmButton = { TextButton({ recorder.finish(); close() }) {
                Text(t(if (recorder.automatic) "Terminer et envoyer" else "Terminer et conserver"))
            } })
    }
}
