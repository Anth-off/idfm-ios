package com.anthoff.ligne.voice

import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaPlayer
import com.anthoff.ligne.AppConfig
import com.anthoff.ligne.core.Http
import com.anthoff.ligne.core.L10n
import com.anthoff.ligne.core.Net
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

/** Une annonce en mémoire, avec délai court et repli sur la synthèse locale. */
internal class OnlineVoice {
    private val config = AppConfig.load()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    // Cache limité à ce guidage. Aucun enregistrement vocal n'est écrit sur disque.
    private val cache = object : android.util.LruCache<String, ByteArray>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ByteArray) = value.size
    }
    private var preparing: Job? = null
    private var playback: Job? = null
    private var player: MediaPlayer? = null

    suspend fun available(): Boolean {
        val url = Net.url(config.accountURL ?: return false, "v1/voice") ?: return false
        return runCatching {
            val (code, response) = Net.send(url, token = config.proxyToken, timeoutSeconds = 4)
            code == 200 && Http.json.parseToJsonElement(response).jsonObject["enabled"]?.jsonPrimitive?.boolean == true
        }.getOrDefault(false)
    }

    fun prepare(phrases: List<String>, voice: String) {
        preparing?.cancel()
        preparing = scope.launch {
            for (phrase in phrases.distinct().take(12)) {
                ensureActive()
                if (runCatching { audio(phrase, voice) }.isFailure) break
            }
        }
    }

    private suspend fun audio(text: String, voice: String): ByteArray {
        val key = listOf(voice, L10n.language, L10n.isFun.toString(), text).joinToString("|")
        cache.get(key)?.let { return it }
        val value = download(text, voice)
        currentCoroutineContext().ensureActive()
        cache.put(key, value)
        return value
    }

    private suspend fun download(text: String, voice: String): ByteArray = withContext(Dispatchers.IO) {
        val url = Net.url(checkNotNull(config.accountURL), "v1/voice") ?: error("Voix indisponible")
        val data = buildJsonObject {
            put("voice", voice)
            put("text", text)
            put("lang", L10n.language)
            put("style", if (L10n.isFun) "fun" else "normal")
        }
        val request = Request.Builder().url(url).header("X-Ligne-Token", checkNotNull(config.proxyToken))
            .post(data.toString().toRequestBody("application/json".toMediaType())).build()
        val call = Http.client.newCall(request)
        call.timeout().timeout(4, TimeUnit.SECONDS)
        call.execute().use {
            check(it.isSuccessful)
            val body = checkNotNull(it.body)
            check(body.contentLength() in 1..4_000_000)
            body.bytes()
        }
    }

    fun speak(text: String, voice: String, allowed: () -> Boolean, local: () -> Unit, done: () -> Unit) {
        stop()
        playback = scope.launch {
            try {
                val data = audio(text, voice)
                ensureActive()
                val output = MediaPlayer()
                player = output
                output.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                output.setDataSource(object : MediaDataSource() {
                    override fun getSize() = data.size.toLong()
                    override fun close() = Unit
                    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
                        if (position < 0 || position >= data.size) return -1
                        val n = minOf(data.size - position.toInt(), size)
                        data.copyInto(buffer, offset, position.toInt(), position.toInt() + n)
                        return n
                    }
                })
                output.setOnPreparedListener {
                    if (it === player) {
                        if (allowed()) it.start() else { stop(); done() }
                    }
                }
                output.setOnCompletionListener { if (it === player) { stop(); done() } }
                output.setOnErrorListener { source, _, _ ->
                    if (source === player) { stop(); local() }
                    true
                }
                output.prepareAsync()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                player?.release()
                player = null
                local()
            }
        }
    }

    fun reset() {
        preparing?.cancel()
        preparing = null
        stop()
        cache.evictAll()
    }

    fun stop() {
        playback?.cancel()
        playback = null
        player?.release()
        player = null
    }
}
