package com.anthoff.ligne.guidance

import android.content.Context
import android.content.Intent
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import android.provider.ContactsContract.CommonDataKinds.Phone
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.OutlinedTextField
import kotlinx.coroutines.*
import kotlinx.serialization.json.*

/** La clé de modification n'est conservée qu'en mémoire et n'entre jamais dans le texte partagé. */
class TripSharing(private val model: AppModel, private val session: GuidanceSession) {
    private val base = model.config.proxyURL
    private var edit: Pair<String, String>? = null
    private var job: Job? = null
    private var closed = false
    var link by mutableStateOf<String?>(null)
        private set
    var creating by mutableStateOf(false)
        private set
    var stale by mutableStateOf(false)
        private set

    val sender get() = model.preferences.sender.ifBlank { null }
    // Contacts éphémères. Le système demande de valider chaque SMS.
    val followers = mutableStateListOf<String>()
    var pending by mutableStateOf<FollowUpdate?>(null)
        private set
    private var reference: Date? = null
    private var reached = false
    private var lastProposal = Date.distantPast

    fun follow(number: String) {
        val normalized = android.telephony.PhoneNumberUtils.normalizeNumber(number)
        if (!normalized.matches(Regex("[+]?[0-9]{5,15}")) || normalized in followers) return
        followers += normalized
        pending = FollowUpdate.Started
    }

    fun acknowledge() {
        reference = session.journey.arrival
        reached = session.hasArrived
        lastProposal = Date.now()
        pending = null
    }

    fun check(rerouted: Boolean = false) {
        if (followers.isEmpty()) return
        if (session.hasArrived && !reached) {
            pending = FollowUpdate.Arrived
        } else if (pending == null && Date.now() - lastProposal >= 300) {
            pending = if (rerouted) FollowUpdate.Rerouted else FollowPolicy.due(reference, session.journey.arrival, session.hasArrived, reached)
        }
    }

    private fun snapshot(full: Boolean): String {
        val state = when {
            session.hasArrived -> TripShareSnapshot.Status.arrived
            closed -> TripShareSnapshot.Status.stopped
            else -> TripShareSnapshot.Status.active
        }
        val value = TripShareSnapshot.make(session.journey, session.progress, session.now, state,
            session.journey.arrival - session.plannedArrival, sender, session.notice, false, full)
        return Http.json.encodeToString(TripShareSnapshot.serializer(), value)
    }

    fun create() {
        if (creating || edit != null || closed || base == null || model.isDemo) return
        creating = true
        model.scope.launch {
            try {
                val url = Net.url(base, "share") ?: error("Configuration")
                val (status, data) = Net.send(url, "POST", snapshot(true), model.config.proxyToken)
                check(status == 201)
                val response = Http.json.parseToJsonElement(data).jsonObject
                val id = response.getValue("id").jsonPrimitive.content
                require(id.matches(Regex("[a-zA-Z0-9_-]+")))
                edit = id to response.getValue("editKey").jsonPrimitive.content
                if (closed) {
                    remove()
                    return@launch
                }
                link = "$base/s/$id"
                job = model.scope.launch {
                    var route = session.journey.id
                    while (isActive) {
                        delay(15_000)
                        val current = session.journey.id
                        stale = !update(current != route)
                        if (!stale) route = current
                        if (!stale && session.hasArrived) break
                    }
                }
            } catch (_: Exception) {
                session.notice = t("Partage indisponible. Réessayez plus tard.")
            } finally { creating = false }
        }
    }

    private suspend fun update(full: Boolean): Boolean {
        val (id, key) = edit ?: return false
        val url = Net.url(base ?: return false, "share/$id") ?: return false
        return runCatching { Net.send(url, "PUT", snapshot(full), headers = mapOf("X-Share-Key" to key)).first in 200..299 }.getOrDefault(false)
    }

    fun remove() {
        val (id, key) = edit ?: return
        val url = Net.url(base ?: return, "share/$id") ?: return
        val activeJob = job
        job = null
        model.scope.launch {
            activeJob?.cancelAndJoin()
            val code = runCatching { Net.send(url, "DELETE", headers = mapOf("X-Share-Key" to key)).first }.getOrNull()
            if (code == 204 || code == 404) {
                edit = null
                link = null
                stale = false
            } else {
                stale = true
                session.notice = t("Envoi interrompu. Le lien n’a pas pu être supprimé. Réessayez.")
            }
        }
    }

    fun close() {
        closed = true
        if (edit == null) return
        val activeJob = job
        model.scope.launch {
            activeJob?.cancelAndJoin()
            if (session.hasArrived) update(false) else remove()
        }
    }
}

