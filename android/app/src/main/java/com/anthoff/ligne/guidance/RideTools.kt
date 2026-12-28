package com.anthoff.ligne.guidance

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.FormatListBulleted
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.AlertDialog
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import kotlinx.coroutines.launch
import com.anthoff.ligne.settings.SafetyPage
import com.anthoff.ligne.traffic.LineDetails
import kotlinx.serialization.json.*

@Composable
internal fun RideTools(model: AppModel, session: GuidanceSession) {
    var page by remember(session) { mutableStateOf("") }
    val p = session.progress
    val riding = p.phase == TripProgress.Phase.riding
    val leg = if (riding) p.leg else session.upcomingTransit
    val line = leg?.line
    val station = if (riding) p.nextStop else leg?.boardingStop
    val suggestions = session.alternatives
    val option = suggestions.proposal
    if (option != null && option.valid(p, session.now)) {
        Card {
            SectionTitle(option.reason)
            LegChain(option.journey)
            SmallText(t("Arrivée prévue à") + " " + LigneFormat.time(option.journey.arrival))
            ScrollingChips {
                ChipButton(t("Changer de trajet")) { session.acceptAlternative() }
                ChipButton(t("Ignorer"), isOn = false) { suggestions.dismiss() }
            }
        }
    } else suggestions.warning?.let { SmallText(it) }
    if (!riding && station != null) {
        val distance = model.location.fix?.takeIf { !session.isDemo && session.now - it.at < 30 && it.accuracy < 80 }
            ?.coordinate?.let { here -> station.coordinate?.distance(here) }
        TransferGuide.make(p, distance, (distance ?: 100.0) < 30, session.boarding?.platform, session.now)?.let {
            SmallText(it.headline + " · " + it.departure)
        }
    }
    if (leg != null && line != null) {
        val index = session.journey.legs.indexOfFirst { it.id == leg.id }
        val access = if (index < 0) null else if (riding) StationExits.exit(index, session.journey)
            else StationExits.entrance(index, session.journey)
        access?.let { SmallText(it.label(t(if (riding) "Sortie" else "Entrée"))) }
        if (NightBus.offersStopOnRequest(leg)) SmallText(t("Descente à la demande possible entre deux arrêts. Parlez-en au conducteur."))
    }
    ScrollingChips {
        if (riding) ChipButton(t("Corriger ma position"), icon = Icons.Rounded.EditLocationAlt) { page = "arrêt" }
        if (session.canUndo && !session.hasArrived) ChipButton(t("Annuler la correction")) { session.undoCorrection() }
        ChipButton(t("Étapes"), icon = Icons.AutoMirrored.Rounded.FormatListBulleted, isOn = false) { page = "détail" }
        if (!session.isDemo && line != null) {
            ChipButton(t("Signaler"), icon = Icons.Rounded.Flag, isOn = false) { page = "ligne" }
            if (line.mode in setOf(TransitMode.metro, TransitMode.rer, TransitMode.train, TransitMode.tram) && leg.alightingStop != null)
                ChipButton(t("Où monter ?"), isOn = false) { page = "conseil" }
        }
        ChipButton(t("Sécurité"), icon = Icons.Rounded.Shield, isOn = false) { page = "aide" }
        ChipButton(t("Diagnostic"), icon = Icons.Rounded.Sensors, isOn = session.diagnostics.active) { page = "diagnostic" }
    }
    val close = { page = "" }
    when (page) {
        "aide" -> SafetyPage(model, close)
        "ligne" -> if (line != null) LineDetails(model, line, station?.name.orEmpty(), close) else SideEffect(close)
        "diagnostic" -> DiagnosticsPage(model, session, close)
        "détail" -> com.anthoff.ligne.journeys.JourneyDetailScreen(model, session.journey, close, session)
        "arrêt" -> StationChoices(session, close)
        "conseil" -> if (leg != null && line != null && leg.alightingStop != null)
            key(leg.id) { BoardingAdvice(model, session.journey, leg, line, close) }
        else SideEffect(close)
    }
}

