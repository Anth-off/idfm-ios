package com.anthoff.ligne.history

import android.content.Context
import android.content.ComponentName
import android.content.Intent
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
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
    val context = LocalContext.current
    var access by remember { mutableStateOf(false) }
    var optIn by remember(model) { mutableStateOf(model.store.bool(NAVIGO_OPT_IN)) }
    LifecycleResumeEffect(Unit) {
        access = NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)
        onPauseOrDispose { }
    }
    fun openPermission() {
        val generic = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        val intent = if (android.os.Build.VERSION.SDK_INT >= 30) {
            Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                ComponentName(context, NavigoListener::class.java).flattenToString())
        } else generic
        if (runCatching { context.startActivity(intent) }.isFailure) runCatching { context.startActivity(generic) }
    }
    var station by remember { mutableStateOf("") }
    var isExit by remember { mutableStateOf(false) }
    var bus by remember { mutableStateOf(false) }
    DetailPage(t("Validation Navigo"), close, secure = true) {
        SettingsGroup(t("Détection sur ce téléphone")) {
            SwitchRow(t("Confirmations Navigo"), optIn) {
                optIn = it
                model.store.setBool(NAVIGO_OPT_IN, it)
                if (it && !access) openPermission()
            }
            if (optIn || access) SettingRow(t(if (access) "Gérer l’accès aux notifications" else "Autoriser dans Android"),
                onClick = ::openPermission)
        }
        SmallText(t("Android donne accès aux notifications. Seules les confirmations explicites de validation des applis de transport et de Google Wallet sont recherchées sur ce téléphone. Le texte n’est ni conservé ni transmis."))
        SmallText(t("L’heure et le trajet sont enregistrés et synchronisés si votre compte est jumelé. La position reste sur ce téléphone."))
        if (optIn && !access) SmallText(t("Détection en pause. L’autorisation Android est nécessaire."))
        if (optIn && model.isDemo) SmallText(t("La détection est désactivée en démo."))
        GroupTitle(t("Noter un passage"))
        SmallText(t("Carte physique ou téléphone sans confirmation ? Indiquez ici un passage déjà validé. Cette saisie ne valide aucun titre de transport."))
        OutlinedTextField(station, { station = it.take(100) }, label = { Text(t("Gare ou arrêt")) }, singleLine = true,
            modifier = Modifier.fillMaxWidth())
        SettingsGroup {
            SwitchRow(t("Passage en sortie"), isExit) { isExit = it }
            if (!isExit) SwitchRow(t("Bus ou tram"), bus) { bus = it }
        }
        PrimaryButton(t("Enregistrer")) {
            val kind = when {
                isExit -> NavigoSignals.Kind.exit
                bus -> NavigoSignals.Kind.surface
                else -> NavigoSignals.Kind.gate
            }
            val entry = model.notePassage(kind, station = station)
            if (entry == null) {
                close()
                Toasts.show(t("Passage déjà enregistré"))
                return@PrimaryButton
            }
            close()
            Toasts.show(t("Validation enregistrée"), action = t("Annuler")) { model.account.saveValidation(entry, true) }
        }
        if (model.account.validations.isNotEmpty()) GroupTitle(t("Derniers passages"))
        model.account.validations.sortedByDescending { it.date }.take(30).forEach { entry ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                val stamp = entry.date.instant.atZone(PARIS).format(DateTimeFormatter.ofPattern("dd/MM HH:mm"))
                SmallText(stamp + " · " + (entry.station ?: if (entry.looksLikeBus) t("Bus ou tram") else "Navigo") + if (entry.isExit == true) " · " + t("Sortie") else "", Modifier.weight(1f))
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
        SmallText(LigneFormat.time(trip.start) + (if (trip.duration >= 60) " · " + LigneFormat.duration(trip.duration) else "") +
            (trip.distance?.let { " · " + number(it / 1000) + " km" } ?: ""))
        if (trip.source == TripRecord.Source.guidance) Card(Modifier.fillMaxWidth()) {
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
