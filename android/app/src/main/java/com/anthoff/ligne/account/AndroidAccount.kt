package com.anthoff.ligne.account

import android.os.SystemClock
import androidx.compose.runtime.*
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.LigneApplication
import com.anthoff.ligne.core.*
import com.anthoff.ligne.data.FavoritePlace
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collectLatest
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.*

@Serializable
class Pairing(val code: String, val checkCode: String, val key: String, val expiresIn: Int)

@Serializable
class PassStatus(val code: String, val owner: Boolean, val active: Boolean, val gifts: List<Gift> = emptyList()) {
    @Serializable
    class Gift(val code: String, val expiresAt: Double? = null)
}

class AndroidAccount(private val model: AppModel, private val session: AccountSession?) {
    val connected = session != null
    val name = session?.user?.name
    var pairing by mutableStateOf<Pairing?>(null)
        private set
    var status by mutableStateOf<PassStatus?>(null)
        private set
    var message by mutableStateOf<String?>(null)
        private set
    var busy by mutableStateOf(false)
        private set
    var remaining by mutableIntStateOf(0)
        private set
    val validations: List<NavigoValidation> get() {
        sync.revision
        return sync.validations()
    }

    internal val validationRevision get() = sync.revision

    /** Seuls les changements du profil sont nécessaires pendant le guidage. */
    internal fun syncOnTrip() {
        if (!connected || busy || model.offline) return
        run {
            sync.exchange { call("v1/sync", it) }
            synced = Date.now()
        }
    }

    fun saveValidation(value: NavigoValidation, remove: Boolean = false) {
        sync.saveValidation(value, remove)
        if (connected) model.scope.launch {
            while (busy) delay(300)
            refresh()
        }
    }

    var habits by mutableStateOf<JsonObject?>(null)
        private set
    var alerts by mutableStateOf<List<ServerAlert>>(emptyList())
        private set
    var synced by mutableStateOf<Date?>(null)
        private set
    val trips: List<TripRecord> get() = model.history.trips + Expenses.trips(validations, model.history.trips)
    private var pairingJob: Job? = null
    private var observing = false
    private val sync = ProfileSync(model)
    private class Refusal(val status: Int) : Exception()

    internal suspend fun recordings(deleteId: String? = null): List<JsonObject> {
        val auth = session ?: throw Refusal(401)
        val query = deleteId?.let { listOf("id" to it) }.orEmpty()
        val url = Net.url(model.config.accountURL ?: throw Refusal(503), "v1/recordings", query) ?: throw Refusal(503)
        val (status, data) = Net.send(url, if (deleteId == null) "GET" else "DELETE", token = model.config.proxyToken,
            headers = mapOf("Authorization" to "Bearer " + auth.token))
        if (status != 200) throw Refusal(status)
        return Http.json.parseToJsonElement(data).jsonObject["recordings"]?.jsonArray.orEmpty().filterIsInstance<JsonObject>()
    }

    internal suspend fun sendRecording(id: String, part: Int, bytes: ByteArray) {
        val auth = session ?: throw Refusal(401)
        val query = listOf("id" to id, "part" to part.toString())
        val url = Net.url(model.config.accountURL ?: throw Refusal(503), "v1/recordings", query) ?: throw Refusal(503)
        val response = Net.send(url, "POST", token = model.config.proxyToken, timeoutSeconds = 30,
            headers = mapOf("Authorization" to "Bearer " + auth.token), binary = bytes)
        if (response.first != 201) throw Refusal(response.first)
    }

    internal suspend fun call(path: String, body: String? = null, query: List<Pair<String, String>> = emptyList(),
                              method: String = if (body == null) "GET" else "POST"): String {
        val url = Net.url(model.config.accountURL ?: throw Refusal(503), path, query) ?: throw Refusal(503)
        val headers = session?.let { mapOf("Authorization" to "Bearer " + it.token) } ?: emptyMap()
        val (code, response) = Net.send(url, method, body, headers = headers)
        currentCoroutineContext().ensureActive()
        if (code !in 200..299) throw Refusal(code)
        return if (code == 202) "" else response
    }

    private fun run(action: suspend () -> Unit): Job? {
        if (busy) return null
        busy = true
        message = null
        return model.scope.launch {
            try {
                action()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Refusal) {
                if (e.status == 401 && connected) {
                    AccountAlertsJob.configure(model, false)
                    SessionVault.save(model.app, null)
                    LigneApplication.changeSession()
                } else message = when (e.status) {
                    403 -> "Seul le propriétaire peut modifier les accès."
                    404 -> "Code de compte introuvable."
                    410 -> "Jumelage expiré ou refusé. Recommencez sur cet appareil."
                    429 -> "Trop de tentatives. Réessayez dans quelques minutes."
                    else -> "Service indisponible. Réessayez plus tard."
                }
            } catch (_: Exception) {
                message = "Impossible de joindre le compte. Vos données restent sur ce téléphone."
            } finally {
                busy = false
            }
        }
    }

