package com.anthoff.ligne.settings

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

import android.Manifest
import android.content.Intent
import androidx.core.net.toUri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import com.anthoff.ligne.BuildConfig

@Composable
fun TravelSettings(model: AppModel) {
    var recordings by remember { mutableStateOf(false) }
    var safety by remember { mutableStateOf(false) }
    var licenses by remember { mutableStateOf(false) }
    var sender by remember { mutableStateOf(false) }
    val prefs = model.preferences
    fun alerts(enabled: Boolean) {
        if (!com.anthoff.ligne.account.AccountAlertsJob.configure(model, enabled)) {
            Toasts.show(t("Vérifiez les autorisations de notification de l’application."))
        }
    }
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (allowed) alerts(true) else Toasts.show(t("Notifications désactivées."))
    }
    val calendar = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        model.calendarEnabled = allowed
        model.store.setBool("agenda.actif", allowed)
        if (!allowed) Toasts.show(t("Accès au calendrier refusé."))
    }
    SettingsGroup(t("Alertes et rendez-vous"),
        footer = t("Le calendrier est facultatif. Seul le lieu du prochain rendez-vous est recherché pour calculer l’itinéraire. Les alertes du compte sont actualisées à l’ouverture.")) {
        SwitchRow(t("Rendez-vous du Calendrier"), model.calendarEnabled) { enabled ->
            if (enabled) calendar.launch(Manifest.permission.READ_CALENDAR)
            else {
                model.calendarEnabled = false
                model.store.setBool("agenda.actif", false)
            }
        }
        if (model.account.connected) {
            SwitchRow(t("Vérifier mes alertes en arrière-plan"), model.alertPolling) { enabled ->
                if (enabled && android.os.Build.VERSION.SDK_INT >= 33 &&
                    !com.anthoff.ligne.guidance.GuidanceNotifications.canPost(model.app))
                    notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                else alerts(enabled)
            }
            SmallText(t("Vérification environ toutes les 15 minutes avec une connexion, selon la batterie. Les alertes peuvent arriver en retard."))
            SettingRow(t("Mes alertes"), onClick = { model.showAlerts = true })
            for ((key, title) in listOf("alerts" to "Perturbations sur mes trajets habituels",
                "departureReminder" to "Rappel avant mon départ habituel", "weekendWorks" to "Travaux du week-end (le jeudi soir)",
                "strikes" to "Grèves (la veille au soir)")) {
                SwitchRow(t(title), prefs.flag(key, key != "departureReminder")) { prefs.set(key, it) }
            }
        } else SettingRow(t("Alertes de mes lignes"), t("Jumeler avec un iPhone"), onClick = { model.showProfile = true })
    }
    UsageSettings(model)
    SettingsGroup(t("Sécurité et partage"),
        footer = t("Le partage de la rame envoie des points GPS de la section confirmée au serveur, avec un identifiant aléatoire renouvelé à chaque montée. Il est désactivé par défaut.")) {
        SettingRow(t("Alerte 3117 et SMS au 31177"), onClick = { safety = true })
        Divider()
        SettingRow(t("Nom pour le partage"), prefs.sender.ifBlank { t("Sans nom") }, onClick = { sender = true })
        SwitchRow(t("Partager la position de ma rame"), model.shareRide) {
            model.shareRide = it
            model.store.setBool("partage.rame", it)
        }
        SwitchRow(t("Vibrations"), model.haptics) {
            model.haptics = it
            model.store.setBool("vibrations", it)
        }
    }
    SettingsGroup(t("Découvrir l’application")) {
        SettingRow(t("Revoir la présentation"), onClick = { model.introduction = true })
        if (BuildConfig.PASS_PREVIEW) SettingRow(t("Enregistrements de diagnostic"), onClick = { recordings = true })
        SettingRow(t("Nouveautés"), onClick = { model.news = true })
        SettingRow(t("Licences"), onClick = { licenses = true })
        if (model.guidance != null) SettingRow(t("Arrêter le trajet en cours"), onClick = { model.stopGuidance(true) })
        if (BuildConfig.PASS_PREVIEW && model.config.hasLiveData) {
            SwitchRow(t("Forcer le mode démo"), model.isDemo) {
                if (model.guidance == null) model.toggleDemo(it)
                else Toasts.show(t("Arrête le guidage avant de changer de mode."))
            }
        }
    }
    if (recordings) com.anthoff.ligne.guidance.ArchivePage(model) { recordings = false }
    if (safety) SafetyPage(model) { safety = false }
    if (sender) {
        var name by remember { mutableStateOf(prefs.sender) }
        AlertDialog(onDismissRequest = { sender = false }, title = { Text(t("Nom pour le partage")) },
            text = { OutlinedTextField(name, { name = it.take(50) }, singleLine = true,
                label = { Text(t("Prénom ou pseudonyme")) }) },
            dismissButton = { TextButton({ sender = false }) { Text(t("Annuler")) } },
            confirmButton = { TextButton({ prefs.set("senderName", name.trim()); sender = false }) { Text(t("Enregistrer")) } })
    }
    if (licenses) DetailPage(t("Licences"), { licenses = false }) {
        val context = LocalContext.current
        listOf("Île-de-France Mobilités · PRIM" to "https://prim.iledefrance-mobilites.fr/",
            "Vélib’ Métropole · GBFS" to "https://www.velib-metropole.fr/donnees-open-data-gbfs-du-service-velib-metropole",
            "Heroicons · MIT" to "https://github.com/tailwindlabs/heroicons/blob/master/LICENSE",
            "Mapbox" to "https://www.mapbox.com/about/maps/",
            "OpenStreetMap" to "https://www.openstreetmap.org/copyright",
            "AndroidX · Apache 2.0" to "https://www.apache.org/licenses/LICENSE-2.0").forEach { (name, url) ->
            SettingRow(name, onClick = { context.openLink(url) })
        }
    }
}

