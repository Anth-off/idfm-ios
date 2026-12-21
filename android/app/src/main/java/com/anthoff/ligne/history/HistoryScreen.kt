package com.anthoff.ligne.history

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import com.anthoff.ligne.core.CarbonFootprint
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.TripRecord
import com.anthoff.ligne.ui.Card
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.Toasts
import com.anthoff.ligne.ui.combinedPressable
import com.anthoff.ligne.ui.t
import java.text.NumberFormat
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private val paris: ZoneId = ZoneId.of("Europe/Paris")

/** Mes trajets : ceux faits avec le guidage, jour par jour, et le bilan du mois (kilomètres, CO₂ évité). */
@Composable
fun HistoryScreen(model: AppModel, onRepeat: (String) -> Unit) {
    val trips = model.account.trips.sortedByDescending { it.start }
    val today = LocalDate.now(paris)
    val monthTrips = trips.filter { it.start.instant.atZone(paris).toLocalDate().let { d -> d.year == today.year && d.month == today.month } }
    val summary = CarbonFootprint.summary(monthTrips)
    val byDay = trips.groupBy { it.start.instant.atZone(paris).toLocalDate() }

    LazyColumn(
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxSize().statusBarsPadding(),
    ) {
        item {
            Column {
                Eyebrow(t("Historique"))
                Text(t("Mes trajets"), style = Fonts.display(40.sp), color = Palette.text)
            }
        }
        item { com.anthoff.ligne.pass.PassEntry(model) }
        if (trips.isEmpty()) {
            item {
                EmptyState(
                    title = t("Aucun trajet pour l'instant"),
                    message = t("Les trajets faits avec le guidage s'ajoutent ici tout seuls."),
                )
            }
            return@LazyColumn
        }
        item {
            Card(Modifier.fillMaxWidth()) {
                Eyebrow(DateTimeFormatter.ofPattern("LLLL yyyy", Texts.locale).format(today))
                Row(Modifier.fillMaxWidth().padding(top = 10.dp)) {
                    Fact(t("Trajets"), "${monthTrips.size}", Modifier.weight(1f))
                    Fact(t("En transport"), "${number(summary.kilometers)} km", Modifier.weight(1f))
                    Fact(t("CO₂ évité"), "${number(summary.avoided)} kg", Modifier.weight(1f))
                }
            }
        }
        item { ExpenseCard(model, trips) }
        for ((day, list) in byDay) {
            item(key = "d-$day") {
                Eyebrow(dayTitle(day, today), modifier = Modifier.padding(top = 8.dp))
            }
            items(list, key = { it.id }) { trip ->
                TripRow(trip, onDelete = {
                    model.history.remove(trip.id)
                    Toasts.show(t("Trajet supprimé"), action = t("Annuler")) { model.history.add(trip) }
                }, onRepeat = {
                    onRepeat(trip.destination)
                })
            }
        }
    }
}

private fun number(value: Double): String =
    NumberFormat.getNumberInstance(Texts.locale).apply { maximumFractionDigits = if (value < 10) 1 else 0 }.format(value)

private fun dayTitle(day: LocalDate, today: LocalDate): String = when (day) {
    today -> t("Aujourd'hui")
    today.minusDays(1) -> t("Hier")
    else -> DateTimeFormatter.ofPattern("EEEE d MMMM", Texts.locale).format(day)
}

@Composable
private fun Fact(title: String, value: String, modifier: Modifier = Modifier) {
    Column(modifier) {
        Text(title, color = Palette.muted, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
        Text(value, color = Palette.text, fontSize = 18.sp, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun TripRow(trip: TripRecord, onDelete: () -> Unit, onRepeat: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(Palette.surface)
                .combinedPressable(onClick = { menu = true }, onLongClick = { menu = true })
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "${LigneFormat.shortName(trip.origin)} → ${LigneFormat.shortName(trip.destination)}",
                    color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(LigneFormat.time(trip.start), color = Palette.muted, fontSize = 13.sp)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (line in trip.lines.distinctBy { it.id ?: it.code }.take(5)) LineBadge(line, 22.dp)
                Text(
                    LigneFormat.duration(trip.duration) + (trip.arrivalDelay?.takeIf { it >= 60 }?.let { " · " + t("Retard de %lld min", LigneFormat.minutes(it)) } ?: ""),
                    color = if ((trip.arrivalDelay ?: 0.0) >= 300) Palette.warning else Palette.muted, fontSize = 13.sp,
                    modifier = Modifier.padding(start = 4.dp),
                )
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(t("Refaire ce trajet")) }, onClick = { menu = false; onRepeat() })
            if (trip.source != TripRecord.Source.navigo) {
                DropdownMenuItem(text = { Text(t("Supprimer")) }, onClick = { menu = false; onDelete() })
            }
        }
    }
}
