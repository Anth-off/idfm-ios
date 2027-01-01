package com.anthoff.ligne.guidance

import android.hardware.Sensor
import android.hardware.SensorManager
import android.os.BatteryManager
import android.os.PowerManager
import android.os.SystemClock
import androidx.compose.runtime.*
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.location.Fix
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.t
import kotlinx.serialization.json.*
import java.util.UUID

/** Même chronologie que l'enregistreur iPhone. Les événements et les mesures utilisent
 * l'horloge monotone du téléphone, même si l'heure système change pendant le trajet. */
internal class RideDiagnostics(private val model: AppModel, private val session: GuidanceSession) {
    private val archive = model.archive
    var id by mutableStateOf<String?>(null)
        private set
    val active get() = id != null
    var automatic by mutableStateOf(false)
        private set
    var ground by mutableStateOf(Calibration(null, 0, Ground.waiting, RecordingSetup()))
        private set
    var lastLabel by mutableStateOf("")
        private set
    var labels by mutableIntStateOf(0)
        private set
    var bytes by mutableLongStateOf(0)
        private set
    var seconds by mutableIntStateOf(0)
        private set
    private var undo by mutableStateOf<CalibrationUndo?>(null)
    val canUndo get() = undo?.available(elapsed()) == true
    private var start = 0L
    private var wall = Date.distantPast
    private var part = 0
    private var last = 0.0
    private var checkpoint = 0.0
    private var background = false
    private var lastOrientation = -1.0
    private var lastBattery = -60.0
    private var previousFix: Date? = null
    private var steps = 0
    private val buffer = StringBuilder()
    private var written = 0L
    private var gyro = FloatArray(3)
    private var field: FloatArray? = null
    private var pressure: Float? = null
    private var lastState: JsonObject? = null
    private var milestone: String? = null
    private fun elapsed(at: Long = SystemClock.elapsedRealtimeNanos()) = (at - start) / 1e9
    private fun value(x: Double) = kotlin.math.round(x * 10000.0) / 10000.0

    fun suggested(): Calibration {
        val setup = model.store.load("mesures.place", RecordingSetup.serializer()) ?: RecordingSetup()
        val initial = Calibration.suggested(session.journey, session.progress, session.now, setup)
        val stop = session.stopState.stop
        val index = initial.leg?.stops?.indexOfFirst { it.id == stop?.id } ?: -1
        return if (index >= 0 && session.stopState is StopState.Docked) initial.copy(index = index, ground = Ground.stopped)
            else initial
    }

    private fun stop(value: StopTime) = buildJsonObject {
        put("id", value.id)
        put("nom", value.name)
        value.coordinate?.let { put("lat", it.latitude); put("lon", it.longitude) }
    }

