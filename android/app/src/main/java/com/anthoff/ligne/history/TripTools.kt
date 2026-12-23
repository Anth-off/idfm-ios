package com.anthoff.ligne.history

import android.content.Context
import android.graphics.Color
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal fun euros(amount: Double) = String.format(Locale.FRANCE, "%.2f €", amount)

@Composable
internal fun ValidationPage(model: AppModel, close: () -> Unit) {
    var station by remember { mutableStateOf("") }
    var isExit by remember { mutableStateOf(false) }
    var bus by remember { mutableStateOf(false) }
    DetailPage(t("Validation Navigo"), close, secure = true) {
        SmallText(t("Note ton passage dans l’historique à l’heure actuelle. Cette saisie ne valide aucun titre de transport."))
        OutlinedTextField(station, { station = it.take(100) }, label = { Text(t("Gare ou arrêt")) }, singleLine = true,
            modifier = Modifier.fillMaxWidth())
        SettingsGroup {
            SwitchRow(t("Passage en sortie"), isExit) { isExit = it }
            if (!isExit) SwitchRow(t("Bus ou tram"), bus) { bus = it }
        }
        PrimaryButton(t("Enregistrer"), enabled = station.isNotBlank()) {
            val label = station.trim()
            val entry = NavigoValidation(date = Date.now(), station = label, isExit = isExit,
                merchant = if (bus && !isExit) "Bus" else null)
            model.account.saveValidation(entry)
            close()
            Toasts.show(t("Validation enregistrée"), action = t("Annuler")) { model.account.saveValidation(entry, true) }
        }
        model.account.validations.sortedByDescending { it.date }.take(30).forEach { entry ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                val stamp = entry.date.instant.atZone(PARIS).format(DateTimeFormatter.ofPattern("dd/MM HH:mm"))
                SmallText(stamp + " · " + (entry.station ?: "Navigo") + if (entry.isExit == true) " · " + t("Sortie") else "", Modifier.weight(1f))
                CircleButton(Icons.Rounded.Delete, t("Supprimer"), size = 40.dp) {
                    model.account.saveValidation(entry, true)
                    close()
                    Toasts.show(t("Validation supprimée"), action = t("Annuler")) { model.account.saveValidation(entry) }
                }
            }
        }
    }
}

@Composable
internal fun TripTools(model: AppModel, trip: TripRecord, trips: List<TripRecord>, close: () -> Unit) {
    val context = LocalContext.current
    val summary = DelayCertificate.summary(trip)
    val validation = if (trip.source == TripRecord.Source.navigo) model.account.validations.find { it.date == trip.start } else null
    var name by remember { mutableStateOf(trip.destination) }
    fun setExit(value: String, stop: Int? = null) {
        if (validation != null) model.account.saveValidation(validation.copy(exit = value.trim().ifBlank { null }))
        else if (trip.source == TripRecord.Source.guidance) model.history.replace(
            if (stop != null) trip.alighting(stop) else trip.alighting(value))
        close()
        Toasts.show(t("Descente mise à jour"), action = t("Annuler")) {
            if (validation != null) model.account.saveValidation(validation) else model.history.replace(trip)
        }
    }
    DetailPage(t("Détails du trajet"), close, secure = true) {
        Text(trip.origin + " → " + trip.destination.ifBlank { "…" }, style = Fonts.display(25.sp))
        SmallText(LigneFormat.time(trip.start) + " · " + LigneFormat.duration(trip.duration) +
            (trip.distance?.let { " · " + number(it / 1000) + " km" } ?: ""))
        Card(Modifier.fillMaxWidth()) {
            SectionTitle(t("Justificatif de retard"))
            SmallText(summary)
            SmallText(t("Seul le transporteur peut délivrer le justificatif officiel."))
            ScrollingChips {
                ChipButton(t("Partager"), icon = Icons.Rounded.Share) { context.shareText(summary) }
                trip.lines.map(DelayCertificate::operatorOf).distinct().ifEmpty { listOf(DelayCertificate.Operator.other) }.forEach { company ->
                    ChipButton(company.title, isOn = false) { context.openLink(company.url) }
                }
            }
        }
        SectionTitle(t("Où es-tu descendu ?"))
        trip.likelyExit(trips)?.let { (suggestion, _) ->
            ChipButton(suggestion, icon = Icons.Rounded.Place) { setExit(suggestion) }
        }
        trip.stops.orEmpty().forEachIndexed { index, stop ->
            Card(Modifier.fillMaxWidth().pressable { setExit(stop.name, index) }, padding = 12.dp, radius = 16.dp) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Icon(if (trip.alightedAt == index) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked,
                        null, tint = if (trip.alightedAt == index) Palette.live else Palette.faint, modifier = Modifier.size(19.dp))
                    Text(stop.name, color = Palette.text, modifier = Modifier.weight(1f))
                    stop.arrival?.let { SmallText(LigneFormat.time(it)) }
                }
            }
        }
        OutlinedTextField(name, { name = it.take(100) }, label = { Text(t("Gare ou arrêt")) }, singleLine = true, modifier = Modifier.fillMaxWidth())
        PrimaryButton(t("Confirmer la descente"), enabled = name.isNotBlank()) { setExit(name) }
        if (validation?.exit != null) ChipButton(t("Oublier la descente"), isOn = false) { setExit("") }
    }
}

