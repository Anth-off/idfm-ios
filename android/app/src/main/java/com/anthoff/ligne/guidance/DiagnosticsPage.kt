package com.anthoff.ligne.guidance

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
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import kotlinx.coroutines.launch
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import java.time.format.DateTimeFormatter
import kotlinx.serialization.json.*

@Composable
internal fun DiagnosticsPage(model: AppModel, session: GuidanceSession, close: () -> Unit) {
    val recording = session.diagnostics
    var setup by remember { mutableStateOf(false) }
    var library by remember { mutableStateOf(false) }
    DetailPage(t("Diagnostic du trajet"), close, secure = true) {
        Card {
            val fix = model.location.fix?.takeUnless { session.isDemo }
            SectionTitle(t("GPS et capteurs"))
            SmallText(when {
                session.isDemo -> t("Trajet simulé")
                fix == null -> t("En attente du GPS")
                else -> "GPS ± ${fix.accuracy.toInt()} m · ${(session.now - fix.at).toInt().coerceAtLeast(0)} s" +
                    (fix.speed?.let { " · ${(it * 3.6).toInt().coerceAtLeast(0)} km/h" } ?: "")
            })
            SmallText(t(when (session.motion) {
                TrainMotionPhase.moving -> "Mouvement détecté"
                TrainMotionPhase.stopped -> "Immobilité détectée"
                else -> "Mouvement indéterminé"
            }))
            if (session.gpsSaving) SmallText(t("Tunnel · GPS en veille intermittente"))
            if (session.isConfirmed) SmallText(t("Montée confirmée"))
            session.progress.nextStop?.let { SmallText(t("Prochain arrêt") + " · " + it.name) }
        }
        if (BuildConfig.PASS_PREVIEW && !session.hasArrived) {
            SectionTitle(t("Enregistrement technique"))
            if (!recording.active) {
                ChipButton(t("Commencer l’enregistrement"), icon = Icons.Rounded.FiberManualRecord) { setup = true }
            } else {
                SmallText(t("Les repères se trouvent sous la carte du guidage."))
                PrimaryButton(t("Retour au guidage"), onClick = close)
            }
        }
        if (model.archive.failure) SmallText(t("Une partie de l’enregistrement n’a pas pu être sauvegardée."))
        ChipButton(t("Mes enregistrements"), isOn = false) { library = true }
    }
    if (setup) RecordingSetupSheet(model, session, false, { setup = false }) {
        setup = false
        close()
    }
    if (library) ArchivePage(model) { library = false }
}

