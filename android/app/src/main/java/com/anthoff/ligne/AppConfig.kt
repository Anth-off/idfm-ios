package com.anthoff.ligne

import com.anthoff.ligne.core.nonEmpty

/**
 * Réglages écrits dans l'APK à la compilation (BuildConfig), les mêmes que ceux de l'app iPhone : le relais PRIM et
 * son jeton, le serveur de l'app (info trafic, carte en direct) et le jeton public de la carte. Sans relais : mode démo.
 */
data class AppConfig(
    val proxyURL: String?,
    val proxyToken: String?,
    val accountHost: String?,
    val mapboxToken: String?,
) {
    val hasLiveData: Boolean get() = proxyURL != null

    /** Le serveur de l'app (« https://… »), s'il est configuré. */
    val accountURL: String? get() = accountHost?.let { "https://$it" }

    companion object {
        fun load() = AppConfig(
            proxyURL = BuildConfig.PROXY_HOST.nonEmpty()?.let { "https://$it" },
            proxyToken = BuildConfig.PROXY_TOKEN.nonEmpty(),
            accountHost = BuildConfig.ACCOUNT_HOST.nonEmpty(),
            mapboxToken = BuildConfig.MAPBOX_TOKEN.nonEmpty()?.takeIf { it.startsWith("pk.") },
        )
    }
}
