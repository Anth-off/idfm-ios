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
        if (!session.isDemo && !session.hasArrived) {
            SectionTitle(t("Enregistrement technique"))
            SmallText(t("Les positions GPS, arrêts, horaires et mesures des capteurs restent dans ce profil sur le téléphone. L’envoi et l’export sont facultatifs."))
            if (!recording.active) {
                ChipButton(t("Commencer l’enregistrement"), icon = Icons.Rounded.FiberManualRecord) {
                    recording.begin(session.journey)
                }
            } else {
                ChipButton(t("Arrêter et conserver"), icon = Icons.Rounded.Stop) { recording.finish() }
                SmallText(t("Ajoutez des repères sans modifier le guidage."))
                for ((code, name) in listOf("montee" to "Montée", "depart" to "Départ", "arret-voie" to "Arrêt en pleine voie",
                    "repart-voie" to "Redémarrage", "descente" to "Descente", "erreur" to "Erreur du guidage")) {
                    ChipButton(t(name), isOn = false) { recording.label(code); Toasts.show(t("Repère ajouté")) }
                }
                session.progress.leg?.stops?.takeIf { it.isNotEmpty() }?.let { stations ->
                    SectionTitle(t("Arrêt observé"))
                    for (station in stations) ChipButton(station.name, isOn = false) {
                        recording.label("gare", station)
                        Toasts.show(t("Repère ajouté"))
                    }
                }
            }
        }
        if (model.archive.failure) SmallText(t("Une partie de l’enregistrement n’a pas pu être sauvegardée."))
        ChipButton(t("Mes enregistrements"), isOn = false) { library = true }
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
    DetailPage(t("Enregistrements de diagnostic"), close, secure = true) {
        SmallText(t("Lancez un enregistrement pendant le guidage depuis Diagnostic. Les fichiers contiennent des données de localisation privées."))
        if (model.account.connected) ChipButton(t("Fichiers sur le serveur"), isOn = false) { remote = true }
        if (current != null) SmallText(t("Enregistrement en cours"))
        if (files?.isEmpty() == true) SmallText(t("Aucun enregistrement local terminé"))
        if (message.isNotEmpty()) SmallText(message)
        files?.forEach { file ->
            Card {
                val format = DateTimeFormatter.ofPattern("dd/MM/yyyy · HH:mm")
                SectionTitle(format.format(file.date.instant.atZone(PARIS)))
                SmallText(android.text.format.Formatter.formatFileSize(context, file.size))
                if (!busy) ScrollingChips {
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