/** Écrit directement dans le document choisi, sans copie publique dans un répertoire partagé. */
internal suspend fun saveStatement(context: Context, uri: Uri, month: YearMonth, trips: List<TripRecord>,
                                   pass: TransportPass, reduced: Boolean): Boolean = withContext(Dispatchers.IO) {
    runCatching {
        val summary = Expenses.month(Date.of(month.atDay(1).atStartOfDay(PARIS).toInstant()), trips, pass, reduced)
        val prices = Expenses.prices(trips, pass, reduced)
        val rows = trips.sortedBy { it.start }.chunked(25)
        val date = DateTimeFormatter.ofPattern("dd/MM HH:mm")
        val document = PdfDocument()
        try {
            rows.forEachIndexed { index, batch ->
                val page = document.startPage(PdfDocument.PageInfo.Builder(595, 842, index + 1).create())
                val canvas = page.canvas
                val ink = Paint(Paint.ANTI_ALIAS_FLAG)
                fun draw(value: String, x: Int, y: Int, width: Int, size: Float = 11f, bold: Boolean = false) {
                    ink.textSize = size
                    ink.isFakeBoldText = bold
                    ink.color = Color.rgb(19, 40, 66)
                    val s = value.replace('\n', ' ')
                    val text = if (ink.measureText(s) <= width) s else s.take(ink.breakText(s, true, width - 14f, null)) + "…"
                    canvas.drawText(text, x.toFloat(), y.toFloat(), ink)
                }
                draw("Mon Réseau IDF", 36, 48, 390, 22f, true)
                draw(month.format(DateTimeFormatter.ofPattern("MMMM yyyy", Locale.FRANCE)), 425, 48, 145, 14f)
                draw(pass.title + (if (reduced) " · tarif réduit" else "") + "    /    ${summary.trips} trajets    /    " + euros(summary.spent), 36, 84, 520, 14f, true)
                listOf("Départ", "Origine", "Destination", "Estimation").zip(listOf(36, 131, 310, 483)).forEach { (item, x) -> draw(item, x, 126, 85, 11f, true) }
                batch.forEachIndexed { row, trip ->
                    val y = 154 + row * 25
                    draw(trip.start.instant.atZone(PARIS).format(date), 36, y, 92)
                    draw(trip.origin, 131, y, 169)
                    draw(trip.destination.ifBlank { "—" }, 310, y, 164)
                    draw(prices[trip.id]?.amount?.let(::euros) ?: "Inclus", 483, y, 76)
                }
                draw("Estimation personnelle, sans valeur de facture ni de titre de transport.", 36, 807, 420, 10f)
                draw("${index + 1} / ${rows.size}", 500, 807, 64)
                document.finishPage(page)
            }
            checkNotNull(context.contentResolver.openOutputStream(uri)).use { document.writeTo(it) }
        } finally { document.close() }
    }.isSuccess
}
