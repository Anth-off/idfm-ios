package com.anthoff.ligne.history

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.CarbonFootprint
import com.anthoff.ligne.core.Expenses
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.TripRecord
import com.anthoff.ligne.ui.Card
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.GroupTitle
import com.anthoff.ligne.ui.LargeTitle
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.LocalBottomBar
import com.anthoff.ligne.ui.NavigationRow
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.Toasts
import com.anthoff.ligne.ui.combinedPressable
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import java.text.NumberFormat
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.launch

private val paris: ZoneId = ZoneId.of("Europe/Paris")

/** Mes trajets : ceux faits avec le guidage, jour par jour, et le bilan du mois (kilomètres, CO₂ évité). */
@Composable
fun HistoryScreen(model: AppModel, onRepeat: (String) -> Unit) {
    val trips = model.account.trips.sortedByDescending { it.start }
    val today = LocalDate.now(paris)
    var month by remember { mutableStateOf(YearMonth.from(today)) }
    val monthTrips = trips.filter { YearMonth.from(it.start.instant.atZone(paris)) == month }
    val summary = CarbonFootprint.summary(monthTrips)
    val expenses = remember(monthTrips, model.preferences.values) {
        Expenses.month(monthTrips.firstOrNull()?.start ?: com.anthoff.ligne.core.Date.now(), monthTrips,
            model.preferences.pass, model.preferences.reduced)
    }
    var tickets by remember { mutableStateOf(false) }
    val byDay = monthTrips.groupBy { it.start.instant.atZone(paris).toLocalDate() }
    val prices = Expenses.prices(monthTrips, model.preferences.pass, model.preferences.reduced)
    var selected by remember { mutableStateOf<TripRecord?>(null) }
    var stats by remember { mutableStateOf(false) }
    var validate by remember { mutableStateOf(false) }
    if (tickets) TicketOptions(model, { tickets = false; validate = true }) { tickets = false }
    if (validate) ValidationPage(model) { validate = false }
    val position = rememberLazyListState()
    selected?.let { trip -> TripTools(model, trip, trips) { selected = null } }
    val context = LocalContext.current
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        if (uri != null) model.scope.launch {
            val ok = saveStatement(context, uri, month, monthTrips, model.preferences.pass, model.preferences.reduced)
            Toasts.show(t(if (ok) "Relevé enregistré" else "Impossible d’enregistrer le relevé."))
        }
    }

    if (stats) {
        TravelStatsPage(model) { stats = false }
        return
    }
    LazyColumn(
        state = position,
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 6.dp, bottom = 32.dp + LocalBottomBar.current),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxSize().statusBarsPadding(),
    ) {
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                if (monthTrips.isNotEmpty()) {
                    CircleButton(Icons.Rounded.Description, t("Relevé PDF"), border = true) {
                        export.launch("mes-trajets-$month.pdf")
                    }
                } else Spacer(Modifier.size(44.dp))
                CircleButton(Icons.Rounded.CreditCard, t("Mon titre de transport"), border = true) { tickets = true }
            }
            LargeTitle(t("Mes trajets"), Modifier.padding(top = 12.dp))
        }
        item {
            Row(Modifier.fillMaxWidth().padding(15.dp, 5.dp), verticalAlignment = Alignment.CenterVertically) {
                val earliest = minOf(YearMonth.from(today.minusDays(366)), trips.lastOrNull()?.let {
                    YearMonth.from(it.start.instant.atZone(paris))
                } ?: month)
                if (month > earliest) CircleButton(Icons.Rounded.ChevronLeft, t("Mois précédent"),
                    background = Color.Transparent) { month = month.minusMonths(1) }
                else Spacer(Modifier.size(44.dp))
                Text(month.format(DateTimeFormatter.ofPattern("LLLL yyyy", Texts.locale)).replaceFirstChar { it.titlecase(Texts.locale) },
                    color = Palette.text, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center,
                    fontSize = 17.sp, modifier = Modifier.weight(1f))
                if (month < YearMonth.from(today)) CircleButton(Icons.Rounded.ChevronRight, t("Mois suivant"),
                    background = Color.Transparent) { month = month.plusMonths(1) }
                else Box(Modifier.size(44.dp), contentAlignment = Alignment.Center) {
                    Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(20.dp))
                }
            }
        }
        item { ExpenseCard(model, expenses) { tickets = true } }
        if (trips.isNotEmpty()) item {
            NavigationRow(t("Vos statistiques"), t("Collection de lignes, records, rythme…"), Icons.Rounded.BarChart,
                Palette.live) { stats = true }
        }
        item { com.anthoff.ligne.pass.PassEntry(model) }
        if (monthTrips.isEmpty()) {
            item {
                EmptyState(t("Aucun trajet ce mois-ci"), t("Les trajets faits avec le guidage s'ajoutent ici tout seuls.")) {
                    ChipButton(t("Validation Navigo")) { validate = true }
                }
            }
            return@LazyColumn
        }
        item { FareComparison(model.preferences.pass, expenses) }
        item {
            Column(Modifier.padding(top = 12.dp)) {
                GroupTitle(t("Bilan carbone"))
                Card(Modifier.fillMaxWidth()) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Icon(Icons.Rounded.Eco, null, tint = Palette.live, modifier = Modifier
                            .background(Palette.liveBackground, RoundedCornerShape(12.dp)).padding(8.dp))
                        Column {
                            Text(t("≈ %@ de CO₂ évités", number(summary.avoided) + " kg"), fontSize = 16.sp,
                                color = Palette.text, fontWeight = FontWeight.Bold)
                            Text(number(summary.kilometers) + " " + t("km en transport") + " · " + expenses.trips +
                                " " + t(if (expenses.trips == 1) "trajet" else "trajets"), fontSize = 13.sp, color = Palette.muted)
                        }
                    }
                }
            }
        }
        item { ChipButton(t("Validation Navigo"), icon = Icons.Rounded.Add) { validate = true } }
        for ((day, list) in byDay) {
            item(key = "d-$day") {
                GroupTitle(dayTitle(day, today))
            }
            items(list, key = { it.id }) { trip ->
                TripRow(trip, prices[trip.id]?.amount?.let(::euros) ?: t("Inclus"), onDetail = { selected = trip }, onDelete = {
                    val validation = if (trip.source == TripRecord.Source.navigo)
                        model.account.validations.firstOrNull { it.date == trip.start } else null
                    if (validation != null) model.account.saveValidation(validation, remove = true)
                    else model.history.remove(trip.id)
                    Toasts.show(t("Trajet supprimé"), action = t("Annuler")) {
                        if (validation != null) model.account.saveValidation(validation) else model.history.add(trip)
                    }
                }, onRepeat = {
                    onRepeat(trip.destination)
                })
            }
        }
    }
}

