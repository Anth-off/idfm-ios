package com.anthoff.ligne.history

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import com.anthoff.ligne.ui.LocalBottomBar
import java.time.format.DateTimeFormatter

@Composable
internal fun TravelStatsPage(model: AppModel, close: () -> Unit) {
    var period by remember { mutableStateOf(TravelStats.Period.month) }
    val records = model.account.trips
    val prefs = model.preferences
    val stats = remember(records, period, prefs.values) { TravelStats(records, Date.now(), period, prefs.pass, prefs.reduced) }
    BackHandler(onBack = close)
    Column(Modifier.fillMaxSize().statusBarsPadding().padding(horizontal = 20.dp)) {
        PageTitle(t("Statistiques"), close, back = true)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 28.dp + LocalBottomBar.current),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            SegmentedChoice(TravelStats.Period.entries.zip(listOf(t("Ce mois"), t("Cette année"), t("Depuis le début"))),
                period, pill = true) { period = it }
            if (stats.count == 0) {
                EmptyState(t("Aucun trajet sur cette période."), t("Vos statistiques se remplissent à chaque trajet guidé ou validation Navigo."))
            } else {
                StatCards(stats)
                Collection(stats)
                Records(stats)
            }
        }
    }
}

private data class Metric(val icon: ImageVector, val color: Color, val value: String, val label: String)

@Composable
private fun StatCards(stats: TravelStats) {
    val days = stats.days.size
    val values = listOf(
        Metric(Icons.Rounded.DirectionsTransit, Palette.position, stats.count.toString(), t(if (stats.count > 1) "trajets" else "trajet")),
        Metric(Icons.Rounded.Route, Palette.live, number(stats.footprint.kilometers), t("km en transport")),
        Metric(Icons.Rounded.Schedule, Palette.violet, LigneFormat.duration(stats.transit), t("à bord")),
        Metric(Icons.Rounded.Euro, Palette.warning, euros(stats.spent), t("dépensés")),
        Metric(Icons.Rounded.Eco, Palette.live, number(stats.footprint.avoided) + " kg", t("de CO₂ évités")),
        Metric(Icons.Rounded.CalendarMonth, Palette.position, days.toString(), t(if (days == 1) "jour en transport" else "jours en transport")),
    )
    val columns = if (LocalDensity.current.fontScale > 1.35f) 1 else 2
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        values.chunked(columns).forEach { metrics ->
            Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (metric in metrics) {
                    Card(Modifier.weight(1f).fillMaxHeight(), padding = 15.dp) {
                        Icon(metric.icon, null, tint = metric.color, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.height(10.dp))
                        Text(metric.value, style = Fonts.display(if (metric.value.length > 8) 25.sp else 30.sp))
                        Spacer(Modifier.height(6.dp))
                        Text(metric.label, color = Palette.muted, fontSize = 12.sp)
                    }
                }
            }
        }
    }
}

@Composable
private fun Collection(stats: TravelStats) {
    val modes = listOf(TransitMode.metro to "Métro", TransitMode.rer to "RER", TransitMode.tram to "Tram")
    val lines = remember(stats) { stats.lines.map { it.first() } }
    Card(Modifier.fillMaxWidth()) {
        SectionTitle(t("Votre collection de lignes"))
        for ((mode, label) in modes) {
            val collection = stats.collection(mode)
            Row(Modifier.padding(top = 16.dp, bottom = 7.dp)) {
                Text(t(label), color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Text("${collection.values.count { it > 0 }}/${collection.size}", fontSize = 13.sp, color = Palette.muted)
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                collection.forEach { (code, count) ->
                    val used = if (count > 0) lines.find {
                        it.mode == mode && it.code.uppercase().replace(" ", "").replace("BIS", "B") == code
                    } else null
                    if (used != null) LineBadge(used, 29.dp) else {
                        val stroke = Palette.stroke
                        Box(Modifier.size(29.dp).semantics { contentDescription = code }, contentAlignment = Alignment.Center) {
                            Canvas(Modifier.matchParentSize().padding(1.dp)) {
                                val dash = Stroke(1.6.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx())))
                                if (mode == TransitMode.metro) drawCircle(stroke, style = dash)
                                else drawRoundRect(stroke, cornerRadius = CornerRadius(8.dp.toPx()), style = dash)
                            }
                            Text(code, fontSize = with(LocalDensity.current) { 10.dp.toSp() }, fontWeight = FontWeight.Bold,
                                color = Palette.faint, fontFamily = Fonts.condensed)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Records(stats: TravelStats) {
    Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Card(Modifier.fillMaxWidth()) {
            SectionTitle(t("Mes records"))
            SmallText(t("Série record") + " · " + stats.streak)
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
