package com.anthoff.ligne.traffic

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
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

import kotlinx.serialization.json.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

class Community(private val model: AppModel) {
    var reports by mutableStateOf<List<CommunityReport>>(emptyList())
        private set
    var fetched: Date? = null
        private set

    suspend fun refresh(force: Boolean = false) {
        if (model.isDemo || !force && fetched?.let { Date.now() - it < 45 } == true) return
        val rows = model.account.objects("v1/reports", "reports")
        reports = rows.mapNotNull(CommunityReport::from)
        fetched = Date.now()
    }

    suspend fun report(line: LineInfo, kind: CommunityReport.Kind, minutes: Int?, station: String, direction: String) {
        val body = buildJsonObject {
            put("line", Http.json.encodeToJsonElement(line))
            put("kind", kind.name)
            if (kind == CommunityReport.Kind.delay && minutes != null) put("minutes", minutes)
            put("direction", direction.trim())
            put("stop", station.trim())
        }
        model.account.call("v1/reports", body.toString())
        runCatching { refresh(true) }
    }

    suspend fun vote(report: CommunityReport, confirm: Boolean) {
        val body = buildJsonObject { put("key", report.key); put("vote", if (confirm) "confirm" else "deny") }
        model.account.call("v1/reports/vote", body.toString())
        refresh(true)
    }
}

@Composable
internal fun Reports(model: AppModel, line: LineInfo? = null) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf(false) }
    val rows = model.community.reports.filter { line == null || it.concerns(line, line.direction) }
    if (rows.isEmpty()) return
    Card(Modifier.fillMaxWidth()) {
        Eyebrow(t("Signalements des voyageurs"))
        rows.take(if (line == null) 5 else 10).forEach { report ->
            Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                report.line?.let { LineBadge(it, 22.dp) }
                Text(report.summary, color = Palette.text, fontWeight = FontWeight.SemiBold)
            }
            SmallText((listOfNotNull(report.direction) + report.stops.take(3) + LigneFormat.time(report.lastAt))
                .filter { it.isNotBlank() }.joinToString(" · "))
            if (!report.mine && model.account.connected) ScrollingChips {
                for ((choice, label) in listOf("confirm" to "Je confirme", "deny" to "C’est terminé")) {
                    ChipButton(t(label), isOn = report.myVote == choice) {
                        if (!busy) scope.launch {
                            busy = true
                            failure = runCatching { model.community.vote(report, choice == "confirm") }.isFailure
                            busy = false
                        }
                    }
                }
            }
        }
        if (failure) SmallText(t("Vote non enregistré. Réessaie plus tard."))
    }
}

@Composable
fun LineDetails(model: AppModel, line: LineInfo, stop: String = "", close: () -> Unit) {
    var detail by remember { mutableStateOf<LineTraffic?>(null) }
    var failed by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    var report by remember { mutableStateOf(false) }
    val context = LocalContext.current
    LaunchedEffect(line.id, refresh) {
        failed = false
        val id = model.trafficFeed?.line(line)?.id ?: line.id
        if (id != null && !model.isDemo) {
            runCatching { LineTraffic.decode(model.account.call("v1/traffic/line", query = listOf("id" to id))) }
                .onSuccess { detail = it }.onFailure { failed = true }
        } else failed = true
        runCatching { model.community.refresh(true) }
    }
    DetailPage(line.displayName, close) {
        val status = model.statuses.firstOrNull { AppModel.sameLine(it.line, line) }
        val row = TrafficRow.describe(line, status, model.trafficFeed)
        Card(Modifier.fillMaxWidth()) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                LineBadge(line, 32.dp)
                Text(row.headline, color = Palette.text, fontWeight = FontWeight.Bold)
            }
            row.details.forEach { SmallText(it) }
            detail?.updatedAt?.let { SmallText(t("Mis à jour %@", LigneFormat.time(it))) }
            if (failed) SmallText(t("Détails indisponibles pour le moment."))
        }
        ScrollingChips {
            ChipButton(t("Signaler"), icon = Icons.Rounded.Flag, isOn = report) { report = !report }
            ChipButton(t("Actualiser"), isOn = false) { refresh++ }
            TrafficLinks.liveSearch(line)?.let { url ->
                ChipButton(t("Voir sur X"), isOn = false) { context.openLink(url.toString()) }
            }
        }
        if (report) ReportForm(model, line, stop) { report = false }
        if (model.destination != null && line.id != null && model.guidance == null) {
            ChipButton(t("Éviter cette ligne"), isOn = false) { close(); model.planB(line) }
        }
        Reports(model, line)
        val info = detail
        if (info == null && !failed) Spinner()
        if (info != null) {
            val groups = listOf("En cours" to info.current, "À venir" to info.upcoming, "Informations" to info.information)
            for ((title, items) in groups) {
                if (items.isNotEmpty()) Eyebrow(t(title))
                for (event in items) Card(Modifier.fillMaxWidth()) {
                    Text(event.title, color = if (event.isActive) Palette.warningTitle else Palette.text, fontWeight = FontWeight.Bold)
                    if (event.message.isNotBlank()) SmallText(event.message)
                    TrafficFeedText.stops(event)?.let { SmallText(it) }
                    event.periods.forEach { SmallText(TrafficFeedText.range(it, Date.now())) }
                }
            }
        }
    }
}

@Composable
private fun ReportForm(model: AppModel, line: LineInfo, stop: String, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var kind by remember { mutableStateOf(CommunityReport.Kind.delay) }
    var minutes by remember { mutableIntStateOf(5) }
    var direction by remember { mutableStateOf(line.direction) }
    var station by remember { mutableStateOf(stop) }
    var state by remember { mutableStateOf("") }
    Card(Modifier.fillMaxWidth()) {
        if (!model.account.connected) {
            SmallText(t("Jumelle ton compte dans Profil pour signaler un incident ou voter."))
            return@Card
        }
        ScrollingChips {
            CommunityReport.Kind.entries.forEach { item ->
                ChipButton(item.title, isOn = item == kind) { kind = item }
            }
        }
        if (kind == CommunityReport.Kind.delay) ScrollingChips {
            listOf(5, 10, 15, 20, 30, 45, 60).forEach { n -> ChipButton("$n min", isOn = minutes == n) { minutes = n } }
        }
        OutlinedTextField(direction, { direction = it.take(120) }, label = { Text(t("Direction")) }, singleLine = true)
        OutlinedTextField(station, { station = it.take(120) }, label = { Text(t("Gare ou arrêt")) }, singleLine = true)
        SmallText(t("Le sens et l’arrêt seront visibles par les autres voyageurs."))
        if (state == "ok") Text(t("Merci pour votre signalement."), color = Palette.live)
        else PrimaryButton(t("Envoyer le signalement"), enabled = state != "busy") {
            state = "busy"
            scope.launch {
                state = if (runCatching { model.community.report(line, kind, minutes, station, direction) }.isSuccess) "ok" else "error"
            }
        }
        if (state == "error") SmallText(t("Signalement non envoyé. Réessayez plus tard."))
    }
}
