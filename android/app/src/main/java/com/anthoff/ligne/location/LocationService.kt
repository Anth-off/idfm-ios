package com.anthoff.ligne.location

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.SystemClock
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.Date
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/** Une position GPS, avec ce que le guidage en utilise. */
data class Fix(
    val coordinate: Coordinate,
    /** Précision horizontale (m). */
    val accuracy: Double,
    /** Vitesse (m/s), si le GPS la donne. */
    val speed: Double?,
    /** Cap (degrés, 0 = nord), si le GPS le donne. */
    val course: Double?,
    val at: Date,
    val speedAccuracy: Double? = null,
    val courseAccuracy: Double? = null,
    val altitude: Double? = null,
    val verticalAccuracy: Double? = null,
)

/**
 * La position du téléphone (Google Play services) : précise pendant le guidage, économe sinon. Comme sur iPhone, elle
 * n'est demandée qu'à l'accueil (départ « Ma position ») et pendant un trajet.
 */
class LocationService(private val context: Context) {
    var fix by mutableStateOf<Fix?>(null)
        private set
    var isAuthorized by mutableStateOf(false)
        private set
    /** Refusée par le voyageur (on ne redemande plus, on propose de choisir un départ). */
    var isDenied by mutableStateOf(false)

    val coordinate: Coordinate? get() = fix?.takeIf { Date.now() - it.at < 600 && it.accuracy <= 200 }?.coordinate
    /** Même vieille ou imprécise : mieux que rien pour un départ approximatif. */
    val approximateCoordinate: Coordinate? get() = fix?.coordinate

    private val client by lazy { LocationServices.getFusedLocationProviderClient(context) }
    private var callback: LocationCallback? = null
    private val manager = context.getSystemService(LocationManager::class.java)
    private var native: LocationListener? = null
    private var newest = -1L
    private var precise = false
    private var saving = false
    private val listeners = mutableListOf<(Fix) -> Unit>()

    fun refreshPermission() {
        isAuthorized = has(Manifest.permission.ACCESS_FINE_LOCATION) || has(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (isAuthorized) isDenied = false
    }

    val isPrecise: Boolean get() = has(Manifest.permission.ACCESS_FINE_LOCATION)

    private fun has(permission: String) =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    /** Écouter la position : `precise` pendant un trajet (chaque seconde, GPS), sinon toutes les quelques secondes. */
    @SuppressLint("MissingPermission")
    fun start(precise: Boolean, saving: Boolean = false) {
        refreshPermission()
        if (!isAuthorized) return stopUpdates()
        if ((callback != null || native != null) && this.precise == precise && this.saving == saving) return
        stopUpdates()
        this.precise = precise
        this.saving = saving
        if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) != ConnectionResult.SUCCESS) {
            return startNative()
        }
        val request = LocationRequest.Builder(
            if (precise) Priority.PRIORITY_HIGH_ACCURACY else Priority.PRIORITY_BALANCED_POWER_ACCURACY,
            if (precise) 1000L else 8000L,
        ).setMinUpdateIntervalMillis(if (precise) 500L else 4000L).build()
        val cb = object : LocationCallback() {
            override fun onLocationResult(result: LocationResult) {
                if (callback === this) result.lastLocation?.let(::update)
            }
        }
        callback = cb
        runCatching {
            client.requestLocationUpdates(request, cb, Looper.getMainLooper()).addOnFailureListener {
                if (callback === cb) startNative()
            }
            client.lastLocation.addOnSuccessListener { if (callback === cb) it?.let(::update) }
        }.onFailure { startNative() }
    }

    /** Android sans les services Google ou localisation fusionnée indisponible. */
    @SuppressLint("MissingPermission")
    private fun startNative() {
        stopUpdates()
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                if (native === this) update(location)
            }
            override fun onProviderEnabled(provider: String) = Unit
            override fun onProviderDisabled(provider: String) = Unit
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
        }
        native = listener
        val providers = if (!saving) listOf(LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER)
            else listOf(LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER)
        var active = false
        for (provider in providers) {
            if (provider == LocationManager.GPS_PROVIDER && !isPrecise) continue
            runCatching {
                manager.requestLocationUpdates(provider, if (precise) 1000L else 8000L, 0f, listener, Looper.getMainLooper())
                active = true
                manager.getLastKnownLocation(provider)?.let(::update)
            }
        }
        if (!active) native = null
    }

    /** Plus besoin de la position (accueil quitté, trajet fini). */
    fun stop() {
        stopUpdates()
    }

    private fun stopUpdates() {
        native?.let { runCatching { manager.removeUpdates(it) } }
        native = null
        callback?.let { runCatching { client.removeLocationUpdates(it) } }
        callback = null
    }

    fun addListener(listener: (Fix) -> Unit) {
        listeners += listener
    }

    fun removeListener(listener: (Fix) -> Unit) {
        listeners -= listener
    }

    private fun update(location: Location) {
        val nanos = location.elapsedRealtimeNanos
        val age = SystemClock.elapsedRealtimeNanos() - nanos
        if (nanos <= newest || age !in -1_000_000_000L..600_000_000_000L) return
        newest = nanos
        val f = Fix(
            coordinate = Coordinate(location.latitude, location.longitude),
            accuracy = if (location.hasAccuracy()) location.accuracy.toDouble() else 100.0,
            speed = if (location.hasSpeed()) location.speed.toDouble() else null,
            course = if (location.hasBearing()) location.bearing.toDouble() else null,
            at = Date.ofMillis(System.currentTimeMillis() - age.coerceAtLeast(0) / 1_000_000L),
            altitude = if (location.hasAltitude()) location.altitude else null,
            verticalAccuracy = if (location.hasVerticalAccuracy()) location.verticalAccuracyMeters.toDouble() else null,
            courseAccuracy = if (location.hasBearingAccuracy()) location.bearingAccuracyDegrees.toDouble() else null,
            speedAccuracy = if (location.hasSpeedAccuracy()) location.speedAccuracyMetersPerSecond.toDouble() else null,
        )
        fix = f
        listeners.toList().forEach { it(f) }
    }

    /** Pas encore de position : on l'attend quelques secondes. */
    suspend fun waitForCoordinate(timeoutMillis: Long = 6000): Coordinate? {
        coordinate?.let { return it }
        start(precise = false)
        return withTimeoutOrNull(timeoutMillis) {
            var found = coordinate
            while (found == null) {
                delay(250)
                found = coordinate
            }
            found
        }
    }
}
