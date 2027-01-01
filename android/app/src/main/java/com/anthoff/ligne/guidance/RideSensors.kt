package com.anthoff.ligne.guidance

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.anthoff.ligne.core.*
import com.anthoff.ligne.core.TripProgress.Phase
import com.anthoff.ligne.location.Fix

/** Une seule session, sur le fil principal comme le guidage. Les mesures brutes restent en mémoire hors enregistrement explicite. */
internal class RideSensors(private val context: Context, private val diagnostics: RideDiagnostics) : SensorEventListener {
    private val manager = context.getSystemService(SensorManager::class.java)
    private var detector = TrainMotionDetector()
    private val platformArrival = PlatformArrival()
    private val tunnel = MetroTunnel()
    private var regional = RegionalPlatforms()
    var regionalState: StopState? = null
        private set
    private var frozenOrigin: String? = null
    val metroState get() = tunnel.state
    val metroSegment get() = tunnel.segment
    private var observer = RideObserver()
    private var stations = StationFixTracker()
    private val matrix = FloatArray(9)
    private var attitudeAt = 0L
    private var turn = 0.0
    private var sampleAt = Date.distantPast
    private var previous: Fix? = null
    private var movingFix: Fix? = null
    private var correctedAt = Date.distantPast
    private var lastStop = Date.distantPast
    private var lastStep = Date.distantPast
    private var walkingSince = Date.distantPast
    private var legID: String? = null

