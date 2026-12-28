package com.anthoff.ligne.guidance

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.MainActivity
import com.anthoff.ligne.R
import com.anthoff.ligne.core.PlannedAlert
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.NavigoSignals
import com.anthoff.ligne.history.notePassage
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.t
import androidx.compose.ui.graphics.toArgb

/**
 * Les notifications de l'app : celle du trajet en cours (comme la Live Activity de l'iPhone, mise à jour à chaque étape),
 * les alertes avant la descente et le rappel « Pars maintenant ».
 */
object GuidanceNotifications {
    const val TRIP_CHANNEL = "trajet"
    const val ALERT_CHANNEL = "alertes"
    const val TRIP_ID = 1

    fun createChannels(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val trip = NotificationChannel(TRIP_CHANNEL, t("Trajet en cours"), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(false)
        }
        val alerts = NotificationChannel(ALERT_CHANNEL, t("Alertes du trajet"), NotificationManager.IMPORTANCE_HIGH).apply {
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 300, 150, 300)
        }
        manager.createNotificationChannel(trip)
        manager.createNotificationChannel(alerts)
    }

    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context, 0,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun stopIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context, 1,
        Intent(context, AlertReceiver::class.java).setAction(AlertReceiver.ACTION_STOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    /** La notification du trajet : l'étape (« Descendez à · Gare »), le chiffre clé, la suite, et la progression. */
    fun trip(context: Context, session: GuidanceSession?): Notification {
        val builder = NotificationCompat.Builder(context, TRIP_CHANNEL)
            .setSmallIcon(R.drawable.ic_tab_trajet_on)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(openApp(context))
            .addAction(0, t("Arrêter le guidage"), stopIntent(context))
        if (session == null) return builder.setContentTitle(t("Trajet en cours")).build()
        session.suggestedPass?.let { kind ->
            val action = Intent(context, AlertReceiver::class.java).setAction(AlertReceiver.ACTION_PASS)
                .putExtra("kind", kind.name).putExtra("session", session.journey.id)
                .putExtra("section", session.progress.legIndex ?: -1)
            val button = PendingIntent.getBroadcast(context, 901, action, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            builder.addAction(0, passTitle(kind), button)
        }
        val texts = session.texts
        val title = listOf(texts.caption, texts.headline).filter { it.isNotBlank() }.joinToString(" · ")
        val value = if (texts.bigUnit.isEmpty()) texts.bigValue else "${texts.bigValue} ${texts.bigUnit}"
        val p = session.progress
        val detail = when {
            p.phase == TripProgress.Phase.riding -> {
                val dock = session.stopState as? StopState.Docked
                if (dock != null) t(if (p.leg?.line?.mode == com.anthoff.ligne.core.TransitMode.bus) "À l’arrêt" else "À quai") +
                    " · " + LigneFormat.shortName(dock.s.name)
                else p.nextStop?.let { t("Prochain arrêt : %@", LigneFormat.shortName(it.name)) }
            }
            p.currentInstruction != null -> p.currentInstruction
            else -> texts.next
        }
        val arrival = if (p.phase == TripProgress.Phase.arrived) null else t("Arrivée") + " " + LigneFormat.time(p.arrival)
        val body = listOfNotNull(value.takeIf { it.isNotBlank() }, detail, arrival).joinToString(" · ")
        texts.line?.let { builder.setColor(hex(it.colorHex).toArgb()).setColorized(false) }
        val fraction = session.progress.journeyFraction.coerceIn(0.0, 1.0)
        builder.setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
        if (session.progress.phase != TripProgress.Phase.arrived) builder.setProgress(1000, (fraction * 1000).toInt(), false)
        return builder.build()
    }

    fun update(context: Context, session: GuidanceSession) {
        if (!canPost(context)) return
        try {
            NotificationManagerCompat.from(context).notify(TRIP_ID, trip(context, session))
        } catch (_: SecurityException) {
            // Autorisation retirée entre le contrôle et l'envoi.
        }
    }

    fun cancelTrip(context: Context) {
        NotificationManagerCompat.from(context).cancel(TRIP_ID)
    }

    /** Une alerte qui vibre : « Prochain arrêt : … », « Pars maintenant ». */
    fun alert(context: Context, id: String, title: String, body: String) {
        if (!canPost(context)) return
        val notification = NotificationCompat.Builder(context, ALERT_CHANNEL)
            .setSmallIcon(R.drawable.ic_tab_trajet_on)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .setContentIntent(openApp(context))
            .build()
        try {
            NotificationManagerCompat.from(context).notify(id.hashCode(), notification)
        } catch (_: SecurityException) {
            // L'utilisateur peut couper les notifications à tout moment.
        }
    }

    fun canPost(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return false
        return NotificationManagerCompat.from(context).areNotificationsEnabled()
    }
}

/** Le rappel « Pars maintenant » : une alarme qui poste la notification à l'heure dite, app fermée ou non. */
object Reminders {
    fun canNotify(context: Context): Boolean = GuidanceNotifications.canPost(context)

    fun cancelLastTrain(context: Context) {
        for (minutes in listOf(10, 30)) cancel(context, "ligne.lasttrain.$minutes")
    }

    fun cancel(context: Context, id: String) {
        val intent = Intent(context, AlertReceiver::class.java).setAction(AlertReceiver.ACTION_ALERT)
        val token = PendingIntent.getBroadcast(context, id.hashCode(), intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE) ?: return
        context.getSystemService(AlarmManager::class.java)?.cancel(token)
        token.cancel()
    }

    fun schedule(context: Context, alert: PlannedAlert) {
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        val intent = Intent(context, AlertReceiver::class.java)
            .setAction(AlertReceiver.ACTION_ALERT)
            .putExtra(AlertReceiver.EXTRA_ID, alert.id)
            .putExtra(AlertReceiver.EXTRA_TITLE, alert.title)
            .putExtra(AlertReceiver.EXTRA_BODY, alert.body)
        val pending = PendingIntent.getBroadcast(
            context, alert.id.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val at = alert.date.epochMillis
        if (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()) {
            try {
                alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
                return
            } catch (_: SecurityException) {
                // L'accès aux alarmes exactes a pu être retiré pendant la planification.
            }
        }
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
    }
}

/** Reçoit l'heure d'un rappel, et « Arrêter le guidage » touché dans la notification du trajet. */
class AlertReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_ALERT -> GuidanceNotifications.alert(
                context,
                intent.getStringExtra(EXTRA_ID) ?: "rappel",
                intent.getStringExtra(EXTRA_TITLE) ?: return,
                intent.getStringExtra(EXTRA_BODY) ?: "",
            )
            ACTION_PASS -> {
                val model = LigneApplication.model
                val session = model.guidance ?: return
                val kind = session.suggestedPass ?: return
                if (intent.getStringExtra("session") != session.journey.id ||
                    intent.getStringExtra("kind") != kind.name ||
                    intent.getIntExtra("section", -1) != (session.progress.legIndex ?: -1)) return
                model.notePassage(kind)
                GuidanceNotifications.update(context, session)
            }
            ACTION_STOP -> LigneApplication.model.stopGuidance()
        }
    }

    companion object {
        const val ACTION_ALERT = "com.anthoff.ligne.RAPPEL"
        const val ACTION_PASS = "com.anthoff.ligne.PASSAGE"
        const val ACTION_STOP = "com.anthoff.ligne.ARRETER_GUIDAGE"
        const val EXTRA_ID = "id"
        const val EXTRA_TITLE = "titre"
        const val EXTRA_BODY = "texte"
    }
}

