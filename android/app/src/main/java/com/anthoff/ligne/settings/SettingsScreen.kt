package com.anthoff.ligne.settings

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.VoiceScript
import com.anthoff.ligne.core.trSpoken
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.pass.hasPass
import com.anthoff.ligne.ui.Divider
import com.anthoff.ligne.ui.GroupTitle
import com.anthoff.ligne.ui.LargeTitle
import com.anthoff.ligne.ui.LocalBottomBar
import com.anthoff.ligne.ui.NavigationRow
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.SettingRow
import com.anthoff.ligne.ui.SettingsGroup
import com.anthoff.ligne.ui.SwitchRow
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.Toasts
import com.anthoff.ligne.ui.t

/** Réglages : la langue (français fun compris), le guidage vocal et sa voix, les itinéraires, les autorisations, l'app. */
@Composable
fun SettingsScreen(model: AppModel) {
    val context = LocalContext.current
    LaunchedEffect(Unit) { model.voice.refresh(); model.voice.checkOnline() }

    fun open(intent: Intent) {
        try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
        }
    }
    val appSettings = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))

    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp)
            .padding(top = 12.dp, bottom = 32.dp + LocalBottomBar.current),
        verticalArrangement = Arrangement.spacedBy(24.dp),
    ) {
        LargeTitle(t("Réglages"), Modifier.padding(top = 16.dp))
        Column {
            GroupTitle(t("Compte"))
            NavigationRow(
                model.account.name ?: t(if (model.account.connected) "Mon profil" else "Jumeler avec un iPhone"),
                t(if (model.account.connected) "Lieux, favoris, trajets et habitudes sauvegardés" else "Retrouvez vos lieux, favoris et trajets partout"),
                Icons.Rounded.AccountCircle, if (model.account.connected) Palette.live else Palette.text,
            ) { model.showProfile = true }
        }
        com.anthoff.ligne.pass.PassEntry(model)
        com.anthoff.ligne.updates.UpdateEntry(model)
        if (BuildConfig.PASS_PREVIEW) SettingsGroup(t("Données")) {
            SettingRow(t("Source")) {
                Text(t(if (model.isDemo) "Démo hors ligne" else if (model.offline) "Hors connexion" else "PRIM · temps réel"),
                    color = if (model.isDemo || model.offline) Palette.warning else Palette.live, fontSize = 14.sp)
            }
            if (model.config.hasLiveData) {
                Divider(Modifier.padding(start = 16.dp))
                SwitchRow(t("Forcer le mode démo"), model.isDemo) {
                    if (model.guidance == null) model.toggleDemo(it)
                    else Toasts.show(t("Arrête le guidage avant de changer de mode."))
                }
            }
        }

        var languages by remember { mutableStateOf(false) }
        SettingsGroup(t("Langue"), footer = t("Le français fun parle comme un vrai Parisien : textes et annonces vocales pleins d'humour, parfois un peu piquants.")) {
            val current = Texts.choices.firstOrNull { it.id == Texts.chosen }?.name ?: t("Langue du téléphone")
            SettingRow(t("Langue de l'app"), current, onClick = { languages = !languages })
            if (languages) {
                Divider(Modifier.padding(start = 16.dp))
                LanguageRow(t("Langue du téléphone"), Texts.chosen.isEmpty()) { languages = false; choose(model, context, "") }
                for (choice in Texts.choices) {
                    Divider(Modifier.padding(start = 16.dp))
                    LanguageRow(choice.name, Texts.chosen == choice.id) {
                        languages = false
                        if (choice.id == com.anthoff.ligne.core.L10n.funIdentifier && !model.hasPass) model.showPass = true
                        else choose(model, context, choice.id)
                    }
                }
            }
        }

        SettingsGroup(
            t("Guidage vocal"),
            footer = if (model.voice.hasNaturalVoice) null
            else t("Pour une voix plus naturelle, installez une voix « haute qualité » dans les réglages Synthèse vocale d'Android."),
        ) {
            SettingRow(t("Annonces vocales"), t("La ligne à prendre, le quai, les arrêts avant la descente, les retards.")) {
                Switch(model.voice.isEnabled, { model.voice.setVoiceEnabled(it) }, colors = switchColors())
            }
            Divider(Modifier.padding(start = 16.dp))
            SettingRow(t("Écouter un exemple"), onClick = { sample(model) }) {
                Icon(Icons.AutoMirrored.Rounded.VolumeUp, null, tint = Palette.text, modifier = Modifier.size(20.dp))
            }
            if (model.voice.onlineReady || model.voice.networkVoice != null) {
                for ((id, title) in listOf("femme" to "Naturelle · féminine", "homme" to "Naturelle · masculine")) {
                    Divider(Modifier.padding(start = 16.dp))
                    SettingRow(t(title), t("En ligne · le texte de l’annonce est envoyé au service vocal"), onClick = {
                        model.voice.chooseNetwork(id)
                        sample(model)
                    }) {
                        if (model.voice.networkVoice == id) Icon(Icons.Rounded.Check, null, tint = Palette.live)
                    }
                }
                Divider(Modifier.padding(start = 16.dp))
                SettingRow(t("Utiliser la voix du téléphone"), onClick = { model.voice.chooseNetwork(null) })
            }
            val voices = model.voice.voices
            val chosen = model.voice.voice
            for (voice in voices.take(8)) {
                Divider(Modifier.padding(start = 16.dp))
                SettingRow(model.voice.describe(voice, withRegion = true), onClick = {
                    model.voice.choose(voice.name)
                    sample(model)
                }) {
                    if (model.voice.networkVoice == null && voice.name == chosen?.name) Icon(Icons.Rounded.Check, null, tint = Palette.live, modifier = Modifier.size(20.dp))
                }
            }
            Divider(Modifier.padding(start = 16.dp))
            SettingRow(t("Voix d'Android"), t("Synthèse vocale : installer d'autres voix"), onClick = { open(Intent("com.android.settings.TTS_SETTINGS")) })
        }

        SettingsGroup(t("Itinéraires")) {
            SettingRow(t("Sans escaliers"), t("Fauteuil roulant, poussette, valise : seuls les itinéraires accessibles sont proposés.")) {
                Switch(model.wheelchair, { model.wheelchair = it }, colors = switchColors())
            }
        }

        TravelSettings(model)
        SettingsGroup(t("Autorisations")) {
            if (Build.VERSION.SDK_INT >= 29 && context.packageManager.hasSystemFeature(PackageManager.FEATURE_SENSOR_STEP_DETECTOR)) {
                val permission = Manifest.permission.ACTIVITY_RECOGNITION
                var granted by remember { mutableStateOf(false) }
                androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
                    granted = ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
                    onPauseOrDispose { }
                }
                val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
                SettingRow(t("Détection de la marche"),
                    if (granted) t("Activée pendant le guidage") else t("Aide à repérer la descente de la rame au prochain trajet."),
                    onClick = { if (granted) open(appSettings) else request.launch(permission) })
                Divider(Modifier.padding(start = 16.dp))
            }
            SettingRow(
                t("Localisation"),
                if (model.location.isAuthorized) (if (model.location.isPrecise) t("Position exacte") else t("Position approximative")) else t("Refusée"),
                onClick = { open(appSettings) },
            )
            Divider(Modifier.padding(start = 16.dp))
            SettingRow(
                t("Notifications"),
                if (GuidanceNotifications.canPost(context)) t("Autorisées") else t("Refusées"),
                onClick = { open(appSettings) },
            )
        }

        SettingsGroup(t("À propos"), footer = t("Données : Île-de-France Mobilités (PRIM). Icônes des onglets : Heroicons (licence MIT).")) {
            SettingRow(t("Version %@", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})"))
            if (!BuildConfig.PASS_PREVIEW) SettingRow(t("Données"), t(if (model.isDemo) "Mode démo" else if (model.offline) "Hors connexion" else "Temps réel"))
        }
    }
}

@Composable
private fun LanguageRow(name: String, selected: Boolean, onClick: () -> Unit) {
    SettingRow(name, onClick = onClick) {
        if (selected) Icon(Icons.Rounded.Check, null, tint = Palette.live, modifier = Modifier.size(20.dp))
    }
}

@Composable
private fun switchColors() = SwitchDefaults.colors(
    checkedThumbColor = androidx.compose.ui.graphics.Color.White,
    checkedTrackColor = Palette.live,
    uncheckedThumbColor = androidx.compose.ui.graphics.Color.White,
    uncheckedTrackColor = Palette.chip,
    uncheckedBorderColor = Palette.stroke,
)

private fun choose(model: AppModel, context: android.content.Context, id: String) {
    Texts.choose(context, id)
    GuidanceNotifications.createChannels(context)
    model.voice.refresh()
}

/** Une phrase du guidage, dans la langue et la voix choisies (une variante au hasard en français fun). */
private fun sample(model: AppModel) {
    val arrival = Date.now() + 25 * 60.0
    val text = trSpoken("C'est parti pour %@. Arrivée prévue à %@.", "Oberkampf", VoiceScript.time(arrival))
    model.voice.say(VoiceScript.spoken(text), interrupt = true, force = true)
}
