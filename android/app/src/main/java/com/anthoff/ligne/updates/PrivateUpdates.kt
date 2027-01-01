package com.anthoff.ligne.updates

import android.app.NotificationManager
import android.net.ConnectivityManager
import android.os.Build
import androidx.compose.runtime.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.account.AccountSession
import com.anthoff.ligne.core.AndroidUpdate
import com.anthoff.ligne.core.UpdatePolicy
import kotlinx.coroutines.*

internal class PrivateUpdates(private val model: AppModel, account: AccountSession?) {
    private val app = model.app
    private val channel = account?.let { UpdateChannel(app, model.config, it) }
    private val installer = UpdateInstaller(app)
    private val store = model.store
    private var lastCheck = 0L
    private var dismissed = 0
    private class DeferredDownload : java.io.IOException()

    var automatic by mutableStateOf(store.bool("maj.automatique", true))
        private set
    var installAutomatically by mutableStateOf(store.bool("maj.installer"))
        private set
    var allowed by mutableStateOf(installer.allowed())
        private set
    var status by mutableStateOf("Vérifier maintenant")
        private set
    var busy by mutableStateOf(false)
        private set
    var offer by mutableStateOf<AndroidUpdate?>(null)
        private set
    var progress by mutableIntStateOf(-1)
        private set
    var ready by mutableStateOf(false)
        private set
    var show by mutableStateOf(false)
    var panel by mutableStateOf(false)

    private val visible get() = ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
    private val unmetered get() = !app.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered
    private val guiding get() = model.guidance != null || store.string("guidage.enCours") != null
    fun interactive() = visible && !guiding && !model.isDemo && model === LigneApplication.model

    fun configure() {
        UpdateJob.schedule(app, channel != null && automatic && !model.isDemo)
    }

    fun setChecks(value: Boolean) {
        automatic = value
        store.setBool("maj.automatique", value)
        if (!value) {
            setInstall(false)
            dismiss()
        }
        configure()
        if (value) refresh()
    }

    fun setInstall(value: Boolean) {
        allowed = installer.allowed()
        installAutomatically = value && allowed && automatic && Build.VERSION.SDK_INT >= 31
        store.setBool("maj.installer", installAutomatically)
    }

    fun dismiss() {
        dismissed = offer?.versionCode ?: 0
        show = false
        app.getSystemService(NotificationManager::class.java).cancel(UpdateJob.ID)
    }

    fun permissionChanged() {
        allowed = installer.allowed()
        if (!allowed && installAutomatically) setInstall(false)
    }

    fun opened() {
        permissionChanged()
        if (automatic && UpdatePolicy.checkDue(System.currentTimeMillis(), lastCheck)) {
            model.scope.launch { check() }
        }
    }

    fun refresh(download: Boolean = false, install: Boolean = false) {
        panel = true
        model.scope.launch { check(manual = true, download = download || install, install = install) }
    }

    private fun autoAllowed(release: AndroidUpdate) = model === LigneApplication.model && !model.isDemo &&
        Build.VERSION.SDK_INT >= 31 && UpdatePolicy.automaticInstall(
            automatic && installAutomatically, installer.allowed(), unmetered, visible,
            model.guidance != null, store.string("guidage.enCours") != null, installer.needsUser(release.versionCode)
        )

    /** Les requêtes manuelles et la tâche Android partagent le même verrou sur le fil principal. */
    suspend fun check(manual: Boolean = false, download: Boolean = false, install: Boolean = false,
                      background: Boolean = false) {
        if (channel == null || busy || (!automatic && !manual) || model.isDemo ||
            model !== LigneApplication.model || guiding) return
        val selected = offer
        if (installer.pending()) {
            status = "Installation en cours…"
            return
        }
        busy = true
        status = "Vérification…"
        show = false
        try {
            val release = withContext(Dispatchers.IO) { channel.latest() }
            lastCheck = System.currentTimeMillis()
            if (release.versionCode <= BuildConfig.VERSION_CODE) {
                offer = null
                ready = false
                dismiss()
                withContext(Dispatchers.IO) { channel.clear() }
                status = "Application à jour"
                return
            }
            if (offer != release) ready = false
            offer = release
            if (guiding || (!manual && !automatic)) return
            // Si le canal a changé depuis l'appui, présenter le nouveau paquet avant toute installation.
            if (selected != null && selected != release && download) {
                status = "Une nouvelle version est disponible"
                return
            }
            if (download || (unmetered && automatic) || channel.apk.isFile) {
                status = "Téléchargement…"
                val canDownload = download || (unmetered && automatic)
                ready = withContext(Dispatchers.IO) {
                    channel.prepare(release, canDownload) {
                        if (guiding || (!download && (!automatic || !unmetered))) throw DeferredDownload()
                        progress = it
                    }
                }
                progress = -1
            }
            if (guiding || (!manual && !automatic)) return
            status = if (ready) "Mise à jour prête" else "Mise à jour disponible"
            val auto = background && autoAllowed(release)
            if (ready && (auto || (install && interactive()))) {
                status = "Installation en cours…"
                if (installer.install(channel.apk, release, auto) {
                        if (auto) autoAllowed(release) else interactive()
                    }) return
                status = "Mise à jour prête"
            }
            if (background && ready && !visible) UpdateJob.notifyReady(app, release)
            else if (!manual && dismissed != release.versionCode) show = true
        } catch (e: CancellationException) {
            status = "Vérifier maintenant"
            throw e
        } catch (_: DeferredDownload) {
            ready = false
            status = "Téléchargement en attente"
            lastCheck = 0
        } catch (_: UpdateChannel.Refused) {
            offer = null
            ready = false
            dismiss()
            withContext(Dispatchers.IO) { channel.clear() }
            status = "Accès privé indisponible. Vérifiez le jumelage."
        } catch (_: UpdateChannel.Invalid) {
            ready = false
            status = "Fichier non conforme. Installation bloquée."
        } catch (_: IllegalArgumentException) {
            ready = false
            status = "Fichier non conforme. Installation bloquée."
        } catch (_: Exception) {
            status = "Mise à jour impossible. Réessayez plus tard."
        } finally {
            busy = false
            progress = -1
            if (guiding) {
                lastCheck = 0
                status = "Vérification après le trajet"
            }
        }
    }

    fun finished(success: Boolean, confirm: Boolean) {
        if (success) {
            offer = null
            ready = false
            dismiss()
            status = "Application à jour"
        } else {
            status = if (confirm) "Confirmation Android requise" else "Installation interrompue. Réessayez."
            if (confirm) offer?.let { UpdateJob.notifyReady(app, it) }
        }
    }

    fun close() {
        dismiss()
        channel?.clear()
    }
}