/**
 * Le service du trajet : garde l'app en vie écran éteint ou dans une autre app (GPS, temps réel, annonces), avec la
 * notification du trajet. L'app balayée des apps récentes : le trajet s'arrête vraiment, comme sur l'iPhone.
 */
class GuidanceService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = GuidanceNotifications.trip(this, LigneApplication.model.guidance)
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(GuidanceNotifications.TRIP_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(GuidanceNotifications.TRIP_ID, notification)
            }
        }.isSuccess
        if (!started) stopSelf()
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        LigneApplication.model.stopGuidance()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        GuidanceNotifications.cancelTrip(this)
        super.onDestroy()
    }

    companion object {
        /** Sans la permission de localisation, Android refuse le service : le guidage marche alors app ouverte. */
        fun start(context: Context) {
            val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val coarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            if (!fine && !coarse) return
            runCatching { ContextCompat.startForegroundService(context, Intent(context, GuidanceService::class.java)) }
        }

        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, GuidanceService::class.java)) }
            GuidanceNotifications.cancelTrip(context)
        }
    }
}

internal fun passTitle(kind: NavigoSignals.Kind): String = t(when (kind) {
    NavigoSignals.Kind.surface -> "J’ai validé à la montée"
    NavigoSignals.Kind.exit -> "J’ai validé en sortie"
    else -> "J’ai validé au portique"
})
