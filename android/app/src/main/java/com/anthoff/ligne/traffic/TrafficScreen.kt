package com.anthoff.ligne.traffic

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.LineStatus
import com.anthoff.ligne.core.TrafficLevel
import com.anthoff.ligne.core.TrafficRow
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.Divider
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.GroupTitle
import com.anthoff.ligne.ui.LargeTitle
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.LocalBottomBar
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.SearchBar
import com.anthoff.ligne.ui.Spinner
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

/** L'état des lignes : les vôtres d'abord, puis métro, RER, train, tram ; une recherche pour les bus. */
@Composable
fun TrafficScreen(model: AppModel) {
    var query by remember { mutableStateOf("") }
    var detail by remember { mutableStateOf<LineStatus?>(null) }
    detail?.let { LineDetails(model, it.line) { detail = null } }
    LaunchedEffect(Unit) {
        val updated = model.trafficUpdated
        if (updated == null || Date.now().timeIntervalSince(updated) > 120) model.refreshTraffic()
    }
    LaunchedEffect(model) {
        while (true) {
            runCatching { model.community.refresh() }
            kotlinx.coroutines.delay(60_000)
        }
    }
    val statuses = model.shownStatuses
    val mine = model.myLines
    val searched = remember(query, model.trafficFeed, statuses, mine) {
        val term = query.trim()
        if (term.isBlank()) emptyList() else {
            val network = model.trafficFeed?.search(term)?.map { it.status }.orEmpty()
            val local = statuses.filter { it.line.displayName.contains(term, ignoreCase = true) }
            network + local.filterNot { found -> network.any { AppModel.sameLine(it.line, found.line) } }
        }
    }

    LazyColumn(
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 18.dp, bottom = 32.dp + LocalBottomBar.current),
        modifier = Modifier.fillMaxSize().statusBarsPadding().imePadding(),
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 10.dp)) {
                LargeTitle(t("Trafic"), Modifier.weight(1f))
                if (model.trafficLoad.isLoading) Spinner(18.dp, Palette.muted)
                else CircleButton(Icons.Rounded.Refresh, t("Actualiser"), size = 40.dp, border = true) { model.refreshTrafficSoon() }
            }
            SearchBar(query, { query = it }, t("Rechercher une ligne (bus, métro…)"), Modifier.padding(bottom = 10.dp))
        }
        if (query.isNotBlank()) {
            if (searched.isEmpty()) item { EmptyState(title = t("Aucune ligne trouvée.")) }
            itemsIndexed(searched, key = { i, status -> "s-$i-" + status.id }) { index, status ->
                StatusRow(status, model, index, searched.size) { detail = status }
            }
            return@LazyColumn
        }
        item { Reports(model) }
        if (statuses.isEmpty()) {
            item {
                val failure = model.trafficLoad.errorMessage
                if (failure != null) EmptyState(title = t("Info trafic indisponible pour l'instant."), message = failure)
                else if (!model.trafficLoad.isLoading) EmptyState(title = t("Info trafic indisponible pour l'instant."))
            }
            return@LazyColumn
        }
        if (mine.isNotEmpty()) {
            item { Column(Modifier.padding(top = 16.dp)) { GroupTitle(t("Mes lignes")) } }
            itemsIndexed(mine, key = { i, line -> "m-$i-" + (line.id ?: line.code) }) { index, line ->
                val status = statuses.firstOrNull { AppModel.sameLine(it.line, line) }
                    ?: model.trafficFeed?.line(line)?.status
                    ?: LineStatus(line, TrafficLevel.normal, emptyList())
                StatusRow(status, model, index, mine.size) { detail = status }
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
            item(key = "g-" + mode.name) { Column(Modifier.padding(top = 24.dp)) { GroupTitle(title) } }
            itemsIndexed(lines, key = { i, status -> mode.name + "-$i-" + status.id }) { index, status ->
                StatusRow(status, model, index, lines.size) { detail = status }
            }
        }
    }
}


/** « 2 » avant « 10 », « 3bis » après « 3 ». */
private fun naturalKey(line: LineInfo): String {
    val digits = line.code.takeWhile { it.isDigit() }
    return digits.padStart(4, '0') + line.code.drop(digits.length)
}

@Composable
private fun StatusRow(status: LineStatus, model: AppModel, index: Int, count: Int, onToggle: () -> Unit) {
    val row = TrafficRow.describe(status.line, status, model.trafficFeed)
    val color = when (row.tone) {
        TrafficRow.Tone.blocked -> Palette.blocked
        TrafficRow.Tone.warning -> Palette.warning
        TrafficRow.Tone.normal -> Palette.live
    }
    val top = if (index == 0) 22.dp else 0.dp
    val bottom = if (index == count - 1) 22.dp else 0.dp
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(top, top, bottom, bottom))
        .background(Palette.surface).pressable(0.99f, onClick = onToggle)) {
        Row(Modifier.padding(18.dp, 16.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            LineBadge(status.line, 30.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(row.headline, color = color, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                row.details.firstOrNull { it.isNotBlank() && it != row.headline }?.let {
                    Text(it, color = Palette.muted, fontSize = 13.sp, lineHeight = 17.sp, maxLines = 2,
                        overflow = TextOverflow.Ellipsis)
                }
            }
            Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(19.dp))
        }
        if (index != count - 1) Divider(Modifier.padding(start = 60.dp, end = 16.dp))
    }
}