@Composable
fun ShareDialog(session: GuidanceSession, dismiss: () -> Unit) {
    val context = LocalContext.current
    val sharing = session.sharing
    fun send(url: String?) {
        val text = ShareText.message(session.journey, url, sharing.sender)
        val intent = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
        runCatching { context.startActivity(Intent.createChooser(intent, null)) }
            .onFailure { session.notice = t("Aucune application de partage disponible.") }
        dismiss()
    }
    var contacts by remember { mutableStateOf(false) }
    if (contacts) {
        Contacts(session, dismiss)
        return
    }
    AlertDialog(onDismissRequest = dismiss, title = { Text(t("Partager le trajet")) },
        text = {
            androidx.compose.foundation.layout.Column {
                Text(t("Le résumé contient la destination et l’heure d’arrivée."))
                if (!session.isDemo) {
                    Text(t("Toute personne disposant du lien peut suivre la position et les étapes du trajet."))
                    TextButton(onClick = { contacts = true }) { Text(t("Prévenir mes proches par SMS")) }
                    if (sharing.link != null) {
                        TextButton(onClick = {
                            val clip = android.content.ClipData.newPlainText(t("Suivi du trajet"), sharing.link)
                            if (android.os.Build.VERSION.SDK_INT >= 33) clip.description.extras = android.os.PersistableBundle().apply {
                                putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true)
                            }
                            context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(clip)
                            Toasts.show(t("Lien copié"))
                        }) { Text(t("Copier le lien")) }
                        TextButton(onClick = { sharing.remove(); dismiss() }) { Text(t("Supprimer le lien")) }
                    }
                }
                TextButton(onClick = { send(null) }) { Text(t("Envoyer le résumé seul")) }
            }
        }, confirmButton = {
            if (!session.isDemo) TextButton(onClick = {
                sharing.link?.let { send(it) } ?: sharing.create()
            }, enabled = !sharing.creating) {
                Text(t(if (sharing.creating) "Création…" else if (sharing.link == null) "Créer le lien en direct" else "Envoyer le lien"))
            }
        }, dismissButton = { TextButton(onClick = dismiss) { Text(t("Fermer")) } })
}

@Composable
private fun Contacts(session: GuidanceSession, dismiss: () -> Unit) {
    val context = LocalContext.current
    val sharing = session.sharing
    var number by remember { mutableStateOf("") }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val uri = result.data?.data ?: return@rememberLauncherForActivityResult
        val chosen = runCatching {
            context.contentResolver.query(uri, arrayOf(Phone.NUMBER), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull()
        if (chosen != null) sharing.follow(chosen) else Toasts.show(t("Saisissez le numéro manuellement."))
    }
    DetailPage(t("Prévenir mes proches"), dismiss, secure = true) {
        SmallText(t("Les numéros restent en mémoire pendant ce guidage. Un SMS vous sera proposé au départ, en cas de changement et à l’arrivée. Vous décidez de chaque envoi."))
        ChipButton(t("Choisir un contact"), icon = Icons.Rounded.PersonAdd) {
            runCatching { pick.launch(Intent(Intent.ACTION_PICK).setType(Phone.CONTENT_TYPE)) }
                .onFailure { Toasts.show(t("Saisissez le numéro manuellement.")) }
        }
        OutlinedTextField(number, { number = it.take(24) }, singleLine = true,
            keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = androidx.compose.ui.text.input.KeyboardType.Phone),
            label = { Text(t("Numéro de téléphone")) })
        if (number.isNotBlank()) ChipButton(t("Ajouter"), isOn = false) {
            val size = sharing.followers.size
            sharing.follow(number)
            if (size == sharing.followers.size) Toasts.show(t("Numéro invalide ou déjà ajouté."))
            else number = ""
        }
        sharing.followers.forEach { phone ->
            ChipButton(phone, icon = Icons.Rounded.RemoveCircleOutline, isOn = false) {
                sharing.followers.remove(phone)
                if (sharing.followers.isEmpty()) sharing.acknowledge()
            }
        }
        if (sharing.followers.isNotEmpty()) {
            val text = FollowPolicy.message(sharing.pending ?: FollowUpdate.Started, session.journey, sharing.link, sharing.sender)
            val addresses = sharing.followers.joinToString(";")
            SectionTitle(t("Aperçu du message"))
            SmallText(text)
            ChipButton(t("Préparer le SMS"), icon = Icons.Rounded.Sms) {
                val intent = Intent(Intent.ACTION_SENDTO, android.net.Uri.parse("smsto:" + addresses)).putExtra("sms_body", text)
                runCatching { context.startActivity(intent) }
                    .onSuccess { sharing.acknowledge(); dismiss() }
                    .onFailure { Toasts.show(t("Aucune application de messagerie disponible.")) }
            }
        }
    }
}