    fun pair() {
        if (connected || busy || model.guidance != null) return
        pairingJob = run {
            try {
                val request = Http.json.decodeFromString<Pairing>(call("v1/pair/start", "{}"))
                pairing = request
                val deadline = SystemClock.elapsedRealtime() + request.expiresIn * 1000L
                val data = buildJsonObject { put("code", request.code); put("key", request.key) }.toString()
                while (SystemClock.elapsedRealtime() < deadline) {
                    remaining = ((deadline - SystemClock.elapsedRealtime()) / 1000L).toInt().coerceAtLeast(0)
                    delay(2000)
                    val response = call("v1/pair/claim", data)
                    if (response.isEmpty()) continue
                    val auth = Http.json.decodeFromString<AccountSession>(response)
                    SessionVault.save(model.app, auth)
                    LigneApplication.changeSession()
                    LigneApplication.model.showProfile = true
                    return@run
                }
                throw Refusal(410)
            } finally {
                pairing = null
            }
        }
    }

    fun cancelPair() {
        pairingJob?.cancel()
        pairingJob = null
        pairing = null
    }

    fun logout() {
        if (!connected || model.guidance != null) return
        run {
            call("v1/auth/logout", "{}")
            AccountAlertsJob.configure(model, false)
            SessionVault.save(model.app, null)
            LigneApplication.changeSession()
        }
    }

    fun observe() {
        if (observing || !connected) return
        observing = true
        refresh()
        model.scope.launch {
            snapshotFlow { listOf(model.home, model.work, model.favorites, model.history.trips, model.preferences.values) }.collectLatest {
                if (sync.track()) {
                    delay(1500)
                    while (busy) delay(500)
                    refresh()
                }
            }
        }
    }

    fun refresh() {
        if (!connected) return
        run {
            sync.exchange { call("v1/sync", it) }
            synced = Date.now()
            status = Http.json.decodeFromString<PassStatus>(call("v1/pass"))
            message = "Compte synchronisé"
            habits = Http.json.parseToJsonElement(call("v1/habits")).jsonObject
            alerts = objects("v1/alerts", "alerts").mapNotNull(ServerAlert::from).filterNot { it.delivered }
            if (alerts.isEmpty()) AccountAlertsJob.clear(model) else AccountAlertsJob.publish(model, alerts)
        }
    }

    internal suspend fun backgroundAlerts(): List<ServerAlert> = try {
        objects("v1/alerts", "alerts").mapNotNull(ServerAlert::from)
    } catch (e: Refusal) {
        if (e.status == 401 && model === LigneApplication.model) AccountAlertsJob.configure(model, false)
        throw e
    }

    internal suspend fun objects(path: String, key: String, query: List<Pair<String, String>> = emptyList()) =
        Http.json.parseToJsonElement(call(path, query = query)).jsonObject[key]?.jsonArray?.mapNotNull { it as? JsonObject }.orEmpty()

    fun markSeen() {
        val ids = alerts.map { it.id }
        if (ids.isEmpty()) return
        run {
            call("v1/alerts/seen", buildJsonObject { put("ids", JsonArray(ids.map(::JsonPrimitive))) }.toString())
            alerts = alerts.filterNot { it.id in ids }
            AccountAlertsJob.clear(model)
        }
    }

    fun export(uri: android.net.Uri) {
        run {
            val text = call("v1/me/export")
            withContext(Dispatchers.IO) {
                checkNotNull(model.app.contentResolver.openOutputStream(uri)).bufferedWriter().use { it.write(text) }
            }
            message = "Export enregistré"
        }
    }

    fun deleteAccount() {
        if (!connected || model.guidance != null) return
        run {
            call("v1/me", method = "DELETE")
            AccountAlertsJob.configure(model, false)
            SessionVault.save(model.app, null)
            model.guidance?.diagnostics?.finish()
            model.archive.clear()
            model.store.prefs.edit().clear().commit()
            model.history.clear()
            LigneApplication.changeSession()
        }
    }

    fun gift(code: String, days: Int?) {
        if (status?.owner != true) return
        run {
            val data = buildJsonObject { put("code", code); if (days != null) put("days", days) }
            val action = if (days == null) "revoke" else "gift"
            call("v1/pass/$action", data.toString())
            status = Http.json.decodeFromString<PassStatus>(call("v1/pass"))
            message = if (days == null) "Accès révoqué" else "Pass offert"
        }
    }
}
