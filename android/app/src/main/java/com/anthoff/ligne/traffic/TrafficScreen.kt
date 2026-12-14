package com.anthoff.ligne.traffic

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.LineStatus
import com.anthoff.ligne.core.TrafficLevel
import com.anthoff.ligne.core.TrafficRow
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.Spinner
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

/** L'état des lignes : les vôtres d'abord, puis métro, RER, train, tram ; une recherche pour les bus. */
@Composable
fun TrafficScreen(model: AppModel) {
    var query by remember { mutableStateOf("") }
    var open by remember { mutableStateOf(setOf<String>()) }
    LaunchedEffect(Unit) {
        val updated = model.trafficUpdated
        if (updated == null || Date.now().timeIntervalSince(updated) > 120) model.refreshTraffic()
    }
    val statuses = model.shownStatuses
    val mine = model.myLines
    val searched = remember(query, model.trafficFeed) {
        if (query.isBlank()) emptyList() else model.trafficFeed?.search(query.trim())?.map { it.status } ?: emptyList()
    }

    LazyColumn(
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxSize().statusBarsPadding(),
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Eyebrow(model.trafficUpdated?.let { t("Mis à jour %@", LigneFormat.time(it)) } ?: t("Info trafic"))
                    Text(t("Trafic"), style = Fonts.display(40.sp), color = Palette.text)
                }
                if (model.trafficLoad.isLoading) Spinner(18.dp, Palette.muted)
                else CircleButton(Icons.Rounded.Refresh, t("Actualiser"), size = 40.dp) { model.refreshTrafficSoon() }
            }
        }
        if (model.trafficFeed != null) {
            item {
                TextField(
                    value = query,
                    onValueChange = { query = it },
                    singleLine = true,
                    placeholder = { Text(t("Rechercher une ligne (bus, métro…)"), color = Palette.faint) },
                    leadingIcon = { Icon(Icons.Rounded.Search, null, tint = Palette.muted) },
                    shape = RoundedCornerShape(16.dp),
                    colors = TextFieldDefaults.colors(
                        focusedContainerColor = Palette.surface, unfocusedContainerColor = Palette.surface,
                        focusedIndicatorColor = Palette.surface, unfocusedIndicatorColor = Palette.surface,
                        cursorColor = Palette.text, focusedTextColor = Palette.text, unfocusedTextColor = Palette.text,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        if (query.isNotBlank()) {
            if (searched.isEmpty()) item { EmptyState(title = t("Aucune ligne trouvée.")) }
            items(searched, key = { "s-" + it.id }) { status -> StatusRow(status, model, open) { open = toggle(open, it) } }
            return@LazyColumn
        }
        if (statuses.isEmpty()) {
            item {
                val failure = model.trafficLoad.errorMessage
                if (failure != null) EmptyState(title = t("Info trafic indisponible pour l'instant."), message = failure)
                else if (!model.trafficLoad.isLoading) EmptyState(title = t("Info trafic indisponible pour l'instant."))
            }
            return@LazyColumn
        }
        if (mine.isNotEmpty()) {
            item { Eyebrow(t("Mes lignes"), modifier = Modifier.padding(top = 8.dp)) }
            items(mine, key = { "m-" + (it.id ?: it.code) }) { line ->
                val status = statuses.firstOrNull { AppModel.sameLine(it.line, line) }
                    ?: model.trafficFeed?.line(line)?.status
                    ?: LineStatus(line, TrafficLevel.normal, emptyList())
                StatusRow(status, model, open) { open = toggle(open, it) }
            }
        }
        val groups = listOf(
            TransitMode.metro to t("Métro"), TransitMode.rer to t("RER"), TransitMode.train to t("Train"),
            TransitMode.tram to t("Tram"), TransitMode.cable to t("Câble"), TransitMode.bus to t("Bus"),
        )
        for ((mode, title) in groups) {
            val lines = statuses.filter { it.line.mode == mode }
                .let { if (mode == TransitMode.bus) it.filter { status -> status.level != TrafficLevel.normal } else it }
                .sortedWith(compareByDescending<LineStatus> { it.level.raw }.thenBy { naturalKey(it.line) })
            if (lines.isEmpty()) continue
            item(key = "g-" + mode.name) { Eyebrow(title, modifier = Modifier.padding(top = 8.dp)) }
            items(lines, key = { mode.name + "-" + it.id }) { status -> StatusRow(status, model, open) { open = toggle(open, it) } }
        }
    }
}

private fun toggle(set: Set<String>, id: String) = if (id in set) set - id else set + id

/** « 2 » avant « 10 », « 3bis » après « 3 ». */
private fun naturalKey(line: LineInfo): String {
    val digits = line.code.takeWhile { it.isDigit() }
    return digits.padStart(4, '0') + line.code.drop(digits.length)
}

@Composable
private fun StatusRow(status: LineStatus, model: AppModel, open: Set<String>, onToggle: (String) -> Unit) {
    val row = TrafficRow.describe(status.line, status, model.trafficFeed)
    val expanded = status.id in open
    val color = when (row.tone) {
        TrafficRow.Tone.blocked -> Palette.blocked
        TrafficRow.Tone.warning -> Palette.warningTitle
        TrafficRow.Tone.normal -> Palette.textSecondary
    }
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(Palette.surface)
            .pressable(0.98f, enabled = row.details.isNotEmpty()) { onToggle(status.id) }
            .padding(14.dp)
            .animateContentSize(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            LineBadge(status.line, 28.dp)
            Text(row.headline, color = color, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = if (expanded) 6 else 2)
        }
        if (expanded) {
            for (detail in row.details) Text(detail, color = Palette.textSecondary, fontSize = 13.sp, lineHeight = 18.sp)
        }
    }
}
