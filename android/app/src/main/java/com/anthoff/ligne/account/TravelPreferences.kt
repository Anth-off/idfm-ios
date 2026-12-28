package com.anthoff.ligne.account

import androidx.compose.runtime.*
import com.anthoff.ligne.core.TransportPass
import com.anthoff.ligne.data.Store
import kotlinx.serialization.json.*

/** Comme sur iPhone, on échange les réglages de voyage. Les permissions restent propres au téléphone. */
class TravelPreferences(private val store: Store) {
    private val keys = setOf("pass", "reduced", "senderName", "alerts", "departureReminder", "weekendWorks", "strikes")
    var values by mutableStateOf(keys.mapNotNull { key ->
        store.string("tarif.$key")?.let { raw ->
            key to if (key == "pass") JsonPrimitive(raw.trim('"')).toString() else raw
        }
    }.toMap())
        private set

    fun receive(key: String, data: String?) {
        if (key !in keys) return
        if (data != null) {
            val value = Json.parseToJsonElement(data) as? JsonPrimitive ?: return
            if (key == "pass" || key == "senderName") {
                if (!value.isString) return
            } else if (data != "true" && data != "false") return
        }
        values = if (data == null) values - key else values + (key to data)
        store.setString("tarif.$key", data)
    }

    val pass get() = TransportPass.entries.firstOrNull { it.name == values["pass"]?.trim('"') } ?: TransportPass.libertePlus
    val reduced get() = flag("reduced", false)
    val sender get() = values["senderName"]?.let { Json.parseToJsonElement(it).jsonPrimitive.content }.orEmpty()
    fun flag(key: String, default: Boolean) = values[key]?.toBooleanStrictOrNull() ?: default
    fun set(key: String, value: String) = receive(key, JsonPrimitive(value).toString())
    fun set(key: String, value: Boolean) = receive(key, value.toString())
}