    val stepsAllowed get() = Build.VERSION.SDK_INT < 29 ||
        ContextCompat.checkSelfPermission(context, Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED

    fun recording(enabled: Boolean) {
        manager.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)?.let {
            if (enabled) manager.registerListener(this, it, 20_000)
            else manager.unregisterListener(this, it)
        }
        if (enabled && stepsAllowed) manager.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR)?.let {
            runCatching { manager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL) }
        }
    }

    fun start() {
        val attitude = manager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: manager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        val acceleration = manager.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
        fun listen(sensor: Sensor?, period: Int = 20_000): Boolean =
            sensor != null && manager.registerListener(this, sensor, period)
        listen(attitude)
        listen(acceleration)
        listen(manager.getDefaultSensor(Sensor.TYPE_GYROSCOPE))
        listen(manager.getDefaultSensor(Sensor.TYPE_PRESSURE), 100_000)
        if (stepsAllowed) runCatching { listen(manager.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR)) }
    }

    fun stop() = manager.unregisterListener(this)

    fun walkingSeconds(now: Date) = if (now - lastStep < 2) now - walkingSince else 0.0
    fun recentPush(now: Date) = if (now - lastStep >= 3 && now - sampleAt <= 2 && !detector.isUserActive)
        detector.recentPush(now) else null
    fun motion(now: Date) = if (now - sampleAt <= 2 && !detector.isUserActive && now - lastStep >= 2)
        detector.phase else TrainMotionPhase.unknown
    val motionSince get() = detector.phaseStart

    fun measuredSpeed(fix: Fix?): Double? = fix?.takeIf {
        it.at == movingFix?.at && (it.speedAccuracy ?: 0.0) <= 5.0
    }?.speed

    fun dockedStop(leg: Leg, now: Date): StopTime? {
        val since = observer.dockedSince ?: return null
        if (now - since !in 0.0..<180.0) return null
        return observer.dockedStop(leg)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onSensorChanged(event: SensorEvent) {
        val age = SystemClock.elapsedRealtimeNanos() - event.timestamp
        if (age !in -100_000_000L..3_000_000_000L) return
        val at = Date.ofMillis(System.currentTimeMillis() - age / 1_000_000L)
        val v = event.values
        if (diagnostics.active) diagnostics.sensor(event.sensor.type, v, event.timestamp)
        when (event.sensor.type) {
            Sensor.TYPE_GAME_ROTATION_VECTOR, Sensor.TYPE_ROTATION_VECTOR -> {
                SensorManager.getRotationMatrixFromVector(matrix, v)
                attitudeAt = event.timestamp
            }
            Sensor.TYPE_GYROSCOPE -> turn = v.vector().norm
            Sensor.TYPE_PRESSURE -> detector.addPressure(v[0].toDouble(), at)
            Sensor.TYPE_STEP_DETECTOR -> {
                if (at - lastStep > 2) walkingSince = at
                lastStep = at
                detector.userIsWalking(at)
            }
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                if (attitudeAt == 0L || event.timestamp - attitudeAt !in -200_000_000L..500_000_000L) return
                val acceleration = v.vector()
                val gravity = Vector3(matrix[6].toDouble(), matrix[7].toDouble(), matrix[8].toDouble())
                detector.addWorld(acceleration, MotionFrame.world(acceleration, matrix), turn, gravity, at)
                sampleAt = at
            }
        }
    }

    private fun FloatArray.vector() = Vector3(this[0].toDouble(), this[1].toDouble(), this[2].toDouble())

    fun reset() {
        tunnel.reset()
        regional = RegionalPlatforms()
        regionalState = null
        frozenOrigin = null
        platformArrival.reset()
        detector = TrainMotionDetector()
        observer = RideObserver()
        stations = StationFixTracker()
        sampleAt = Date.distantPast
        previous = null
        movingFix = null
        correctedAt = Date.distantPast
        lastStop = Date.distantPast
        legID = null
    }

    fun correct(leg: Leg, index: Int, now: Date) {
        reset()
        legID = leg.id
        correctedAt = now
        tunnel.confirm(leg, index, now)
        if (index > 0) regional.confirm(leg, index, now)
        stations.set(index, leg.id, now)
        observer.sync(leg.id, index, null, now)
        detector.assume(TrainMotionPhase.stopped, now)
    }

    fun boarded(leg: Leg, now: Date, frozen: Boolean = false) {
        reset()
        legID = leg.id
        if (frozen) frozenOrigin = leg.id
        observer.sync(leg.id, 0, now)
        detector.assume(TrainMotionPhase.moving, now)
    }

    /** Le GPS récent et précis prime. Dans un tunnel, le dernier point fiable peut encore contredire un faux arrêt. */
    fun refine(route: Journey, progress: TripProgress, fix: Fix?, now: Date, boarded: MutableSet<String>): Journey {
        regionalState = null
        val riding = progress.phase == Phase.riding
        val leg = (if (riding) progress.leg else progress.nextTransitLeg) ?: return route
        val index = route.legs.indexOfFirst { it.id == leg.id }
        if (index < 0 || leg.stops.size < 2) return route
        if (legID != null && legID != leg.id) reset()
        legID = leg.id
        detector.settings = TrainMotionDetector.Settings.forMode(leg.line?.mode)
        // Ne pas effacer un recalage avec la dernière mesure reçue avant le geste.
        val fresh = fix?.takeIf {
            now - it.at in 0.0..14.0 && it.accuracy in 0.0..65.0 &&
                StationGuidance.afterCorrection(it.at, it.accuracy, it.speedAccuracy, correctedAt)
        }
        // Après un départ détecté par poussée, un zéro figé au quai ne contredit pas la montée.
        val regionalRide = leg.line?.mode == TransitMode.rer || leg.line?.mode == TransitMode.train
        if (fresh != null && frozenOrigin == leg.id &&
            ((fresh.speed ?: 0.0) >= 2 && !regionalRide || now - leg.departure >= 90 ||
                (leg.boardingStop?.coordinate?.distance(fresh.coordinate) ?: 0.0) > 110)
        ) frozenOrigin = null
        if (fresh != null && fresh.at != previous?.at && (frozenOrigin == null || (fresh.speed ?: 0.0) >= 2)) {
            val speed = fresh.speed
            val last = previous
            previous = fresh
            if (speed != null) {
                val frozen = last != null && FrozenFix.isFrozen(last.coordinate, fresh.coordinate, speed, fresh.course ?: -1.0)
                // Avant la montée en train, BoardingGuard vérifie la progression de plusieurs
                // points. Une vitesse isolée ne doit pas aussi créer un départ inertiel.
                if (!regionalRide || leg.id in boarded || speed < 1) {
                    detector.addGpsSpeed(speed, frozen, fresh.at, fresh.speedAccuracy)
                }
                if (!frozen) movingFix = fresh
            }
        }
        val events = detector.drainEvents()
        if (riding && leg.line?.mode == TransitMode.metro && leg.id in boarded) {
            val point = fix?.takeIf { StationGuidance.afterCorrection(it.at, it.accuracy, it.speedAccuracy, correctedAt) }
            val result = tunnel.update(route, index, now, point?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) },
                measuredSpeed(fresh), detector.recentPush(now),
                motion(now), now - lastStep < 2)
            if (result != null) {
                // Ne pas prolonger simultanément le même tronçon sur la seule foi de l'accéléromètre.
                if (observer.legID != null) observer = RideObserver()
                return result
            }
        } else tunnel.reset()
        if (riding && leg.id in boarded && (leg.line?.mode == TransitMode.rer || leg.line?.mode == TransitMode.train)) {
            // Une bonne précision Wi-Fi ne donne pas une vitesse. Garder les mesures successives
            // du quai tant qu'aucune vitesse GPS exploitable ne prend le relais.
            if (measuredSpeed(fresh) != null || fresh?.speed != null && fresh.accuracy <= 35 && !regional.justLeft(now))
                regional = RegionalPlatforms()
            else {
                val state = regional.update(leg, now,
                    fix?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) }, motion(now), motionSince, recentPush(now))
                regionalState = state
                val stop = state?.stop?.let { s -> leg.stops.indexOfFirst { it.id == s.id } } ?: -1
                if (state is StopState.Docked) {
                    if (observer.dockedStop(leg)?.id != state.s.id) {
                        observer.sync(leg.id, stop, null, now)
                        stations.set(stop, leg.id, now)
                        return route.arrived(index, stop, now)
                    }
                    return if (leg.stops[stop].departure <= now) route.departed(index, stop, now + 10) else route
                }
                if (state is StopState.Departing && observer.dockedSince != null) {
                    observer.sync(leg.id, stop, now)
                    return route.departed(index, stop, now)
                }
                if (state != null) return route
            }
        }
        if (platformArrival.reached(progress, now, fresh?.let { Stillness.Fix(it.coordinate, it.accuracy, it.at) },
                fresh?.speed, motion(now))) {
            boarded += leg.id
            return route.alightedManually(index, now)
        }
        if (fresh != null && movingFix?.at == fresh.at && (fresh.speedAccuracy ?: 0.0) <= 5.0) {
            if (observer.legID != null) observer = RideObserver()
            val shortMetro = leg.line?.mode == TransitMode.metro && leg.stops.size == 2
            if (riding && !shortMetro && Alighting.byGPS(leg, route.legs.getOrNull(index + 1), fresh.coordinate, fresh.speed, now)) {
                boarded += leg.id
                return route.alightedManually(index, now)
            }
            return route
        }
        var result = route
        var aboard = riding
        fun apply(update: RideObserver.Update?) {
            if (update == null) return
            if (update is RideObserver.Update.Departed && update.at <= now) {
                aboard = true
                boarded += leg.id
            }
            result = result.applying(update)
        }
        if (riding && fresh != null) {
            val station = stations.observe(fresh.coordinate, fresh.accuracy, fresh.at, route, index, now)
            // Une position réseau isolée près du terminus ne suffit jamais à terminer la section.
            if (station != null && station.stopIndex < leg.stops.lastIndex) {
                observer.sync(leg.id, station.stopIndex, null, station.at)
                apply(station)
            }
        }
        if (now - sampleAt > 2) return result
        for (event in events) {
            val gps = movingFix
            val conflict = gps != null && (gps.speed ?: 0.0) >= 3 &&
                if (event.kind == TrainMotionEvent.Kind.stopped) {
                    !SensorStopCheck.gpsAllowsStop(leg, gps.coordinate, gps.accuracy, gps.speed!!, gps.at, event.at)
                } else {
                    observer.dockedSince == null && event.at < gps.at + 30 && lastStop <= gps.at
                }
            if (event.kind == TrainMotionEvent.Kind.stopped) lastStop = event.at
            if (conflict) {
                if (!aboard) continue
                observer.noteIgnoredStop(leg)
                if (event.kind == TrainMotionEvent.Kind.stopped) continue
            }
            apply(observer.handle(event, result, index, aboard))
        }
        val walking = now - lastStep < 2
        val measuring = !detector.isUserActive && !walking
        apply(observer.tick(now, result, index, aboard, if (measuring) detector.phase else TrainMotionPhase.unknown,
            if (measuring) detector.push >= detector.threshold else null))
        val docked = observer.station.takeIf { observer.dockedSince != null }
        if (aboard && walking && Alighting.byWalking(result.legs[index], docked, detector.phase, now - walkingSince, now)) {
            boarded += leg.id
            return result.alightedManually(index, now)
        }
        return result
    }
}