@Composable
internal fun ArchivePage(model: AppModel, close: () -> Unit) {
    val archive = model.archive
    val current = model.guidance?.diagnostics?.id
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var files by remember { mutableStateOf<List<RideArchive.Saved>?>(null) }
    var selected by remember { mutableStateOf<RideArchive.Saved?>(null) }
    var remote by remember { mutableStateOf(false) }
    var action by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    LaunchedEffect(archive.revision, current) { files = archive.list().filter { it.id != current } }
    fun perform(result: String, work: suspend () -> Unit) {
        busy = true
        message = t("En cours…")
        scope.launch {
            message = runCatching { work() }.fold({ t(result) }, { t("Opération interrompue. Réessayez.") })
            busy = false
        }
    }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
        val item = selected
        if (uri != null && item != null) perform("Archive exportée") { archive.export(item, context, uri) }
    }
    DetailPage(t("Enregistrements de trajets"), close, secure = true) {
        SmallText(t("Pendant le guidage, touchez le bouton rouge au-dessus du panneau du bas. Les fichiers contiennent des données de localisation privées."))
        if (model.account.connected) ChipButton(t("Fichiers sur le serveur"), isOn = false) { remote = true }
        if (current != null) SmallText(t("Enregistrement en cours"))
        if (archive.uploading) SmallText(t("Envoi en cours…"))
        if (archive.deferred) ChipButton(t("Réessayer l’envoi")) { archive.retry(model.account) }
        if (files?.isEmpty() == true) SmallText(t("Aucun enregistrement local terminé"))
        if (message.isNotEmpty()) SmallText(message)
        files?.forEach { file ->
            Card {
                val format = DateTimeFormatter.ofPattern("dd/MM/yyyy · HH:mm")
                var summary by remember(file.id) { mutableStateOf<RideArchive.Summary?>(null) }
                var details by remember(file.id) { mutableStateOf(false) }
                LaunchedEffect(file.id, file.size) { summary = runCatching { archive.summary(file) }.getOrNull() }
                val report = summary
                SectionTitle(report?.title?.takeIf { it.isNotBlank() } ?: t("Trajet"))
                SmallText(format.format((report?.date ?: file.date).instant.atZone(PARIS)) + " · " +
                    android.text.format.Formatter.formatFileSize(context, file.size))
                if (report != null) {
                    SmallText(elapsedLabel(report.duration) + " · " + t(if (report.labels.size == 1) "%lld repère" else "%lld repères", report.labels.size))
                    SmallText(report.reason ?: t("Enregistrement interrompu"))
                    ChipButton(t(if (details) "Masquer les repères" else "Voir les repères"), isOn = details) { details = !details }
                    if (details) for ((at, label) in report.labels) SmallText(elapsedLabel(at) + " · " + label)
                }
                SmallText(when {
                    file.sent >= file.parts.size -> t("Envoyé")
                    file.automatic -> t("En attente d’envoi")
                    else -> t("Sur ce téléphone")
                })
                if (!busy && !archive.uploading) ScrollingChips {
                    if (model.account.connected) ChipButton(t("Envoyer")) { selected = file; action = "envoyer" }
                    ChipButton(t("Exporter"), isOn = false) { selected = file; export.launch("diagnostic-prive.zip") }
                    ChipButton(t("Supprimer"), isOn = false) { selected = file; action = "supprimer" }
                }
            }
        }
    }
    if (remote) OnlineArchive(model) { remote = false }
    selected?.takeIf { action.isNotEmpty() }?.let { file ->
        val send = action == "envoyer"
        AlertDialog(onDismissRequest = { action = "" },
            title = { Text(t(if (send) "Envoyer ce trajet ?" else "Supprimer le fichier local ?")) },
            text = { Text(t(if (send) "Ce trajet détaillé sera accessible à l’équipe de diagnostic sur le serveur de Mon Réseau IDF, associé à votre compte."
                else "Cette action est irréversible. Toute copie déjà envoyée ou exportée restera disponible.")) },
            dismissButton = { TextButton({ action = "" }) { Text(t("Annuler")) } },
            confirmButton = { TextButton({
                action = ""
                if (send) perform("Enregistrement envoyé") { archive.send(file, model.account) }
                else perform("Fichier supprimé") { archive.clear(file); files = archive.list().filter { it.id != current } }
            }) { Text(t(if (send) "Envoyer" else "Supprimer")) } })
    }
}

@Composable
private fun OnlineArchive(model: AppModel, close: () -> Unit) {
    var files by remember { mutableStateOf<List<JsonObject>?>(null) }
    var selected by remember { mutableStateOf<String?>(null) }
    var refresh by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(refresh) {
        error = false
        files = runCatching { model.account.recordings() }.onFailure { error = true }.getOrNull()
    }
    DetailPage(t("Fichiers sur le serveur"), close, secure = true) {
        SmallText(t("Tous les enregistrements envoyés avec ce compte, iPhone compris. L’heure correspond au dernier envoi."))
        if (error) ChipButton(t("Réessayer")) { refresh++ }
        else if (files == null) SmallText(t("Chargement…"))
        else if (files?.isEmpty() == true) SmallText(t("Aucun fichier"))
        files?.forEach { file ->
            val id = file["id"]?.jsonPrimitive?.contentOrNull ?: return@forEach
            val date = file["updatedAt"]?.jsonPrimitive?.longOrNull ?: return@forEach
            val size = file["bytes"]?.jsonPrimitive?.longOrNull ?: return@forEach
            Card {
                SectionTitle(DateTimeFormatter.ofPattern("dd/MM/yyyy · HH:mm").format(Date.ofMillis(date).instant.atZone(PARIS)))
                SmallText(android.text.format.Formatter.formatFileSize(model.app, size))
                ChipButton(t("Supprimer du serveur"), isOn = false) { selected = id }
            }
        }
    }
    selected?.let { id ->
        AlertDialog(onDismissRequest = { selected = null },
            title = { Text(t("Supprimer du serveur ?")) },
            text = { Text(t("Cette action est irréversible. Les fichiers conservés sur les téléphones seront préservés.")) },
            dismissButton = { TextButton({ selected = null }) { Text(t("Annuler")) } },
            confirmButton = { TextButton({
                selected = null
                scope.launch {
                    runCatching { model.account.recordings(id) }
                        .onSuccess { refresh++ }
                        .onFailure { Toasts.show(t("Suppression impossible")) }
                }
            }) { Text(t("Supprimer")) } })
    }
}
