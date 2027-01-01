package com.anthoff.ligne.updates

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import androidx.core.content.edit
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.core.AndroidUpdate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File

/** Android conserve le dernier mot sur l'installation, même pour une mise à jour automatique. */
internal class UpdateInstaller(private val context: Context) {
    private val installer get() = context.packageManager.packageInstaller
    private val prefs = context.getSharedPreferences("installation.privee", Context.MODE_PRIVATE)

    fun allowed() = runCatching { context.packageManager.canRequestPackageInstalls() }.getOrDefault(false)
    fun needsUser(code: Int) = prefs.getInt("manuel", -1) == code

    fun pending(): Boolean {
        val id = prefs.getInt("session", -1)
        return id >= 0 && installer.getSessionInfo(id) != null
    }

    suspend fun install(file: File, update: AndroidUpdate, auto: Boolean, stillAllowed: () -> Boolean): Boolean {
        if (!allowed() || pending()) return false
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(update.size)
            if (Build.VERSION.SDK_INT >= 31) {
                setRequireUserAction(if (auto) PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED
                    else PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            }
        }
        val id = installer.createSession(params)
        var committed = false
        try {
            installer.openSession(id).use { session ->
                withContext(Dispatchers.IO) {
                    val task = currentCoroutineContext()
                    session.openWrite("base.apk", 0, update.size).use { out ->
                        file.inputStream().use { update.copyVerified(it, out) { task.ensureActive() } }
                        session.fsync(out)
                    }
                }
                if (!stillAllowed() || !allowed()) return false
                val result = Intent(context, InstallResult::class.java)
                    .setAction(context.packageName + ".installation." + id)
                // Le système remplit le résultat et l'éventuel écran de confirmation.
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                val callback = PendingIntent.getBroadcast(context, id, result, flags)
                prefs.edit(commit = true) {
                    putInt("session", id)
                    putInt("version", update.versionCode)
                    putBoolean("automatique", auto)
                }
                session.commit(callback.intentSender)
                committed = true
                return true
            }
        } finally {
            if (!committed) runCatching { installer.abandonSession(id) }
        }
    }

    @Suppress("DEPRECATION")
    fun handle(intent: Intent) {
        val id = prefs.getInt("session", -1)
        if (id < 0 || intent.action != context.packageName + ".installation." + id ||
            intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != id) return
        val update = LigneApplication.model.updates ?: return
        val version = prefs.getInt("version", -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (!prefs.getBoolean("automatique", true) && update.interactive() && confirm != null) {
                if (runCatching { context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess) return
            }
            // Ne jamais lancer d'écran depuis l'arrière-plan. Le bouton reprendra une installation contrôlée.
            runCatching { installer.abandonSession(id) }
        }
        val success = status == PackageInstaller.STATUS_SUCCESS
        prefs.edit {
            remove("session")
            if (success) remove("manuel") else putInt("manuel", version)
        }
        update.finished(success, status == PackageInstaller.STATUS_PENDING_USER_ACTION)
    }
}

class InstallResult : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        UpdateInstaller(context).handle(intent)
    }
}
