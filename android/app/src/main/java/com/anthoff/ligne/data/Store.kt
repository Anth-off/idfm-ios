package com.anthoff.ligne.data

import android.content.Context
import android.content.SharedPreferences
import com.anthoff.ligne.core.Http
import kotlinx.serialization.KSerializer

/** Ce que l'app garde sur le téléphone (lieux, favoris, réglages), en JSON dans les préférences. */
class Store(context: Context, suffix: String = "") {
    val prefs: SharedPreferences = context.getSharedPreferences("ligne" + suffix, Context.MODE_PRIVATE)

    fun <T> load(key: String, serializer: KSerializer<T>): T? {
        val text = prefs.getString(key, null) ?: return null
        return runCatching { Http.json.decodeFromString(serializer, text) }.getOrNull()
    }

    fun <T> save(key: String, value: T?, serializer: KSerializer<T>) {
        prefs.edit().apply {
            if (value == null) remove(key) else putString(key, Http.json.encodeToString(serializer, value))
        }.apply()
    }

    fun bool(key: String, default: Boolean = false) = prefs.getBoolean(key, default)
    fun setBool(key: String, value: Boolean) = prefs.edit().putBoolean(key, value).apply()
    fun string(key: String): String? = prefs.getString(key, null)
    fun setString(key: String, value: String?) = prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
}