@Composable
private fun BoardingAdvice(model: AppModel, journey: Journey, leg: Leg, line: LineInfo, close: () -> Unit) {
    val index = journey.legs.indexOfFirst { it.id == leg.id }
    val stop = leg.alightingStop?.name ?: return
    val next = journey.legs.drop(index + 1).firstOrNull { it.line != null }?.line
    val purpose = next?.let { "correspondance " + CommunityReport.simplified(it.code) } ?: "sortie"
    val scope = rememberCoroutineScope()
    var revision by remember { mutableIntStateOf(0) }
    var sending by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<String?>(null) }
    var message by remember { mutableStateOf("") }
    LaunchedEffect(revision) {
        val tip = runCatching {
            model.account.objects("v1/tips", "tips", listOf("line" to CommunityReport.lineKey(line),
                "stop" to stop, "direction" to line.direction)).mapNotNull { BoardingTip.from(it) }
                .firstOrNull { it.purpose == CommunityReport.simplified(purpose) }
        }
        val best = tip.getOrNull()
        val estimated = if (next == null) StationExits.exit(index, journey)?.let { StationExits.boardingPosition(leg, it) } else null
        result = when {
            best != null -> best.position.advice + " · " + best.count + "/" + best.total + " " + t("avis")
            estimated != null -> estimated.advice + " · " + t("estimation")
            tip.isFailure -> t("Conseils indisponibles")
            else -> t("Aucun conseil pour le moment")
        }
    }
    DetailPage(t("Où monter ?"), close) {
        LineBadge(line)
        SectionTitle(stop + " · " + BoardingTip.purpose(next))
        SmallText(result ?: t("Chargement…"))
        if (model.account.connected) {
            SectionTitle(t("Votre conseil"))
            SmallText(t("Touchez une position pour transmettre votre avis aux voyageurs."))
            for (position in BoardingPosition.entries) ChipButton(position.title, isOn = false) {
                if (!sending) scope.launch {
                    sending = true
                    val payload = buildJsonObject {
                        put("line", Http.json.encodeToJsonElement(line))
                        put("stop", stop)
                        put("direction", line.direction)
                        put("purpose", purpose)
                        put("position", position.name)
                    }
                    message = runCatching { model.account.call("v1/tips", payload.toString()) }
                        .fold({ revision++; t("Merci pour votre conseil !") }, { t("Envoi impossible") })
                    sending = false
                }
            }
            if (message.isNotBlank()) SmallText(message)
        } else SmallText(t("Jumelez votre compte pour ajouter un conseil."))
    }
}

@Composable
internal fun StationChoices(session: GuidanceSession, close: () -> Unit) {
    val p = session.progress
    val leg = session.correctionSection?.let { session.journey.legs[it] }
    if (leg == null) {
        SideEffect(close)
        return
    }
    JourneySheet(t("Je suis à…"), close) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            SmallText(t("Indiquez l’arrêt où vous vous trouvez pour recaler le guidage."))
            SettingsGroup {
                val choices = if (session.hasArrived) 1 until leg.stops.lastIndex else leg.stops.indices
                for (index in choices) {
                    val stop = leg.stops[index]
                    if (index > choices.first) Divider(Modifier.padding(start = 16.dp))
                    SettingRow(LigneFormat.shortName(stop.name), onClick = {
                        session.correctStation(index)
                        close()
                    }) {
                        Text(LigneFormat.time(stop.arrival), color = if (stop.id == p.nextStop?.id) Palette.live else Palette.muted,
                            fontSize = 14.sp)
                    }
                }
            }
            if (!session.hasArrived) {
                ChipButton(t("Je ne suis pas à bord"), icon = Icons.AutoMirrored.Rounded.Undo) { session.denyRide(); close() }
            }
        }
    }
}
