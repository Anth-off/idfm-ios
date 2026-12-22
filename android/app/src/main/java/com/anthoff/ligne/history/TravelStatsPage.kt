package com.anthoff.ligne.history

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

import java.time.format.DateTimeFormatter

@Composable
internal fun TravelStatsPage(model: AppModel, close: () -> Unit) {
    var period by remember { mutableStateOf(TravelStats.Period.month) }
    val records = model.account.trips
    val prefs = model.preferences
    val stats = remember(records, period, prefs.values) { TravelStats(records, Date.now(), period, prefs.pass, prefs.reduced) }
    DetailPage(t("Mes statistiques"), close) {
        ScrollingChips {
            TravelStats.Period.entries.zip(listOf("Ce mois", "Cette année", "Depuis le début")).forEach { (item, label) ->
                ChipButton(t(label), isOn = item == period) { period = item }
            }
        }
        if (stats.count == 0) {
            SmallText(t("Aucun trajet sur cette période."))
            return@DetailPage
        }
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Trajets"))
            Text(stats.count.toString(), style = Fonts.display(46.sp), color = Palette.live)
            Text(LigneFormat.duration(stats.transit) + " · " + number(stats.footprint.kilometers) + " km", color = Palette.text)
            SmallText(t("CO₂ évité") + " · " + number(stats.footprint.avoided) + " kg")
            SmallText(t("Dépense estimée") + " · " + euros(stats.spent))
            SmallText(t("Jours actifs") + " · " + stats.days.size + "  /  " + t("Série record") + " · " + stats.streak)
        }
        for ((mode, label) in listOf(TransitMode.metro to "Métro", TransitMode.rer to "RER", TransitMode.tram to "Tram")) {
            val collection = stats.collection(mode)
            Card(Modifier.fillMaxWidth()) {
                Eyebrow(label + " · " + collection.values.count { it > 0 } + " / " + collection.size)
                collection.entries.chunked(5).forEach { group ->
                    Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        group.forEach { (code, count) ->
                            Text(code, fontSize = 13.sp, fontWeight = FontWeight.Bold,
                                color = if (count > 0) Palette.background else Palette.muted,
                                modifier = Modifier.clip(RoundedCornerShape(16.dp))
                                    .background(if (count > 0) Palette.live else Palette.track).padding(10.dp, 7.dp))
                        }
                    }
                }
            }
        }
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Mes records"))
            stats.best?.let { SmallText(it.key.format(DateTimeFormatter.ofPattern("d MMMM", Texts.locale)) + " · " + it.value + " " + t("trajets")) }
            listOf(t("Le plus long") to stats.longest, t("Le plus loin") to stats.farthest,
                t("Le plus tôt") to stats.earliest, t("Le plus tard") to stats.latest).forEachIndexed { index, (label, trip) ->
                if (trip != null) {
                    val value = when (index) {
                        0 -> LigneFormat.duration(trip.duration)
                        1 -> number((trip.distance ?: 0.0) / 1000) + " km"
                        else -> LigneFormat.time(trip.start)
                    }
                    Text("$label · $value", color = Palette.text, modifier = Modifier.padding(top = 10.dp), fontWeight = FontWeight.Bold)
                    SmallText(listOf(trip.origin, trip.destination).filter { it.isNotBlank() }.joinToString(" → "))
                }
            }
        }
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Rythme de voyage"))
            Bars(stats.week, (1..7).map { java.time.DayOfWeek.of(it).getDisplayName(java.time.format.TextStyle.SHORT, Texts.locale) })
            Bars(stats.hours.chunked(3).map { it.sum() }, (0..21 step 3).map { "${it}h" })
        }
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Mes lignes"))
            stats.lines.take(10).forEach {
                Row(Modifier.padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(it.first(), 24.dp)
                    SmallText(it.first().displayName + " · " + it.size + " ×")
                }
            }
            Eyebrow(t("Mes stations"))
            stats.stations.forEach { SmallText(it.key + " · " + it.value + " ×") }
        }
    }
}

@Composable
private fun Bars(values: List<Int>, labels: List<String>) {
    val max = (values.maxOrNull() ?: 0).coerceAtLeast(1)
    Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        values.forEachIndexed { index, n ->
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(n.toString(), color = Palette.text, fontSize = 11.sp)
                Box(Modifier.height(64.dp).fillMaxWidth(), contentAlignment = Alignment.BottomCenter) {
                    Box(Modifier.fillMaxWidth().height((2 + 60 * n / max).dp).clip(RoundedCornerShape(5.dp))
                        .background(if (n > 0) Palette.live else Palette.track))
                }
                Text(labels[index], color = Palette.muted, fontSize = 11.sp)
            }
        }
    }
}
