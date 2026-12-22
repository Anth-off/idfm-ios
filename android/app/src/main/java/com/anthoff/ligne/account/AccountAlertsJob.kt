package com.anthoff.ligne.account

import android.app.NotificationManager
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import androidx.core.app.NotificationCompat
import androidx.core.content.edit
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.MainActivity
import com.anthoff.ligne.R
import com.anthoff.ligne.core.*
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.*

/** Lecture seule sur demande. Aucun réveil du GPS, ni inscription dans un service de notification tiers. */
class AccountAlertsJob : JobService() {
    private var running: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val model = LigneApplication.model
        if (!allowed(model)) return false
        running = model.scope.launch {
            try {
                val alerts = model.account.backgroundAlerts()
                ensureActive()
                if (allowed(model)) publish(model, alerts)
            } catch (_: Exception) {
                // Sans réseau ou si la session a expiré, attendre le prochain passage.
            } finally {
                if (isActive) jobFinished(params, false)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        running?.cancel()
        running = null
        return false
    }

    companion object {
        private const val JOB = 921
        private const val TAG = "ligne.trafic"
        private const val KEY = "alertes.notifiees"

        private fun allowed(model: AppModel): Boolean = model === LigneApplication.model && model.account.connected &&
            model.alertPolling && !model.isDemo && GuidanceNotifications.canPost(model.app)

        fun configure(model: AppModel, enabled: Boolean): Boolean {
            val scheduler = model.app.getSystemService(JobScheduler::class.java)
            if (!enabled) {
                scheduler.cancel(JOB)
                clear(model)
            } else {
                if (!model.account.connected || !GuidanceNotifications.canPost(model.app)) return false
                val job = JobInfo.Builder(JOB, ComponentName(model.app, AccountAlertsJob::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPeriodic(15 * 60 * 1000L)
                    .setPersisted(true)
                    .build()
                val status = runCatching { scheduler.schedule(job) }.getOrNull()
                if (status != JobScheduler.RESULT_SUCCESS) return false
            }
            model.store.setBool("alertes.fond", enabled)
            model.alertPolling = enabled
            return true
        }

        fun clear(model: AppModel) {
            model.app.getSystemService(NotificationManager::class.java).cancel(TAG, JOB)
        }

        @android.annotation.SuppressLint("MissingPermission")
        fun publish(model: AppModel, alerts: List<ServerAlert>) {
            if (!allowed(model)) return
            val store = model.store.prefs
            val previous = store.getStringSet(KEY, emptySet()).orEmpty()
            val fresh = AlertPolicy.pending(alerts, Date.now(), previous, model.preferences::flag)
            val first = fresh.firstOrNull() ?: return
            val context = model.app
            val intent = android.content.Intent(context, MainActivity::class.java)
                .setAction("com.anthoff.ligne.ALERTES")
            val open = android.app.PendingIntent.getActivity(context, JOB, intent,
                android.app.PendingIntent.FLAG_IMMUTABLE or android.app.PendingIntent.FLAG_UPDATE_CURRENT)
            val note = NotificationCompat.Builder(context, GuidanceNotifications.ALERT_CHANNEL)
                .setSmallIcon(R.drawable.ic_tab_trajet_on)
                .setAutoCancel(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setContentIntent(open)
                .setContentTitle(if (fresh.size == 1) first.title else t("%@ alertes", fresh.size))
                .setContentText(first.body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(fresh.take(4).joinToString("\n") { it.body }))
                .build()
            try {
                context.getSystemService(NotificationManager::class.java).notify(TAG, JOB, note)
                val sent = previous + fresh.map { it.id }
                store.edit { putStringSet(KEY, alerts.mapNotNull { it.id.takeIf(sent::contains) }.toSet()) }
            } catch (_: SecurityException) {
                // Permission retirée entre la lecture et l'affichage.
            }
        }
    }
}
