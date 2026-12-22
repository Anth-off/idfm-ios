package com.anthoff.ligne.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Petites requêtes vers le serveur de l'app (jeton `X-Ligne-Token`), avec un délai par appel. */
object Net {
    private val jsonType = "application/json".toMediaType()

    /** L'adresse `base` + `path`, avec ces paramètres ; null si `base` est illisible. */
    fun url(base: String, path: String, query: List<Pair<String, String>> = emptyList()): HttpUrl? {
        val builder = base.trimEnd('/').toHttpUrlOrNull()?.newBuilder() ?: return null
        builder.addPathSegments(path.trimStart('/'))
        for ((name, value) in query) builder.addQueryParameter(name, value)
        return builder.build()
    }

    /** Envoie la requête ; renvoie le code HTTP et le corps. Erreur réseau : `TransitError.Network`. */
    suspend fun send(
        url: HttpUrl, method: String = "GET", json: String? = null, token: String? = null,
        timeoutSeconds: Long = 10, headers: Map<String, String> = emptyMap(), binary: ByteArray? = null,
    ): Pair<Int, String> = withContext(Dispatchers.IO) {
        val builder = Request.Builder().url(url).header("Accept", "application/json")
        token?.takeIf { it.isNotEmpty() }?.let { builder.header("X-Ligne-Token", it) }
        for ((name, value) in headers) builder.header(name, value)
        if (binary != null) builder.method(method, binary.toRequestBody("application/octet-stream".toMediaType()))
        else if (json != null) builder.method(method, json.toRequestBody(jsonType)) else if (method != "GET") {
            builder.method(method, ByteArray(0).toRequestBody(null))
        }
        val call = Http.client.newCall(builder.build())
        call.timeout().timeout(timeoutSeconds, TimeUnit.SECONDS)
        try {
            call.execute().use { response -> response.code to (response.body?.string() ?: "") }
        } catch (_: IOException) {
            throw TransitError.Network
        }
    }
}
