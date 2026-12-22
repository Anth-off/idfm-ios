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
import android.os.SystemClock
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.anthoff.ligne.data.Store

/** Compteurs du profil sur ce téléphone. Aucune adresse, aucun horaire ni identifiant d'installation. */
class Usage(private val store: Store) {
    enum class Screen(val title: String) {
        home("Accueil"), search("Recherche"), results("Itinéraires"), route("Détails du trajet"),
        guidance("Guidage"), map("Carte"), traffic("Trafic"), history("Mes trajets"),
        settings("Réglages"), pass("Pass Réseau"), account("Profil")
    }
    var enabled by mutableStateOf(store.bool("compteurs.actifs"))
        private set
    fun enable(value: Boolean) {
        enabled = value
        store.setBool("compteurs.actifs", value)
        if (!value) {
            val edit = store.prefs.edit()
            for (page in Screen.entries) edit.remove(countKey(page)).remove(timeKey(page))
            edit.apply()
        }
    }
    private fun countKey(page: Screen) = "compteurs.vues." + page.name
    private fun timeKey(page: Screen) = "compteurs.duree." + page.name
    fun views(page: Screen) = store.prefs.getInt(countKey(page), 0)
    fun time(page: Screen) = store.prefs.getLong(timeKey(page), 0)
    fun open(page: Screen) {
        if (enabled) store.prefs.edit().putInt(countKey(page), views(page) + 1).apply()
    }
    fun close(page: Screen, duration: Long) {
        if (enabled) store.prefs.edit().putLong(timeKey(page), time(page) + duration).apply()
    }
}

@Composable
internal fun ObserveUsage(usage: Usage, screen: Usage.Screen) {
    if (!usage.enabled) return
    LifecycleResumeEffect(usage, screen) {
        val since = SystemClock.elapsedRealtime()
        usage.open(screen)
        onPauseOrDispose { usage.close(screen, SystemClock.elapsedRealtime() - since) }
    }
}

@Composable
internal fun UsageSettings(model: AppModel) {
    val usage = model.usage
    var show by remember { mutableStateOf(false) }
    SettingsGroup(t("Économie d’énergie"), footer = t("Le mode automatique réduit les animations et la fréquence de dessin de la carte quand l’économiseur de batterie est actif.")) {
        ScrollingChips {
            listOf("auto" to "Automatique", "normal" to "Effets complets", "light" to "Effets réduits").forEach { (key, title) ->
                ChipButton(t(title), isOn = model.effects == key) {
                    model.effects = key
                    model.store.setString("effets", key)
                }
            }
        }
    }
    SettingsGroup(t("Statistiques d’utilisation"), footer = t("Les compteurs restent sur ce téléphone. Désactiver l’option efface les compteurs du profil.")) {
        SwitchRow(t("Compter mes visites par écran"), usage.enabled, usage::enable)
        if (usage.enabled) SettingRow(t("Voir mes statistiques"), onClick = { show = true })
    }
    if (show) DetailPage(t("Utilisation sur cet appareil"), { show = false }) {
        val screens = Usage.Screen.entries.sortedByDescending(usage::time)
        val total = screens.sumOf(usage::time)
        SectionTitle(t("Durée totale") + " · " + LigneFormat.duration(total / 1000.0))
        for (page in screens) {
            val visits = usage.views(page)
            if (visits > 0) Card {
                SectionTitle(t(page.title))
                val seconds = usage.time(page) / 1000
                SmallText("$visits × · " + if (seconds < 60) "$seconds s" else LigneFormat.duration(seconds.toDouble()))
                Box(Modifier.fillMaxWidth().padding(top = 8.dp).height(7.dp).clip(RoundedCornerShape(6.dp)).background(Palette.track)) {
                    Box(Modifier.fillMaxWidth((usage.time(page).toFloat() / total.coerceAtLeast(1)).coerceIn(0f, 1f))
                        .fillMaxHeight().background(Palette.live))
                }
            }
        }
    }
}
