package com.anthoff.ligne.pass

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import java.text.NumberFormat
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle

@Composable
internal fun Report(model: AppModel) {
    val periods = listOf(7, 30, 90)
    var days by rememberSaveable {
        mutableIntStateOf(model.store.string("pass.period")?.toIntOrNull()?.takeIf { it in periods } ?: 30)
    }
    val trips = model.account.trips
    val today = Date.now().instant.atZone(PARIS).toLocalDate()
    val report = remember(trips, days, today) { PassReport.make(trips, Date.now(), days) }
    val current = report.current
    val previous = report.previous
    Text(t("Bilan de mes trajets"), fontSize = 22.sp, fontWeight = FontWeight.Bold, color = Palette.text)
    SegmentedChoice(periods.map { it to t("$it jours") }, days, pill = true) {
        days = it
        model.store.setString("pass.period", it.toString())
    }
    if (current.count + previous.count == 0) {
        SmallText(t("Vos statistiques se remplissent à chaque trajet guidé ou validation Navigo."))
        return
    }
    if (current.count > 0) {
        Departures(current, previous)
        if (current.lines.isNotEmpty()) Card(Modifier.fillMaxWidth()) {
            SectionTitle(t("Mes lignes les plus prises"))
            current.lines.take(3).forEach { lines ->
                Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(lines.first())
                    Text(lines.first().displayName, modifier = Modifier.weight(1f), color = Palette.text)
                    Text("${lines.size} / ${current.count}", color = Palette.accent, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
    SectionTitle(t("Comparaison de deux périodes"))
    Comparison(report)
    SmallText(t("La période récente inclut aujourd’hui. Les durées et distances inconnues sont exclues des calculs. Le CO₂ évité est une estimation."))
    WeeklyRhythm(current, previous)
    if (current.count == 0) return

    // Conserver la répartition sur la période et le détail du record disponibles sur Android.
    val date = DateTimeFormatter.ofPattern("d MMM", Texts.locale)
    Card(Modifier.fillMaxWidth()) {
        SectionTitle(report.firstDay.format(date) + " – " + today.format(date))
        Chart(report.bars) { i ->
            val start = report.firstDay.plusDays((i * days + report.bars.lastIndex).toLong() / report.bars.size)
            start.format(date)
        }
        current.longest?.let {
            Eyebrow(t("Le plus long trajet"))
            Text(it.origin + " → " + it.destination + " · " + LigneFormat.duration(it.duration), color = Palette.text)
        }
    }
}

@Composable
private fun Departures(current: PassReport.Period, previous: PassReport.Period) {
    Card(Modifier.fillMaxWidth(), radius = 20.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(current.count.toString(), style = Fonts.display(36.sp), color = Palette.accent)
            Text(t("Trajets"), color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            val delta = current.count - previous.count
            Text((if (delta > 0) "+" else "") + delta, color = Palette.accent, fontWeight = FontWeight.Bold,
                modifier = Modifier.background(Palette.accent.copy(alpha = 0.16f), CircleShape).padding(10.dp, 6.dp))
        }
        Text(t("Écart avec la période précédente"), fontSize = 12.sp, color = Palette.textSecondary,
            modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.End)
        HorizontalDivider(Modifier.padding(vertical = 12.dp), color = Palette.divider)
        SectionTitle(t("Heures de départ"))
        Chart(current.byHour) { "$it h" }
        Row(Modifier.fillMaxWidth()) {
            repeat(4) { Text("${it * 6} h", fontSize = 12.sp, color = Palette.textSecondary, modifier = Modifier.weight(1f)) }
        }
    }
}

@Composable
private fun Chart(values: List<Int>, label: (Int) -> String) {
    val peak = (values.maxOrNull() ?: 0).coerceAtLeast(1)
    Row(Modifier.height(84.dp).fillMaxWidth().padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(3.dp),
        verticalAlignment = Alignment.Bottom) {
        values.forEachIndexed { index, count ->
            val color = Palette.accent.copy(alpha = when (count) { 0 -> 0.18f; peak -> 1f; else -> 0.55f })
            Box(Modifier.weight(1f).fillMaxHeight((count.toFloat() / peak).coerceAtLeast(0.05f))
                .background(color, RoundedCornerShape(3.dp)).semantics { contentDescription = label(index) + " · " + count })
        }
    }
}

@Composable
private fun Comparison(report: PassReport) {
    val date = DateTimeFormatter.ofPattern("dd/MM", Texts.locale)
    val decimal = NumberFormat.getNumberInstance(Texts.locale).apply { maximumFractionDigits = 1 }
    fun range(day: LocalDate) = day.format(date) + " – " + day.plusDays(report.days - 1L).format(date)
    fun time(seconds: Double?) = seconds?.let(LigneFormat::duration) ?: "—"
    val rows = buildList {
        add(Triple("Période", range(report.firstDay), range(report.firstDay.minusDays(report.days.toLong()))))
        fun metric(title: String, format: PassReport.Period.() -> String) {
            add(Triple(title, report.current.format(), report.previous.format()))
        }
        metric("Trajets") { count.toString() }
        metric("Jours de trajet") { activeDays.toString() }
        metric("Jours consécutifs") { longestStreak.toString() }
        metric("Lignes empruntées") { lines.size.toString() }
        metric("Avec correspondance") { connections.toString() }
        metric("Temps de trajet") { time(duration) }
        metric("Durée moyenne") { time(averageDuration) }
        metric("Trajet le plus long") { time(longest?.duration) }
        metric("Distance") { if (carbon.trips > 0) decimal.format(carbon.kilometers) + " km" else "—" }
        metric("Arrêts parcourus") { stops.toString() }
        metric("CO₂ évité") { if (carbon.trips > 0) decimal.format(carbon.avoided) + " kg" else "—" }
        if (report.current.delays.isNotEmpty() || report.previous.delays.isNotEmpty()) {
            metric("À l’heure ou jusqu’à 5 min de retard") {
                if (delays.isEmpty()) "—" else "$withinFiveMinutes / ${delays.size} · $onTime %"
            }
        }
    }
    val large = LocalDensity.current.fontScale > 1.18f
    Card(Modifier.fillMaxWidth(), padding = 13.dp) {
        if (!large) ComparisonRow("", t("Récente"), t("Précédente"))
        rows.forEach { (title, current, previous) ->
            if (large) {
                Text(t(title), color = Palette.text, fontWeight = FontWeight.Bold, modifier = Modifier.padding(vertical = 8.dp))
                Text(t("Récente") + " · " + current, color = Palette.accent)
                Text(t("Précédente") + " · " + previous, color = Palette.textSecondary, modifier = Modifier.padding(bottom = 10.dp))
            } else ComparisonRow(t(title), current, previous)
            HorizontalDivider(color = Palette.divider)
        }
    }
}

@Composable
private fun ComparisonRow(title: String, current: String, previous: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        Text(title, color = Palette.text, fontSize = 13.sp, modifier = Modifier.weight(1.15f))
        Text(current, color = Palette.accent, fontWeight = FontWeight.Bold, fontSize = 13.sp,
            textAlign = TextAlign.End, modifier = Modifier.weight(1f))
        Text(previous, color = Palette.textSecondary, fontSize = 13.sp, textAlign = TextAlign.End, modifier = Modifier.weight(1f))
    }
}

@Composable
private fun WeeklyRhythm(current: PassReport.Period, previous: PassReport.Period) {
    val peak = maxOf(1, current.byWeekday.max(), previous.byWeekday.max())
    Card(Modifier.fillMaxWidth()) {
        SectionTitle(t("Trajets par jour de la semaine"))
        Row(Modifier.padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("● " + t("Récente"), color = Palette.accent, fontSize = 13.sp, modifier = Modifier.weight(1f))
            Text("● " + t("Précédente"), color = Palette.muted, fontSize = 13.sp, modifier = Modifier.weight(1f))
        }
        DayOfWeek.values().forEachIndexed { i, day ->
            Row(Modifier.fillMaxWidth().padding(vertical = 5.dp).semantics(mergeDescendants = true) {},
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(day.getDisplayName(TextStyle.SHORT, Texts.locale), color = Palette.text, fontSize = 14.sp,
                    modifier = Modifier.widthIn(min = 45.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    listOf(current, previous).forEach { period ->
                        val recent = period === current
                        val label = t(if (recent) "Récente" else "Précédente") + " · " + period.byWeekday[i]
                        Box(Modifier.fillMaxWidth().height(8.dp).semantics { contentDescription = label }) {
                            Box(Modifier.fillMaxHeight().fillMaxWidth(period.byWeekday[i].toFloat() / peak)
                                .background(if (recent) Palette.accent else Palette.muted, CircleShape))
                        }
                    }
                }
            }
        }
    }
}
