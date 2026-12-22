package com.anthoff.ligne.guidance

import android.content.Context
import android.hardware.Sensor
import android.os.SystemClock
import androidx.compose.runtime.*
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.location.Fix
import com.anthoff.ligne.core.*
import com.anthoff.ligne.account.AndroidAccount
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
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

    data class Saved(val id: String, val date: Date, val size: Long, val parts: List<File>)

    fun save(id: String, part: Int, lines: String) {
        writer.launch {
            val written = runCatching {
                val folder = File(dir, id)
                check(folder.isDirectory || folder.mkdirs())
                val target = File(folder, part.toString().padStart(4, '0') + ".z")
                val temp = File(folder, "nouveau")
                val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
                try {
                    DeflaterOutputStream(temp.outputStream().buffered(), deflater).use { it.write(lines.toByteArray()) }
                    check(temp.renameTo(target))
                } finally {
                    deflater.end()
                    temp.delete()
                }
            }
            withContext(Dispatchers.Main) {
                if (written.isFailure) failure = true
                revision++
            }
        }
    }

    suspend fun list() = withContext(serial) {
        dir.listFiles().orEmpty().mapNotNull { folder ->
            if (!folder.isDirectory || runCatching { UUID.fromString(folder.name) }.isFailure) return@mapNotNull null
            val parts = folder.listFiles().orEmpty().filter { it.extension == "z" }.sortedBy { it.name }
            val first = parts.firstOrNull() ?: return@mapNotNull null
            Saved(folder.name, Date.ofMillis(first.lastModified()), parts.sumOf { it.length() }, parts)
        }.sortedByDescending { it.date }
    }

    suspend fun clear(item: Saved? = null) = withContext(serial) {
        val folders = if (item == null) dir.listFiles().orEmpty().toList() else listOf(File(dir, item.id))
        for (folder in folders) {
            folder.listFiles().orEmpty().forEach { check(it.delete() || !it.exists()) }
            check(folder.delete() || !folder.exists())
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

    suspend fun send(item: Saved, account: AndroidAccount) = withContext(Dispatchers.IO) {
        for ((i, file) in item.parts.withIndex()) {
            ensureActive()
            check(file.nameWithoutExtension.toInt() == i)
            account.sendRecording(item.id, i, file.readBytes())
        }
    }
}

/** Format des outils d'analyse iPhone. Les mesures ne quittent pas l'app sans action distincte. */
internal class RideDiagnostics(private val archive: RideArchive) {
    var id by mutableStateOf<String?>(null)
        private set
    val active get() = id != null
    private var start = 0L
    private var part = 0
    private var last = 0.0
    private val buffer = StringBuilder()
    private var gyro = FloatArray(3)
    private var previousFix: Date? = null
    private var labels = 0
    private var pressure: Float? = null
    private fun elapsed(at: Long = SystemClock.elapsedRealtimeNanos()) = (at - start) / 1e9

    private fun stop(value: StopTime) = buildJsonObject {
        put("id", value.id)
        put("nom", value.name)
        value.coordinate?.let { put("lat", it.latitude); put("lon", it.longitude) }
    }

    fun begin(journey: Journey) {
        if (active || !BuildConfig.PASS_PREVIEW) return
        val now = Date.now()
        id = UUID.randomUUID().toString()
        start = SystemClock.elapsedRealtimeNanos()
        part = 0
        labels = 0
        last = 0.0
        previousFix = null
        pressure = null
        val header = buildJsonObject {
            put("id", id)
            put("v", 1)
            put("debut", now.instant.toString())
            put("appareil", "Android")
            put("app", BuildConfig.VERSION_NAME)
            putJsonArray("trajet") {
                for (leg in journey.legs) addJsonObject {
                    put("type", leg.kind.name)
                    leg.line?.let { line ->
                        putJsonObject("ligne") {
                            put("code", line.code)
                            put("mode", line.mode.name)
                            put("nom", line.displayName)
                            put("direction", line.direction)
                        }
                    }
                    putJsonArray("arrets") {
                        leg.stops.forEach { station ->
                            addJsonObject {
                                stop(station).forEach { (name, value) -> put(name, value) }
                                put("arrivee", station.arrival - now)
                                put("depart", station.departure - now)
                            }
                        }
                    }
                }
            }
        }
        buffer.appendLine("h $header")
        label("debut")
    }

    fun sensor(type: Int, v: FloatArray, at: Long) {
        val time = elapsed(at)
        if (time < 0 || !active) return
        when (type) {
            Sensor.TYPE_GYROSCOPE -> v.copyInto(gyro, endIndex = 3)
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                buffer.append("m ").append(time)
                for (i in 0..2) buffer.append(' ').append(v[i] / 9.80665f)
                for (n in gyro) buffer.append(' ').append(n)
                buffer.appendLine()
            }
            Sensor.TYPE_PRESSURE -> {
                val origin = pressure ?: v[0].also { pressure = it }
                val altitude = android.hardware.SensorManager.getAltitude(origin, v[0])
                buffer.appendLine("p $time ${v[0]} $altitude")
            }
            Sensor.TYPE_STEP_DETECTOR -> buffer.appendLine("a $time marche 2")
        }
        if (buffer.length >= 1_000_000) flush()
    }

    fun sample(p: TripProgress, fix: Fix?, motion: TrainMotionPhase, stop: StopState) {
        if (!active) return
        val time = elapsed()
        if (fix != null && previousFix != fix.at) {
            previousFix = fix.at
            val point = fix.coordinate
            buffer.appendLine("g $time ${point.latitude} ${point.longitude} ${fix.accuracy} ${fix.speed ?: -1} ${fix.speedAccuracy ?: -1} ${fix.course ?: -1} -1 - -1")
        }
        val state = buildJsonObject {
            put("phase", p.phase.name)
            put("quai", stop.key)
            put("frac", p.legFraction)
            put("fracTrajet", p.journeyFraction)
            put("reste", p.remaining)
            put("posEst", p.positionIsEstimated)
            put("capteurs", motion.name)
            put("gpsPerdu", fix == null)
            p.legIndex?.let { put("section", it) }
            p.leg?.line?.let { put("ligne", it.code) }
            p.nextStop?.let { put("prochain", it.id); put("prochainNom", it.name) }
            p.stopsRemaining?.let { put("arretsRestants", it) }
            p.position?.let { point -> putJsonArray("pos") { add(point.latitude); add(point.longitude) } }
        }
        buffer.appendLine("e $time $state")
        if (time - last >= 60) flush()
    }

    fun label(kind: String, station: StopTime? = null) {
        if (!active) return
        val event = buildJsonObject {
            put("i", ++labels)
            put("k", kind)
            if (station != null) put("gare", stop(station))
        }
        buffer.appendLine("l ${elapsed()} $event")
    }

    private fun flush() {
        val key = id ?: return
        if (buffer.isNotEmpty()) archive.save(key, part++, buffer.toString())
        buffer.clear()
        last = elapsed()
        if (part >= 999) id = null
    }

    fun finish() {
        if (!active) return
        label("fin")
        flush()
        id = null
    }
}
