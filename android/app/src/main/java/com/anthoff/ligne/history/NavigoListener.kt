package com.anthoff.ligne.history

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.NavigoSignals
import com.anthoff.ligne.core.NavigoValidation
import kotlin.math.abs

internal const val NAVIGO_OPT_IN = "navigo.notifications"
private const val LAST_SIGNAL = "navigo.dernierSignal"

/** Jamais de lecture du stock de notifications. Filtrer l'émetteur, l'utilisateur et le
 * consentement du profil courant avant de lire les deux champs utiles du nouvel événement. */
class NavigoListener : NotificationListenerService() {
    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null || sbn.user != android.os.Process.myUserHandle() ||
            !NavigoSignals.accepts(sbn.packageName) || sbn.isOngoing || !sbn.isClearable) return
        val model = LigneApplication.model
        if (!model.store.bool(NAVIGO_OPT_IN) || model.isDemo) return
        val item = sbn.notification
        if (item.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val now = Date.now()
        val at = Date(sbn.postTime / 1000.0)
        if (now - at !in -3.0..90.0) return
        if (item.`when` > 0 && abs(item.`when` - sbn.postTime) > 90_000L) return
        val bundle = item.extras ?: return
        val kind = runCatching {
            val title = bundle.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
            val body = bundle.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
                ?: bundle.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
            NavigoSignals.detect(sbn.packageName, title, body, now - at)
        }.getOrNull() ?: return
        // Une mise à jour ou une seconde application peut réannoncer le passage.
        val last = model.store.string(LAST_SIGNAL)?.toLongOrNull()
        if (last != null && sbn.postTime - last in 0L..30_000L) return
        model.store.setString(LAST_SIGNAL, sbn.postTime.toString())
        model.notePassage(kind, at)
    }
}

/** Seuls un message de succès explicite ou la confirmation du voyageur créent un passage. */
internal fun AppModel.notePassage(
    kind: NavigoSignals.Kind, at: Date = Date.now(), station: String? = null,
): NavigoValidation? {
    if (NavigoSignals.duplicate(account.validations, at)) return null
    val fix = location.fix?.takeIf { !isDemo && abs(at - it.at) < 60 && it.accuracy in 0.0..100.0 }
    val raw = NavigoValidation(
        date = at, station = station?.trim()?.ifBlank { null },
        isExit = kind == NavigoSignals.Kind.exit,
        merchant = if (kind == NavigoSignals.Kind.surface) "Bus / tram" else null,
        coordinate = fix?.coordinate, accuracy = fix?.accuracy,
    )
    val value = guidance?.registerValidation(raw, kind) ?: raw
    account.saveValidation(value)
    return value
}