internal fun number(value: Double): String =
    NumberFormat.getNumberInstance(Texts.locale).apply { maximumFractionDigits = if (value < 10) 1 else 0 }.format(value)

private fun dayTitle(day: LocalDate, today: LocalDate): String = when (day) {
    today -> t("Aujourd'hui")
    today.minusDays(1) -> t("Hier")
    else -> DateTimeFormatter.ofPattern("EEEE d MMMM", Texts.locale).format(day)
}

@Composable
private fun TripRow(trip: TripRecord, price: String, onDetail: () -> Unit, onDelete: () -> Unit, onRepeat: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(Palette.surface)
                .combinedPressable(onClick = onDetail, onLongClick = { menu = true })
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    LigneFormat.shortName(trip.origin) + " → " + (trip.destination.takeIf { it.isNotBlank() }?.let { LigneFormat.shortName(it) } ?: t("Préciser la descente")),
                    color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(LigneFormat.time(trip.start), color = Palette.muted, fontSize = 13.sp)
                Icon(Icons.Rounded.MoreHoriz, t("Détails et descente"), tint = Palette.muted,
                    modifier = Modifier.size(32.dp).pressable { menu = true })
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (line in trip.lines.distinctBy { it.id ?: it.code }.take(4)) LineBadge(line, 22.dp)
                Text(price, color = Palette.text, fontSize = 13.sp)
                Text(
                    LigneFormat.duration(trip.duration) + (trip.arrivalDelay?.takeIf { it >= 60 }?.let { " · " + t("Retard de %lld min", LigneFormat.minutes(it)) } ?: ""),
                    color = if ((trip.arrivalDelay ?: 0.0) >= 300) Palette.warning else Palette.muted, fontSize = 13.sp,
                    modifier = Modifier.padding(start = 4.dp),
                )
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(t("Détails et descente")) }, onClick = { menu = false; onDetail() })
            if (trip.destination.isNotBlank()) DropdownMenuItem(text = { Text(t("Refaire ce trajet")) }, onClick = { menu = false; onRepeat() })
            if (trip.source != TripRecord.Source.navigo) {
                DropdownMenuItem(text = { Text(t("Supprimer")) }, onClick = { menu = false; onDelete() })
            }
        }
    }
}
