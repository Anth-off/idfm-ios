package com.anthoff.ligne.settings

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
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
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.VoiceScript
import com.anthoff.ligne.core.trSpoken
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.Divider
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.SettingRow
import com.anthoff.ligne.ui.SettingsGroup
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.t

/** Réglages : la langue (français fun compris), le guidage vocal et sa voix, les itinéraires, les autorisations, l'app. */
@Composable
fun SettingsScreen(model: AppModel) {
    val context = LocalContext.current
    LaunchedEffect(Unit) { model.voice.refresh() }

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
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .padding(horizontal = 20.dp)
            .padding(top = 12.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(24.dp),
    ) {
        Column {
            Eyebrow(t("Mon Réseau IDF"))
            Text(t("Réglages"), style = Fonts.display(40.sp), color = Palette.text)
        }

        SettingsGroup(t("Langue"), footer = t("Le français fun parle comme un vrai Parisien : textes et annonces vocales pleins d'humour, parfois un peu piquants.")) {
            LanguageRow(t("Langue du téléphone"), Texts.chosen.isEmpty()) { choose(model, context, "") }
            for (choice in Texts.choices) {
                Divider()
                LanguageRow(choice.name, Texts.chosen == choice.id) { choose(model, context, choice.id) }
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
            Divider()
            SettingRow(t("Écouter un exemple"), onClick = { sample(model) }) {
                Icon(Icons.AutoMirrored.Rounded.VolumeUp, null, tint = Palette.text, modifier = Modifier.size(20.dp))
            }
            val voices = model.voice.voices
            val chosen = model.voice.voice
            for (voice in voices.take(8)) {
                Divider()
                SettingRow(model.voice.describe(voice, withRegion = true), onClick = {
                    model.voice.choose(voice.name)
                    sample(model)
                }) {
                    if (voice.name == chosen?.name) Icon(Icons.Rounded.Check, null, tint = Palette.live, modifier = Modifier.size(20.dp))
                }
            }
            Divider()
            SettingRow(t("Voix d'Android"), t("Synthèse vocale : installer d'autres voix"), onClick = { open(Intent("com.android.settings.TTS_SETTINGS")) })
        }

        SettingsGroup(t("Itinéraires")) {
            SettingRow(t("Sans escaliers"), t("Fauteuil roulant, poussette, valise : seuls les itinéraires accessibles sont proposés.")) {
                Switch(model.wheelchair, { model.wheelchair = it }, colors = switchColors())
            }
        }

        SettingsGroup(t("Autorisations")) {
            SettingRow(
                t("Localisation"),
                if (model.location.isAuthorized) (if (model.location.isPrecise) t("Position exacte") else t("Position approximative")) else t("Refusée"),
                onClick = { open(appSettings) },
            )
            Divider()
            SettingRow(
                t("Notifications"),
                if (GuidanceNotifications.canPost(context)) t("Autorisées") else t("Refusées"),
                onClick = { open(appSettings) },
            )
        }

        SettingsGroup(t("À propos"), footer = t("Données : Île-de-France Mobilités (PRIM). Icônes des onglets : Heroicons (licence MIT).")) {
            SettingRow(t("Version %@", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})"))
            Divider()
            SettingRow(t("Données"), if (model.isDemo) t("Mode démo") else t("Temps réel"))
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
    checkedThumbColor = Palette.background,
    checkedTrackColor = Palette.live,
    uncheckedThumbColor = Palette.muted,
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
