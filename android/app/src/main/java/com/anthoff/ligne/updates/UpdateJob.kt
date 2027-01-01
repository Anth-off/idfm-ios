package com.anthoff.ligne.updates

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.MainActivity
import com.anthoff.ligne.R
import com.anthoff.ligne.core.AndroidUpdate
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.*

class UpdateJob : JobService() {
    private var running: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val model = LigneApplication.model
        val updates = model.updates ?: return false
        if (!updates.automatic || !model.account.connected) return false
        running = model.scope.launch {
            try {
                updates.check(background = true)
            } finally {
                if (running === coroutineContext.job) {
                    running = null
                    jobFinished(params, false)
                }
            }
        }
        // Un trajet peut avoir empêché la vérification avant la première suspension.
        return running?.isActive == true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        val task = running
        running = null
        task?.cancel()
        return false
    }

    companion object {
        const val ID = 937
        const val OPEN = "com.anthoff.ligne.MISE_A_JOUR"
        private const val CHANNEL = "mises-a-jour"

        fun schedule(context: Context, active: Boolean) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (!active) {
                scheduler.cancel(ID)
            } else if (scheduler.getPendingJob(ID) == null) {
                val job = JobInfo.Builder(ID, ComponentName(context, UpdateJob::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
                    .setRequiresBatteryNotLow(true)
                    .setRequiresStorageNotLow(true)
                    .setPeriodic(6 * 60 * 60 * 1000L)
                    .setPersisted(true)
                    .build()
                runCatching { scheduler.schedule(job) }
            }
        }

        fun notifyReady(context: Context, update: AndroidUpdate) {
            if (!GuidanceNotifications.canPost(context)) return
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(NotificationChannel(CHANNEL, t("Mises à jour"), NotificationManager.IMPORTANCE_LOW))
            val open = PendingIntent.getActivity(context, ID,
                Intent(context, MainActivity::class.java).setAction(OPEN)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val note = NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_tab_trajet_on)
                .setContentTitle(t("Mise à jour prête"))
                .setContentText(t("Version %@", "${update.versionName} (${update.versionCode})"))
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setAutoCancel(true)
                .build()
            try {
                manager.notify(ID, note)
            } catch (_: SecurityException) {
                // Les réglages de l'app restent accessibles si la notification est désactivée.
            }
        }
    }
}