    fun begin(chosen: Calibration, upload: Boolean) {
        if (active || !BuildConfig.PASS_PREVIEW || session.hasArrived) return
        val now = Date.now()
        val journey = session.journey
        wall = now
        id = UUID.randomUUID().toString()
        automatic = upload && model.account.connected && !session.isDemo
        start = SystemClock.elapsedRealtimeNanos()
        ground = chosen
        model.store.save("mesures.place", chosen.setup.copy(note = ""), RecordingSetup.serializer())
        part = 0
        labels = 0
        seconds = 0
        steps = 0
        written = 0
        last = 0.0
        checkpoint = 0.0
        lastOrientation = -1.0
        lastBattery = -60.0
        previousFix = null
        pressure = null
        field = null
        gyro = FloatArray(3)
        milestone = null
        lastState = null
        undo = null
        buffer.clear()
        val manager = model.app.getSystemService(SensorManager::class.java)
        fun has(type: Int) = !session.isDemo && manager.getDefaultSensor(type) != null
        val header = buildJsonObject {
            put("id", id)
            put("v", 1)
            put("debut", now.instant.toString())
            put("debutEpoch", now.seconds)
            put("fuseau", java.time.ZoneId.systemDefault().id)
            put("appareil", "Android " + android.os.Build.MODEL)
            put("android", android.os.Build.VERSION.RELEASE)
            put("app", BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")")
            put("simulation", session.isDemo)
            put("titre", journey.lines.map { it.displayName }.joinToString(" → ").ifBlank { t("À pied") })
            put("setup", chosen.setup.json())
            put("verite", chosen.ground.code)
            chosen.station?.let { put("gare", stop(it)) }
            putJsonObject("capteurs") {
                put("mouvement", has(Sensor.TYPE_LINEAR_ACCELERATION))
                put("magnetometre", has(Sensor.TYPE_MAGNETIC_FIELD))
                put("barometre", has(Sensor.TYPE_PRESSURE))
                put("podometre", has(Sensor.TYPE_STEP_DETECTOR) && session.stepsAllowed)
                put("activite", false)
            }
            putJsonArray("trajet") {
                for (leg in journey.legs) addJsonObject {
                    put("id", leg.id)
                    put("type", leg.kind.name)
                    put("depart", leg.departure - now)
                    put("arrivee", leg.arrival - now)
                    put("tempsReel", leg.isRealtime)
                    leg.vehicleJourneyID?.let { put("course", it) }
                    com.anthoff.ligne.core.RailMission.code(leg)?.let { put("mission", it) }
                    leg.line?.let { line ->
                        putJsonObject("ligne") {
                            put("id", line.id.orEmpty())
                            put("code", line.code)
                            put("mode", line.mode.name)
                            put("nom", line.displayName)
                            put("direction", line.direction)
                            put("reseau", line.network.orEmpty())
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
                    putJsonArray("trace") {
                        leg.path.forEach { point -> addJsonArray { add(point.latitude); add(point.longitude) } }
                    }
                }
            }
        }
        buffer.appendLine("h $header")
        session.recordingChanged(true)
        sample(session.progress, if (session.isDemo) null else model.location.fix, session.motion, session.stopState)
        label("debut", t("Enregistrement lancé"))
    }

    fun sensor(type: Int, v: FloatArray, at: Long) {
        if (!active || session.isDemo || v.any { !it.isFinite() }) return
        val time = value(elapsed(at))
        if (time < 0) return
        when (type) {
            Sensor.TYPE_GYROSCOPE -> v.copyInto(gyro, endIndex = 3)
            Sensor.TYPE_MAGNETIC_FIELD -> field = v.copyOf(3)
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                buffer.append("m ").append(time)
                for (i in 0..2) buffer.append(' ').append(value(v[i] / 9.80665))
                for (n in gyro) buffer.append(' ').append(value(n.toDouble()))
                field?.let { for (n in it) buffer.append(' ').append(value(n.toDouble())) }
                buffer.appendLine()
            }
            Sensor.TYPE_GAME_ROTATION_VECTOR, Sensor.TYPE_ROTATION_VECTOR -> if (time - lastOrientation >= 0.2) {
                lastOrientation = time
                val matrix = FloatArray(9)
                SensorManager.getRotationMatrixFromVector(matrix, v)
                val angles = SensorManager.getOrientation(matrix, FloatArray(3))
                buffer.append("o ").append(time)
                for (i in 6..8) buffer.append(' ').append(value(-matrix[i].toDouble()))
                for (i in 2 downTo 0) buffer.append(' ').append(value(angles[i].toDouble()))
                buffer.appendLine()
            }
            Sensor.TYPE_PRESSURE -> if (v[0] > 0) {
                val origin = pressure ?: v[0].also { pressure = it }
                val altitude = SensorManager.getAltitude(origin, v[0])
                buffer.appendLine("p $time ${v[0]} $altitude")
            }
            Sensor.TYPE_STEP_DETECTOR -> {
                buffer.appendLine("s $time ${++steps} -1 -1 -1 -1")
                buffer.appendLine("a $time marche 2")
            }
        }
        if (buffer.length >= 3_000_000) flush()
    }

    fun sample(p: TripProgress, fix: Fix?, motion: TrainMotionPhase, stop: StopState) {
        if (!active) return
        val time = value(elapsed())
        seconds = time.toInt()
        bytes = written + buffer.length
        if (fix != null && previousFix != fix.at && fix.at >= wall - 2) {
            previousFix = fix.at
            val point = fix.coordinate
            buffer.appendLine("g ${value(fix.at - wall)} ${point.latitude} ${point.longitude} ${fix.accuracy} ${fix.speed ?: -1} ${fix.speedAccuracy ?: -1} ${fix.course ?: -1} ${fix.courseAccuracy ?: -1} ${fix.altitude ?: -1} ${fix.verticalAccuracy ?: -1}")
        }
        val state = buildJsonObject {
            put("phase", p.phase.name)
            put("quai", stop.key)
            put("frac", p.legFraction)
            put("fracTrajet", p.journeyFraction)
            put("reste", p.remaining)
            put("finEtape", p.legEnd - wall)
            p.nextStop?.let { put("arriveeProchain", it.arrival - wall) }
            p.nextTransitLeg?.let { put("departLigne", it.departure - wall) }
            put("alerteDescente", session.approachingExit)
            put("posEst", p.positionIsEstimated)
            put("capteurs", motion.name)
            put("gpsPerdu", fix == null || (p.phase == TripProgress.Phase.riding && !session.hasVehicleFix(fix)))
            put("aBord", session.isConfirmed)
            put("economie", session.gpsSaving)
            p.legIndex?.let { put("section", it) }
            p.leg?.line?.let { put("ligne", it.code); put("mode", it.mode.name) }
            p.leg?.let { ride ->
                com.anthoff.ligne.core.RailMission.code(ride)?.let {
                    put("mission", it)
                    put("nombreArrets", ride.stops.size)
                }
            }
            p.nextStop?.let { put("prochain", it.id); put("prochainNom", it.name) }
            p.stopsRemaining?.let { put("arretsRestants", it) }
            p.position?.let { point -> putJsonArray("pos") { add(point.latitude); add(point.longitude) } }
            p.speed?.let { put("vitesse", it) }
        }
        lastState = state
        buffer.appendLine("e $time $state")
        val key = "${p.phase.name} ${p.legIndex} ${stop.key} ${p.stopsRemaining} ${motion.name}"
        if (milestone != key) {
            milestone = key
            buffer.appendLine("j $time $key")
        }
        if (time - lastBattery >= 60) {
            val battery = model.app.getSystemService(BatteryManager::class.java)
            val power = model.app.getSystemService(PowerManager::class.java)
            val percent = battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            val level = if (percent in 0..100) percent / 100.0 else -1.0
            val heat = if (android.os.Build.VERSION.SDK_INT >= 29) power.currentThermalStatus else -1
            buffer.appendLine("b $time ${value(Date.now() - wall)} $level ${if (battery.isCharging) 2 else 1} ${if (power.isPowerSaveMode) 1 else 0} $heat")
            lastBattery = time
        }
        if (time - last >= (if (background) 60 else 300)) flush()
        else if (time - checkpoint >= 20) backup()
    }

    fun routeChanged() {
        if (!active) return
        ground = ground.refreshed(session.journey)
        undo = undo?.let { it.copy(before = it.before.refreshed(session.journey)) }
    }

    fun mark(code: String, text: String, index: Int? = null, reason: String? = null, section: Leg? = null) {
        if (!active) return
        val actual = if (code == "gare" && ground.ground in listOf(Ground.moving, Ground.between)) "quai" else code
        val before = ground
        ground = if (code == "gare" && section != null && index != null) {
            val current = session.journey.transitLegs.firstOrNull { it.id == section.id } ?: return
            val station = section.stops.getOrNull(index) ?: return
            val rank = current.stops.indexOfFirst { it.id == station.id }
            if (rank < 0) return
            before.atStation(current, rank)
        } else before.step(actual, session.journey, index)
        val snapshot = if (actual == "erreur") null else CalibrationUndo(before, labels, elapsed())
        label(actual, text, reason)
        undo = snapshot
    }

    fun undo() {
        val action = undo?.takeIf { it.available(elapsed()) } ?: return
        ground = action.before
        label("annule", t("Dernier repère annulé"), cancelled = action.label)
    }

    fun changePlace(setup: RecordingSetup) {
        ground = ground.copy(setup = setup)
        model.store.save("mesures.place", setup.copy(note = ""), RecordingSetup.serializer())
        label("place", t("Nouvelle place notée"))
    }

    fun lifecycle(code: String) {
        if (code == "arriere-plan" || code == "premier-plan") background = code == "arriere-plan"
        if (!active) return
        buffer.appendLine("u ${value(elapsed())} $code")
        if (code == "arriere-plan" || code == "nouvel-itineraire") {
            if (elapsed() - last >= 20) flush() else backup()
        }
    }

    fun label(code: String, text: String, reason: String? = null, cancelled: Int? = null) {
        if (!active) return
        undo = null
        val label = ground.label(labels++, code, session.journey, lastState, reason, cancelled)
        val payload = JsonObject(label + ("texte" to JsonPrimitive(text)))
        buffer.appendLine("l ${value(elapsed())} $payload")
        lastLabel = text
        if (code != "fin") backup()
    }

    private fun backup() {
        archive.save(id ?: return, part, buffer.toString(), true, model.account.takeIf { automatic })
        checkpoint = elapsed()
    }

    private fun flush() {
        val key = id ?: return
        if (buffer.isNotEmpty()) archive.save(key, part++, buffer.toString(), false, model.account.takeIf { automatic })
        written += buffer.length
        buffer.clear()
        last = elapsed()
        checkpoint = last
        if (part >= 1000) {
            id = null
            session.recordingChanged(false)
        }
    }

    fun finish(reason: String = "terminé par le voyageur") {
        if (!active) return
        label("fin", t("Enregistrement terminé"), reason)
        flush()
        id = null
        session.recordingChanged(false)
    }
}
