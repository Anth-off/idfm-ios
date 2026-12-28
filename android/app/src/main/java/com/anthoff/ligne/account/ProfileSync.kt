package com.anthoff.ligne.account

import com.anthoff.ligne.AppModel
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import com.anthoff.ligne.core.*
import com.anthoff.ligne.data.FavoritePlace
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.*

/** La file hors ligne et le curseur sont propres au compte. Aucun envoi de l'historique du profil invité. */
internal class ProfileSync(private val model: AppModel) {
    private val format = AccountWire.format
    private val store = model.store
    private val outbox = mutableMapOf<String, SyncRecord>()
    private val passes = mutableMapOf<String, NavigoValidation>()
    var revision by androidx.compose.runtime.mutableIntStateOf(0)
        private set
    private var before: Map<String, Any>

    init {
        store.string("sync.envois")?.let { text ->
            runCatching { outbox.putAll(format.decodeFromString<Map<String, SyncRecord>>(text)) }
        }
        store.string("sync.validations")?.let { text ->
            runCatching { passes.putAll(format.decodeFromString<Map<String, NavigoValidation>>(text)) }
        }
        before = snapshot()
    }

    private fun savePasses() {
        store.setString("sync.validations", format.encodeToString(passes))
        revision++
    }

    fun saveValidation(value: NavigoValidation, remove: Boolean) {
        val key = passes.entries.firstOrNull { it.value.date == value.date }?.key ?: value.id
        if (remove) passes.entries.removeAll { kotlin.math.abs(it.value.date - value.date) < 5 }
        else passes[key] = value
        savePasses()
        if (model.account.connected) track()
    }

    private fun snapshot() = buildMap<String, Any> {
        model.home?.let { put("place/home", it) }
        model.work?.let { put("place/work", it) }
        model.favorites.forEach { put("favorite/" + it.id, it) }
        model.history.trips.forEach { put("trip/" + it.id, it) }
        passes.forEach { (id, value) -> put("validation/" + id, value) }
        model.preferences.values.forEach { (key, value) -> put("setting/" + key, value) }
    }

    private fun save() = store.setString("sync.envois", format.encodeToString(outbox))

    fun track(): Boolean {
        val after = snapshot()
        if (after == before) return false
        for (key in before.keys + after.keys) {
            val value = after[key]
            if (value == before[key]) continue
            val data = when (value) {
                is FavoritePlace -> format.encodeToString(value)
                is Place -> format.encodeToString(value)
                is TripRecord -> AccountWire.trip(value)
                is NavigoValidation -> AccountWire.validation(value)
                is String -> value
                else -> null
            }
            val time = maxOf(System.currentTimeMillis(), (outbox[key]?.updatedAt ?: 0L) + 1)
            outbox[key] = SyncRecord(key.substringBefore('/'), key.substringAfter('/'), time, value == null, data)
        }
        before = after
        save()
        return true
    }

    // Les deux appareils peuvent enregistrer le même passage avec quelques secondes d'écart.
    // Conserver les clés de synchronisation d'origine, réunir uniquement la lecture du journal.
    fun validations() = NavigoSignals.distinct(passes.values)

    suspend fun exchange(send: suspend (String) -> String) {
        track()
        var cursor = store.string("sync.curseur")?.toLongOrNull() ?: 0L
        do {
            val batch = outbox.values.take(24)
            val payload = buildJsonObject {
                put("since", cursor)
                put("items", format.encodeToJsonElement(batch))
            }
            val page = format.decodeFromString<SyncPage>(send(payload.toString()))
            track()
            merge(page.items)
            for (record in batch) if (outbox[record.key] == record) outbox.remove(record.key)
            save()
            require(!page.more || page.cursor > cursor)
            cursor = page.cursor
            store.setString("sync.curseur", cursor.toString())
        } while (page.more || outbox.isNotEmpty())
    }

    private fun merge(rows: List<SyncRecord>) {
        if (rows.isEmpty()) return
        val favorites = model.favorites.associateBy { it.id }.toMutableMap()
        val trips = model.history.trips.associateBy { it.id }.toMutableMap()
        for (row in rows) {
            if (!AccountWire.accept(row, outbox[row.key])) continue
            val data = if (row.deleted) null else row.data ?: continue
            // Une ancienne version illisible ne doit ni effacer la copie locale ni bloquer les autres éléments.
            runCatching {
                when (row.kind) {
                    "place" -> {
                        val place = data?.let { format.decodeFromString<Place>(it) }
                        if (row.id == "home") model.home = place
                        if (row.id == "work") model.work = place
                    }
                    "favorite" -> if (data == null) favorites.remove(row.id) else {
                        val value = format.decodeFromString<FavoritePlace>(data)
                        if (value.id == row.id) favorites[row.id] = value
                    }
                    "trip" -> if (data == null) trips.remove(row.id) else {
                        val value = AccountWire.trip(data)
                        if (value.id == row.id) trips[row.id] = value
                    }
                    "validation" -> if (data == null) passes.remove(row.id) else {
                        val remote = AccountWire.validation(data)
                        val local = passes[row.id]
                        passes[row.id] = remote.copy(coordinate = local?.coordinate, accuracy = local?.accuracy)
                    }
                    "setting" -> model.preferences.receive(row.id, data)
                    else -> Unit
                }
                outbox.remove(row.key)
            }
        }
        model.receiveFavorites(favorites.values.toList())
        model.history.merge(trips.values.toList())
        savePasses()
        before = snapshot()
    }
}
