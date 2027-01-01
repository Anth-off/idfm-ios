package com.anthoff.ligne.updates

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import com.anthoff.ligne.AppConfig
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.account.AccountSession
import com.anthoff.ligne.core.AndroidUpdate
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.ResponseBody
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.TimeUnit

/** Un seul hôte HTTPS et deux chemins fixes. Aucun lien venu du réseau ne reçoit la session. */
internal class UpdateChannel(private val context: Context, private val config: AppConfig, private val account: AccountSession) {
    class Refused : IOException()
    class Invalid : IOException()

    private val cache = File(context.cacheDir, "mise-a-jour" + account.suffix)
    val apk = File(cache, "application.apk")

    private fun <T> read(path: String, consume: (ResponseBody) -> T): T {
        val url = (requireNotNull(config.accountURL) + "/v1/android/" + path).toHttpUrl()
        check(url.isHttps)
        val request = Request.Builder().url(url)
            .header("Authorization", "Bearer " + account.token)
            .header("X-Ligne-Token", config.proxyToken.orEmpty())
            .header("Accept-Encoding", "identity").build()
        client.newCall(request).execute().use { response ->
            if (response.code == 401 || response.code == 403) throw Refused()
            if (response.code != 200) throw IOException()
            return consume(response.body ?: throw IOException())
        }
    }

    fun latest(): AndroidUpdate = read("update") { body ->
        if (body.source().request(2049)) throw Invalid()
        AndroidUpdate.parse(body.string(), context.packageName)
    }

    fun clear() {
        apk.delete()
        File(cache, "partiel.apk").delete()
    }

    /** Vérifier le fichier en cache de la même façon qu'un nouveau téléchargement. */
    suspend fun prepare(update: AndroidUpdate, canDownload: Boolean, progress: (Int) -> Unit): Boolean {
        val task = currentCoroutineContext()
        if (apk.isFile && apk.length() == update.size) {
            val correct = try {
                apk.inputStream().use { update.copyVerified(it, Discard) { task.ensureActive() } }
                true
            } catch (_: IllegalArgumentException) { false }
            if (correct && signedByApp(update, apk)) return true
        }
        if (!canDownload) return false
        cache.mkdirs()
        clear()
        val part = File(cache, "partiel.apk")
        try {
            read("apk?version=" + update.versionCode) { body ->
                val length = body.contentLength()
                if (length != -1L && length != update.size) throw Invalid()
                part.outputStream().use { output ->
                    update.copyVerified(body.byteStream(), output) { percent ->
                        task.ensureActive()
                        progress(percent)
                    }
                }
            }
            task.ensureActive()
            if (!signedByApp(update, part)) throw Invalid()
            Files.move(part.toPath(), apk.toPath(), StandardCopyOption.ATOMIC_MOVE)
            return true
        } finally {
            part.delete()
        }
    }

    @Suppress("DEPRECATION")
    private fun signedByApp(update: AndroidUpdate, file: File): Boolean {
        val manager = context.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        fun signers(info: PackageInfo): Set<String> {
            val certificates = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
            return certificates.orEmpty().map { it.toCharsString() }.toSet()
        }
        val installed = manager.getPackageInfo(context.packageName, flags)
        val candidate = manager.getPackageArchiveInfo(file.absolutePath, flags) ?: return false
        if ((candidate.applicationInfo?.flags ?: return false) and ApplicationInfo.FLAG_DEBUGGABLE != 0) return false
        val number = if (Build.VERSION.SDK_INT >= 28) candidate.longVersionCode else candidate.versionCode.toLong()
        return update.accepts(BuildConfig.VERSION_CODE, candidate.packageName, number, candidate.versionName,
            signers(installed), signers(candidate))
    }

    private object Discard : java.io.OutputStream() {
        override fun write(b: Int) = Unit
        override fun write(b: ByteArray, off: Int, len: Int) = Unit
    }

    companion object {
        private val client by lazy {
            OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
                .connectTimeout(12, TimeUnit.SECONDS).readTimeout(40, TimeUnit.SECONDS)
                .callTimeout(5, TimeUnit.MINUTES).build()
        }
    }
}
