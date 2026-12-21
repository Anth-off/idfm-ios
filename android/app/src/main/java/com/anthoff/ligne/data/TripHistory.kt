package com.anthoff.ligne.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.Http
import com.anthoff.ligne.core.Place
import com.anthoff.ligne.core.TripRecord
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File
import java.util.UUID

/** Un lieu favori : un nom choisi (« Salle de sport », « Chez Maman ») et le lieu. */
@Serializable
data class FavoritePlace(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val place: Place,
)

/** L'historique des trajets guidés, gardé sur le téléphone (un an au plus), comme sur l'iPhone. */
class TripHistory(context: Context, suffix: String = "") {
    private val file = File(context.filesDir, "historique-trajets$suffix.json")
    private val serializer = ListSerializer(TripRecord.serializer())

    var trips by mutableStateOf<List<TripRecord>>(emptyList())
        private set

    init {
        trips = runCatching { Http.json.decodeFromString(serializer, file.readText()) }.getOrNull() ?: emptyList()
        prune()
    }

    /** Du plus récent au plus ancien. */
    val sorted: List<TripRecord> get() = trips.sortedByDescending { it.start }

    /** Le même trajet (guidage repris) remplace l'ancien. */
    fun add(trip: TripRecord) {
        trips = trips.filterNot { it.id == trip.id } + trip
        save()
    }

    fun remove(id: String) {
        trips = trips.filterNot { it.id == id }
        save()
    }

    fun replace(trip: TripRecord) {
        trips = trips.map { if (it.id == trip.id) trip else it }
        save()
    }

    fun clear() {
        trips = emptyList()
        save()
    }

    fun merge(records: List<TripRecord>) {
        trips = records.distinctBy { it.id }.filter { it.start > Date.now() - 366 * 86400.0 }
        save()
    }

    private fun prune() {
        val limit = Date.now() - 366 * 86400.0
        val kept = trips.filter { it.start > limit }
        if (kept.size != trips.size) {
            trips = kept
            save()
        }
    }

    private fun save() {
        runCatching {
            val temp = File(file.parentFile, file.name + ".tmp")
            temp.writeText(Http.json.encodeToString(serializer, trips))
            temp.renameTo(file)
        }
    }
}
