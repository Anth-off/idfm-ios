package com.anthoff.ligne.guidance

import android.content.Context
import androidx.compose.runtime.*
import com.anthoff.ligne.core.*
import com.anthoff.ligne.account.AndroidAccount
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import java.io.File
import java.util.UUID
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Dossier privé et distinct pour chaque profil, exclu des sauvegardes système. */
internal class RideArchive(context: Context, suffix: String) {
    private val dir = File(context.noBackupFilesDir, "diagnostics$suffix")
    private val serial = Dispatchers.IO.limitedParallelism(1)
    private val writer = CoroutineScope(SupervisorJob() + serial)
    var revision by mutableIntStateOf(0)
        private set
    var failure by mutableStateOf(false)
        private set

    private val journal = File(dir, "dernier-trajet.txt")
    var hasJournal by mutableStateOf(journal.exists())
        private set

    fun log(line: String, reset: Boolean = false) {
        writer.launch {
            val result = runCatching {
                check(dir.isDirectory || dir.mkdirs())
                if (reset) journal.writeText("")
                journal.appendText(line + "\n")
            }
            if (result.isSuccess && !hasJournal) withContext(Dispatchers.Main) { hasJournal = true }
        }
    }

    suspend fun exportJournal(context: Context, uri: android.net.Uri) = withContext(serial) {
        checkNotNull(context.contentResolver.openOutputStream(uri)).use { output ->
            journal.inputStream().use { it.copyTo(output) }
        }
    }

    suspend fun clearJournal() = withContext(serial) {
        check(journal.delete() || !journal.exists())
        withContext(Dispatchers.Main) { hasJournal = false }
    }

    private val transfer = Mutex()
    var uploading by mutableStateOf(false)
        private set
    var deferred by mutableStateOf(false)
        private set
    data class Saved(val id: String, val date: Date, val size: Long, val parts: List<File>,
                     val sent: Int, val automatic: Boolean)

    init {
        // La dernière sauvegarde intermédiaire devient une tranche lisible après une interruption.
        writer.launch {
            for (folder in dir.listFiles().orEmpty()) {
                for (file in folder.listFiles().orEmpty().filter { it.extension == "part" }) {
                    val target = File(folder, file.nameWithoutExtension + ".z")
                    if (!target.exists()) file.renameTo(target) else file.delete()
                }
            }
        }
    }

    fun save(id: String, part: Int, lines: String, checkpoint: Boolean, automatic: AndroidAccount?) {
        writer.launch {
            val written = runCatching {
                val folder = File(dir, id)
                check(folder.isDirectory || folder.mkdirs())
                val stem = part.toString().padStart(4, '0')
                val target = File(folder, stem + if (checkpoint) ".part" else ".z")
                val temp = File(folder, "nouveau")
                val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
                try {
                    DeflaterOutputStream(temp.outputStream().buffered(), deflater).use { it.write(lines.toByteArray()) }
                    if (automatic != null) File(folder, "automatique").createNewFile()
                    check(temp.renameTo(target))
                    if (!checkpoint) File(folder, stem + ".part").delete()
                } finally {
                    deflater.end()
                    temp.delete()
                }
            }
            withContext(Dispatchers.Main) {
                if (written.isFailure) failure = true
                if (!checkpoint) revision++
                if (written.isSuccess && !checkpoint && automatic != null) retry(automatic)
            }
        }
    }

    suspend fun list() = withContext(serial) {
        dir.listFiles().orEmpty().mapNotNull { folder ->
            if (!folder.isDirectory || runCatching { UUID.fromString(folder.name) }.isFailure) return@mapNotNull null
            val parts = folder.listFiles().orEmpty().filter { it.extension == "z" }.sortedBy { it.name }
            val first = parts.firstOrNull() ?: return@mapNotNull null
            Saved(folder.name, Date.ofMillis(first.lastModified()), parts.sumOf { it.length() }, parts,
                sentCount(folder), File(folder, "automatique").exists())
        }.sortedByDescending { it.date }
    }

    private fun sentCount(folder: File): Int =
        runCatching { File(folder, "envoye").readText().toInt() }.getOrDefault(0)

