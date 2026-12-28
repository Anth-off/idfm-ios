package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import java.time.Instant

@Serializable
data class SyncRecord(
    val kind: String,
    val id: String,
    val updatedAt: Long,
    val deleted: Boolean = false,
    val data: String? = null,
) {
    val key: String get() = "$kind/$id"
}

@Serializable
data class SyncPage(val items: List<SyncRecord>, val cursor: Long, val more: Boolean)

/** Le format partagé avec SyncCoding sur iPhone utilise des dates ISO, y compris les arrêts et validations. */
object AccountWire {
    val format = Json(Http.json) { encodeDefaults = true }
    private val fields = setOf("date", "start", "end", "arrival", "plannedArrival", "validations")

    private fun dates(value: JsonElement, outgoing: Boolean, field: String = ""): JsonElement = when (value) {
        is JsonObject -> JsonObject(value.mapValues { (name, entry) -> dates(entry, outgoing, name) })
        is JsonArray -> JsonArray(value.map { dates(it, outgoing, field) })
        is JsonPrimitive -> when {
            field !in fields || value is JsonNull -> value
            outgoing -> JsonPrimitive(Instant.ofEpochMilli(kotlin.math.round(value.double * 1000).toLong()).toString())
            value.isString -> JsonPrimitive(Instant.parse(value.content).toEpochMilli() / 1000.0)
            else -> JsonPrimitive(value.double + 978307200.0)
        }
    }

    fun trip(value: TripRecord): String = dates(format.encodeToJsonElement(value), true).toString()
    fun trip(text: String): TripRecord = format.decodeFromJsonElement(dates(format.parseToJsonElement(text), false))
    fun validation(value: NavigoValidation): String = dates(
        format.encodeToJsonElement(value.copy(coordinate = null, accuracy = null)), true,
    ).toString()
    fun validation(text: String): NavigoValidation =
        format.decodeFromJsonElement(dates(format.parseToJsonElement(text), false))

    /** Une modification faite pendant l'appel réseau demeure à envoyer. */
    fun accept(remote: SyncRecord, pending: SyncRecord?): Boolean =
        pending == null || (remote.key == pending.key && remote.updatedAt >= pending.updatedAt)
}
