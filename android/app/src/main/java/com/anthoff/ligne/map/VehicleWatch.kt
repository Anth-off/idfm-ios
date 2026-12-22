package com.anthoff.ligne.map

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.MainActivity
import com.anthoff.ligne.R
import com.anthoff.ligne.core.*
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.*
import kotlinx.coroutines.*

/** Suivi choisi par le voyageur, indépendant du GPS. Une seule course peut être suivie à la fois. */
class VehicleWatch : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var task: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val id = intent?.getStringExtra("course")
        val client = LigneApplication.model.liveMap.client
        if (intent == null || id == null || client == null || intent.action == STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        val destination = intent.getStringExtra("destination").orEmpty()
        fun build(text: String, at: Int? = null): Notification {
            val stop = PendingIntent.getService(this, 61, Intent(this, VehicleWatch::class.java).setAction(STOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val open = PendingIntent.getActivity(this, 62, Intent(this, MainActivity::class.java).setAction(OPEN)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP), PendingIntent.FLAG_IMMUTABLE)
            return NotificationCompat.Builder(this, GuidanceNotifications.TRIP_CHANNEL)
                .setSmallIcon(R.drawable.ic_tab_carte_on).setContentTitle(destination).setContentText(text)
                .setOngoing(true).setOnlyAlertOnce(true).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setContentIntent(open).setDeleteIntent(stop).addAction(0, t("Arrêter"), stop)
                .apply {
                    if (at != null && at > Date.now().seconds) {
                        setWhen(at * 1000L).setUsesChronometer(true).setChronometerCountDown(true)
                    }
                }.build()
        }
        val notification = build(t("Recherche des prochains passages…"))
        if (runCatching {
            if (Build.VERSION.SDK_INT >= 29) startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(ID, notification)
        }.isFailure) {
            stopSelf()
            return START_NOT_STICKY
        }
        task?.cancel()
        tracked = id
        task = scope.launch {
            val end = SystemClock.elapsedRealtime() + 3 * 60 * 60 * 1000L
            var missed = 0
            while (isActive && SystemClock.elapsedRealtime() < end) {
                val detail = runCatching { client.detail(id) }.getOrNull()
                ensureActive()
                val now = Date.now().seconds
                val next = detail?.calls?.firstOrNull { it.at > now }
                if (detail != null && next == null) break
                if (detail != null && next != null) {
                    point = detail.pos ?: point
                    missed = 0
                    val delay = next.delay ?: detail.delay ?: 0
                    val suffix = if (delay >= 60) " · +${delay / 60} min" else ""
                    val title = next.name + " · " + LigneFormat.time(Date(next.at.toDouble())) + suffix
                    getSystemService(NotificationManager::class.java).notify(ID, build(title, next.at))
                } else {
                    if (++missed >= 4) break
                    getSystemService(NotificationManager::class.java).notify(ID, build(t("Actualisation en attente")))
                }
                delay(((next?.at?.minus(now) ?: 30.0).coerceIn(5.0, 30.0) * 1000).toLong())
            }
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) { stopSelf() }
    override fun onDestroy() {
        scope.cancel()
        tracked = null
        point = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    companion object {
        const val OPEN = "com.anthoff.ligne.VEHICULE"
        private const val STOP = "com.anthoff.ligne.FIN_VEHICULE"
        private const val ID = 52
        var tracked by mutableStateOf<String?>(null)
            private set
        private var point: Coordinate? = null
        fun open() { point?.let { LigneApplication.model.focusMap(it) } }
        fun stop(context: Context) { context.stopService(Intent(context, VehicleWatch::class.java)) }
        fun start(context: Context, selection: LiveMapSelection) {
            val input = Intent(context, VehicleWatch::class.java)
                .putExtra("course", selection.id)
                .putExtra("destination", selection.line.info.displayName + " → " + selection.vehicle.dest)
            point = null
            runCatching { ContextCompat.startForegroundService(context, input) }
                .onFailure { Toasts.show(t("Suivi indisponible")) }
        }
    }
}

@Composable
internal fun WatchButton(selection: LiveMapSelection) {
    val context = LocalContext.current
    val enabled = VehicleWatch.tracked == selection.id
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (allowed) VehicleWatch.start(context, selection)
    }
    ChipButton(t(if (enabled) "Arrêter le suivi" else "Suivre"), icon = Icons.Rounded.NotificationsActive, isOn = enabled) {
        if (enabled) VehicleWatch.stop(context)
        else if (GuidanceNotifications.canPost(context)) VehicleWatch.start(context, selection)
        else if (Build.VERSION.SDK_INT >= 33) ask.launch(Manifest.permission.POST_NOTIFICATIONS)
        else Toasts.show(t("Autorisez les notifications de Mon Réseau IDF dans les réglages du téléphone."))
    }
}