    fun retry(account: AndroidAccount) {
        if (!account.connected) return
        writer.launch {
            transfer.withLock {
                val pending = list().filter { it.automatic && it.sent < it.parts.size }
                if (pending.isEmpty()) return@withLock
                withContext(Dispatchers.Main) { uploading = true }
                val success = runCatching {
                    for (item in pending) sendParts(item, account)
                }.isSuccess
                withContext(Dispatchers.Main) { uploading = false; deferred = !success; revision++ }
            }
        }
    }

    /** Le bilan relit uniquement les en-têtes et repères, sans charger tous les échantillons. */
    data class Summary(val title: String, val date: Date, val duration: Int, val labels: List<Pair<Int, String>>, val reason: String?)
    suspend fun summary(item: Saved) = withContext(serial) {
        var title = ""
        var start = item.date
        var duration = 0
        var reason: String? = null
        val marks = linkedMapOf<Int, Pair<Int, String>>()
        for (file in item.parts) {
            val inflater = Inflater(true)
            try {
                InflaterInputStream(file.inputStream().buffered(), inflater).bufferedReader().useLines { rows ->
                    for (row in rows) {
                        if (row.startsWith("h ")) {
                            val h = Http.json.parseToJsonElement(row.drop(2)).jsonObject
                            title = h["titre"]?.jsonPrimitive?.content.orEmpty()
                            h["debutEpoch"]?.jsonPrimitive?.doubleOrNull?.let { start = Date(it) }
                        }
                        if (!row.startsWith("l ") && !row.startsWith("e ")) continue
                        duration = row.substringAfter(' ').substringBefore(' ').toDoubleOrNull()?.toInt() ?: duration
                        if (!row.startsWith("l ")) continue
                        val label = Http.json.parseToJsonElement(row.substringAfter(' ').substringAfter(' ')).jsonObject
                        val code = label["k"]?.jsonPrimitive?.content ?: continue
                        val index = label["i"]?.jsonPrimitive?.intOrNull ?: continue
                        if (code == "fin") reason = label["raison"]?.jsonPrimitive?.content
                        if (code == "annule") label["annule"]?.jsonPrimitive?.intOrNull?.let { marks.remove(it) }
                        else {
                            val station = label["gare"]?.jsonObject?.get("nom")?.jsonPrimitive?.content
                            val text = label["texte"]?.jsonPrimitive?.content ?: listOfNotNull(code, station).joinToString(" · ")
                            marks[index] = duration to text
                        }
                    }
                }
            } finally { inflater.end() }
        }
        Summary(title, start, duration, marks.values.toList(), reason)
    }

    suspend fun clear(item: Saved? = null) = transfer.withLock {
        withContext(serial) {
            if (item == null) clearJournal()
            val folders = if (item == null) dir.listFiles().orEmpty().toList() else listOf(File(dir, item.id))
            for (folder in folders.filter { it.isDirectory }) {
                folder.listFiles().orEmpty().forEach { check(it.delete() || !it.exists()) }
                check(folder.delete() || !folder.exists())
            }
        }
    }

    suspend fun export(item: Saved, context: Context, uri: android.net.Uri) = withContext(serial) {
        ZipOutputStream(checkNotNull(context.contentResolver.openOutputStream(uri))).use { zip ->
            for (file in item.parts) {
                zip.putNextEntry(ZipEntry(item.id + "/" + file.name))
                file.inputStream().use { it.copyTo(zip) }
                zip.closeEntry()
            }
        }
    }

    suspend fun send(item: Saved, account: AndroidAccount) = transfer.withLock {
        withContext(Dispatchers.IO) { sendParts(item, account, force = true) }
        revision++
    }

    private suspend fun sendParts(item: Saved, account: AndroidAccount, force: Boolean = false) {
        val folder = File(dir, item.id)
        val sent = if (force) 0 else sentCount(folder)
        for ((i, file) in item.parts.withIndex()) {
            currentCoroutineContext().ensureActive()
            check(file.nameWithoutExtension.toInt() == i)
            if (i < sent) continue
            if (withContext(Dispatchers.Main) { com.anthoff.ligne.LigneApplication.model.account !== account }) return
            account.sendRecording(item.id, i, file.readBytes())
            File(folder, "envoye").writeText((i + 1).toString())
        }
    }
}
