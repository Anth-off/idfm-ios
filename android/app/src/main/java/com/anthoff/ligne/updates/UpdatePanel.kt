package com.anthoff.ligne.updates

import android.content.Intent
import androidx.core.net.toUri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.ui.*

@Composable
internal fun UpdateEntry(model: AppModel) {
    val update = model.updates ?: return
    SettingsGroup {
        SettingRow(t("Mises à jour"), when {
            !model.account.connected -> t("Jumelage requis")
            update.offer != null || update.busy -> t(update.status)
            else -> t("Version %@", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
        }, onClick = { update.panel = true })
    }
}

@Composable
internal fun UpdatePanel(model: AppModel) {
    val update = model.updates ?: return
    val context = LocalContext.current
    var enableAuto by rememberSaveable { mutableStateOf(false) }
    var denied by rememberSaveable { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        update.permissionChanged()
        denied = !update.allowed
        if (!denied && model.guidance == null) {
            if (enableAuto) update.setInstall(true) else update.refresh(install = true)
        }
    }
    fun ask(auto: Boolean) {
        update.panel = true
        enableAuto = auto
        denied = false
        update.permissionChanged()
        if (update.allowed) {
            if (auto) update.setInstall(true) else update.refresh(install = true)
            return
        }
        runCatching {
            permission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, ("package:" + context.packageName).toUri()))
        }.onFailure { denied = true }
    }
    fun close() { update.panel = false; update.dismiss() }

    if (!update.panel && (!update.show || model.guidance != null || model.isDemo ||
            model.showProfile || model.showPass || model.introduction || model.news)) return
    val blocked = model.guidance != null || model.isDemo
    val next = update.offer
    val version = t("Version %@", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
    DetailPage(t("Mises à jour"), ::close) {
        SettingsGroup(t("Version installée")) {
            SettingRow(version, t("Android · Canal privé"))
        }
        if (!model.account.connected) {
            SmallText(t("Jumelez votre Android depuis votre profil pour accéder aux mises à jour privées."))
            PrimaryButton(t("Jumeler avec un iPhone"), enabled = !blocked) {
                close()
                model.showProfile = true
            }
            return@DetailPage
        }
        if (blocked) {
            SmallText(t(if (model.isDemo) "Quittez le mode démo pour rechercher une mise à jour."
                else "Les mises à jour attendront la fin du guidage et du calibrage."))
            return@DetailPage
        }
        val percent = update.progress
        SettingsGroup {
            SettingRow(t(update.status), next?.let {
                t("Version %@", "${it.versionName} (${it.versionCode})") + " · " +
                    t("%@ Mo", (it.size + 500_000) / 1_000_000)
            }) {
                if (update.busy) Spinner()
            }
            if (percent >= 0) LinearProgressIndicator(
                progress = { percent / 100f }, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                color = Palette.live, trackColor = Palette.track,
            )
        }
        if (next != null && update.ready && !update.allowed) {
            SmallText(t("Android demande une autorisation pour installer les versions signées de Mon Réseau IDF."))
        }
        if (denied) SmallText(t("Autorisation indisponible. Vous pouvez réessayer depuis les réglages Android."))
        PrimaryButton(t(when {
            next == null -> "Vérifier maintenant"
            !update.ready -> "Télécharger maintenant"
            !update.allowed -> "Autoriser et installer"
            else -> "Installer la mise à jour"
        }), enabled = !update.busy) {
            when {
                next == null -> update.refresh()
                !update.ready -> update.refresh(download = true)
                else -> ask(false)
            }
        }
        if (next != null) ChipButton(t("Plus tard"), isOn = false, onClick = ::close)
        val notice = t("Vérification à l’ouverture et en arrière-plan. Téléchargement automatique sur réseau non facturé au volume.")
        val automatic = t("L’installation automatique attend que l’app soit en arrière-plan et le trajet terminé.")
        SettingsGroup(t("Automatisation"), footer = if (Build.VERSION.SDK_INT >= 31) "$notice $automatic" else notice) {
            SwitchRow(t("Vérifier et télécharger"), update.automatic, update::setChecks)
            if (Build.VERSION.SDK_INT >= 31 && update.automatic) {
                Divider(Modifier.padding(start = 16.dp))
                SwitchRow(t("Installer automatiquement"), update.installAutomatically) {
                    if (it) ask(true) else update.setInstall(false)
                }
            }
        }
        SmallText(t("Android peut demander une confirmation. Seules les mises à jour signées par le même éditeur sont acceptées."))
    }
}
