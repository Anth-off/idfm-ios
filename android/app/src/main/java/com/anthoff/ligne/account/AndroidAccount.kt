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
    var validations by mutableStateOf<List<NavigoValidation>>(emptyList())
        private set
    val trips: List<TripRecord> get() = model.history.trips + Expenses.trips(validations, model.history.trips)
    private var pairingJob: Job? = null
    private var observing = false
    private val sync = ProfileSync(model)
    private class Refusal(val status: Int) : Exception()

    private suspend fun call(path: String, body: String? = null): String {
        val url = Net.url(model.config.accountURL ?: throw Refusal(503), path) ?: throw Refusal(503)
        val headers = session?.let { mapOf("Authorization" to "Bearer " + it.token) } ?: emptyMap()
        val (code, response) = Net.send(url, if (body == null) "GET" else "POST", body, headers = headers)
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
            SessionVault.save(model.app, null)
            LigneApplication.changeSession()
        }
    }

    fun observe() {
        if (observing || !connected) return
        observing = true
        refresh()
        model.scope.launch {
            snapshotFlow { listOf(model.home, model.work, model.favorites, model.history.trips) }.collectLatest {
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
            validations = sync.validations()
            status = Http.json.decodeFromString<PassStatus>(call("v1/pass"))
            message = "Compte synchronisé"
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