@Composable
fun SafetyPage(model: AppModel, close: () -> Unit) {
    val context = LocalContext.current
    val progress = model.guidance?.progress
    val text = SafetyAlert.message(progress?.leg, progress?.nextStop)
    DetailPage(t("Alerte sécurité"), close) {
        SmallText(t("En cas de danger dans les transports, ouvre le téléphone ou prépare un SMS. Tu confirmes toi-même l’appel ou l’envoi."))
        PrimaryButton(t("Appeler le 3117"), icon = Icons.Rounded.Phone) {
            context.openExternal(Intent(Intent.ACTION_DIAL, SafetyAlert.phoneURI(SafetyAlert.callNumber).toUri()))
        }
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Message à compléter"))
            SmallText(text, Modifier.padding(vertical = 12.dp))
            PrimaryButton(t("SMS au 31177"), icon = Icons.Rounded.Sms) {
                context.openExternal(Intent(Intent.ACTION_SENDTO, ("smsto:" + SafetyAlert.smsNumber).toUri()).putExtra("sms_body", text))
            }
        }
        Eyebrow(t("Numéros d’urgence"))
        for ((number, label) in listOf("112" to "Urgences", "17" to "Police", "15" to "SAMU", "18" to "Pompiers")) {
            SettingRow(t(label), number, onClick = {
                context.openExternal(Intent(Intent.ACTION_DIAL, SafetyAlert.phoneURI(number).toUri()))
            })
        }
    }
}

@Composable
fun Introduction(model: AppModel) {
    val news = model.news
    fun finish() {
        model.store.setBool("accueil.vu", true)
        model.introduction = false
        model.news = false
    }
    DetailPage(if (news) t("Nouveautés") else t("Bienvenue dans Mon Réseau IDF"), ::finish) {
        Text(if (news) t("Sur Android") else t("De ton départ à ta descente"), color = Palette.live, style = Fonts.display(30.sp))
        val features = if (news) listOf(
            "Mes trajets" to "Choisis le mois, ajuste la descente et exporte ton relevé en PDF.",
            "Carte" to "Suis un véhicule et retrouve sa progression dans les notifications.",
            "Guidage" to "Corrige ta station, vérifie le quai et choisis un autre trajet en cas de perturbation.",
            "Profil" to "Retrouve tes lieux et tes habitudes en jumelant ton iPhone."
        ) else listOf(
            "Prépare ton trajet" to "Choisis une adresse, un arrêt ou un point sur la carte. Tu peux demander une arrivée avant une heure précise.",
            "Sur le quai" to "Vérifie la direction et la voie. Pendant le trajet, touche le prochain arrêt pour voir les suivants.",
            "Tes données" to "La position aide au guidage. Sans compte, tes trajets restent sur ce téléphone. Le calendrier et le partage sont facultatifs."
        )
        for ((title, text) in features) Card(Modifier.fillMaxWidth()) {
            Text(t(title), fontWeight = FontWeight.Bold, color = Palette.text)
            SmallText(t(text), Modifier.padding(top = 6.dp))
        }
        PrimaryButton(t("Continuer")) { finish() }
    }
}
