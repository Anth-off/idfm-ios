package com.anthoff.ligne.core

import kotlinx.serialization.json.JsonObject
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

// Carte en relief (onglet Carte) : l'ambiance du jour (d'après le soleil), le modèle 3D de chaque véhicule, son
// mouvement adouci, et la taille des modèles selon le zoom.

/** L'éclairage de la carte : jour, aube, crépuscule ou nuit (les quatre ambiances du style Mapbox Standard). */
enum class MapAmbiance {
    day, dawn, dusk, night;

    /** Vitres et feux des véhicules allumés. */
    val isDark: Boolean get() = this == night || this == dusk

    companion object {
        /** D'après la hauteur du soleil : le jour à partir de 3°, la nuit sous −7°, l'aube ou le crépuscule entre les deux. */
        fun at(date: Date, latitude: Double, longitude: Double): MapAmbiance {
            val sun = SunPosition(date, latitude, longitude)
            if (sun.altitude >= 3) return day
            if (sun.altitude < -7) return night
            return if (sun.isMorning) dawn else dusk
        }
    }
}

/** La position du soleil (formules simplifiées de l'almanach, précises à mieux qu'un demi-degré). */
class SunPosition(date: Date, latitude: Double, longitude: Double) {
    /** Hauteur au-dessus de l'horizon, en degrés. */
    val altitude: Double
    /** Avant midi solaire. */
    val isMorning: Boolean

    init {
        val rad = Math.PI / 180
        val n = date.seconds / 86_400 + 2_440_587.5 - 2_451_545.0
        val meanLongitude = degrees(280.460 + 0.985_647_4 * n)
        val anomaly = degrees(357.528 + 0.985_600_3 * n) * rad
        val eclipticLongitude = (meanLongitude + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * rad
        val obliquity = (23.439 - 0.000_000_4 * n) * rad
        val rightAscension = atan2(cos(obliquity) * sin(eclipticLongitude), cos(eclipticLongitude)) / rad
        val declination = asin(sin(obliquity) * sin(eclipticLongitude))
        val siderealHours = (18.697_374_558 + 24.065_709_824_419_08 * n) % 24
        var hourAngle = degrees(siderealHours * 15 + longitude - rightAscension)
        if (hourAngle > 180) hourAngle -= 360
        val lat = latitude * rad
        val sine = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hourAngle * rad)
        altitude = asin(max(-1.0, min(1.0, sine))) / rad
        isMorning = hourAngle < 0
    }

    private fun degrees(value: Double): Double {
        val r = value % 360
        return if (r < 0) r + 360 else r
    }
}

/** Le modèle 3D d'un véhicule (fichiers `<nom>.glb`, `<nom>-nuit.glb`, `<nom>-livree.glb`) et sa longueur en mètres. */
data class LiveVehicleModel(val name: String, val length: Double) {
    companion object {
        val bus = LiveVehicleModel("bus", 12.0)
        val tram = LiveVehicleModel("tram", 32.92)
        val metro3 = LiveVehicleModel("metro3", 46.3)
        val metro5 = LiveVehicleModel("metro5", 77.5)
        val metro6 = LiveVehicleModel("metro6", 93.1)
        val metro8 = LiveVehicleModel("metro8", 124.3)
        val rer = LiveVehicleModel("rer", 114.4)
        val rerB = LiveVehicleModel("rerb", 209.0)
        val train = LiveVehicleModel("train", 115.0)
        val cabin = LiveVehicleModel("cabine", 2.2)

        val all = listOf(bus, tram, metro3, metro5, metro6, metro8, rer, rerB, train, cabin)

        fun of(line: LiveLine): LiveVehicleModel = of(line.transitMode, line.code)

        /** Métro : 3 voitures (3bis, 7bis), 6 (1, 4), 8 (14), 5 sinon. RER B : un niveau. Câble 1 : une cabine. */
        fun of(mode: TransitMode, code: String): LiveVehicleModel {
            val upper = code.uppercase()
            return when (mode) {
                TransitMode.metro -> when (upper) {
                    "3B", "3BIS", "7B", "7BIS" -> metro3
                    "1", "4" -> metro6
                    "14" -> metro8
                    else -> metro5
                }
                TransitMode.rer -> if (upper == "B") rerB else rer
                TransitMode.train -> train
                TransitMode.tram -> tram
                TransitMode.cable -> cabin
                TransitMode.bus, TransitMode.other -> bus
            }
        }
    }
}

object LiveMap3D {
    /** En deçà de ce zoom (Mapbox), les véhicules sont des points ; puis des pastilles ; puis, de près, en relief. */
    const val badgeMinZoom = 12.5
    const val modelMinZoom = 15.0

    /** Mètres par point d'écran au zoom `zoom` (tuiles de 512 points), à la latitude donnée. */
    fun metersPerPoint(zoom: Double, latitude: Double): Double =
        40_075_016.686 * cos(latitude * Math.PI / 180) / (512 * 2.0.pow(zoom))

    /** La largeur de la carte, en degrés de longitude, vue d'aplomb au zoom `zoom`. */
    fun flatSpan(zoom: Double, widthPoints: Double): Double = 360 * widthPoints / (512 * 2.0.pow(zoom))

    /** Les petits véhicules grossissent quand on s'éloigne, pour mesurer au moins 28 points à l'écran (au plus × 2,5). */
    fun modelScale(zoom: Double, length: Double, latitude: Double): Double {
        val points = length / metersPerPoint(zoom, latitude)
        return max(1.0, min(2.5, 28 / max(points, 0.1)))
    }

    /** Le pas de l'animation des véhicules (secondes). */
    fun frameInterval(zoom: Double, models: Boolean, following: Boolean, reduced: Boolean): TimeInterval {
        val base = when {
            (models && zoom >= modelMinZoom) || following -> 1.0 / 30
            zoom >= badgeMinZoom -> 0.25
            else -> 1.0
        }
        return if (reduced) base * 2 else base
    }

    /** La zone visible d'une carte inclinée, ramenée à six fois la largeur vue d'aplomb (au plus 0,4°). */
    fun cappedSpan(visibleLongitudeSpan: Double, visibleLatitudeSpan: Double, zoom: Double, widthPoints: Double, latitude: Double): Pair<Double, Double> {
        val flat = 360 * widthPoints / (512 * 2.0.pow(zoom))
        val cap = min(0.4, max(0.004, flat * 6))
        val latitudeCap = cap * cos(latitude * Math.PI / 180)
        return min(visibleLongitudeSpan, cap) to min(visibleLatitudeSpan, latitudeCap)
    }
}

private data class Segment(val p0: Coordinate, val p1: Coordinate, val p2: Coordinate, val p3: Coordinate, val u: Double)

private fun movesBetween(a: Coordinate, b: Coordinate): Boolean =
    abs(b.latitude - a.latitude) + abs(b.longitude - a.longitude) * cos(a.latitude * Math.PI / 180) > 1.4e-5

private fun LiveTrack.segment(date: Date): Segment? {
    if (points.size < 2) return null
    val index = (date.seconds - t0) / step
    val lastIndex = (points.size - 1).toDouble()
    if (index <= 0 || index >= lastIndex) return null
    val low = index.toInt()
    val p1 = points[low]
    val p2 = points[low + 1]
    if (!movesBetween(p1, p2)) return null
    val p0 = if (low > 0) points[low - 1] else Coordinate(2 * p1.latitude - p2.latitude, 2 * p1.longitude - p2.longitude)
    val p3 = if (low + 2 < points.size) points[low + 2] else Coordinate(2 * p2.latitude - p1.latitude, 2 * p2.longitude - p1.longitude)
    return Segment(p0, p1, p2, p3, index - low)
}

private fun tangents(s: Segment): Pair<Coordinate, Coordinate> {
    val zero = Coordinate(0.0, 0.0)
    val m1 = if (movesBetween(s.p0, s.p1)) Coordinate((s.p2.latitude - s.p0.latitude) / 2, (s.p2.longitude - s.p0.longitude) / 2) else zero
    val m2 = if (movesBetween(s.p2, s.p3)) Coordinate((s.p3.latitude - s.p1.latitude) / 2, (s.p3.longitude - s.p1.longitude) / 2) else zero
    return m1 to m2
}

/** La position à `date`, adoucie (courbe qui freine jusqu'à l'arrêt en station, puis repart en accélérant). */
fun LiveTrack.smoothPosition(date: Date): Coordinate? {
    path?.let { return it.position(date.seconds) }
    val s = segment(date) ?: return position(date)
    val u = s.u
    val u2 = u * u
    val u3 = u2 * u
    val h00 = 2 * u3 - 3 * u2 + 1
    val h10 = u3 - 2 * u2 + u
    val h01 = -2 * u3 + 3 * u2
    val h11 = u3 - u2
    val (m1, m2) = tangents(s)
    return Coordinate(
        h00 * s.p1.latitude + h10 * m1.latitude + h01 * s.p2.latitude + h11 * m2.latitude,
        h00 * s.p1.longitude + h10 * m1.longitude + h01 * s.p2.longitude + h11 * m2.longitude,
    )
}

/** Le cap (degrés, 0 = nord) de la courbe adoucie à `date` ; à l'arrêt, celui du prochain déplacement. */
fun LiveTrack.smoothHeading(date: Date): Double? {
    path?.let { return it.heading(date.seconds) }
    val s = segment(date) ?: return heading(date)
    val u = s.u
    val (m1, m2) = tangents(s)
    val d00 = 6 * u * u - 6 * u
    val d10 = 3 * u * u - 4 * u + 1
    val d01 = -6 * u * u + 6 * u
    val d11 = 3 * u * u - 2 * u
    val dLat = d00 * s.p1.latitude + d10 * m1.latitude + d01 * s.p2.latitude + d11 * m2.latitude
    val dLon = d00 * s.p1.longitude + d10 * m1.longitude + d01 * s.p2.longitude + d11 * m2.longitude
    val dx = dLon * cos(s.p1.latitude * Math.PI / 180)
    if (abs(dx) + abs(dLat) < 2e-6) return heading(date)
    return (atan2(dx, dLat) * 180 / Math.PI + 360) % 360
}

/** La couleur de la ligne au format « #RRGGBB » pour le style de la carte (gris si elle est illisible). */
val LiveLine.cssColor: String get() = cssColorOf(color)

fun cssColorOf(hex: String): String {
    val clean = hex.removePrefix("#")
    if (clean.length != 6 || clean.toLongOrNull(16) == null) return "#8A93A3"
    return "#" + clean.uppercase()
}

/** L'ordre d'affichage sur la carte : RER et trains au-dessus, puis métros, trams et câble, puis bus. */
val LiveLine.mapPriority: Int
    get() = when (transitMode) {
        TransitMode.rer, TransitMode.train -> 4
        TransitMode.metro -> 3
        TransitMode.tram, TransitMode.cable -> 2
        TransitMode.bus, TransitMode.other -> 1
    }

/** Le rayon du point qui représente le véhicule de loin (points d'écran). */
val LiveLine.mapDotRadius: Double
    get() = when (transitMode) {
        TransitMode.rer, TransitMode.train -> 6.5
        TransitMode.metro -> 5.5
        TransitMode.tram, TransitMode.cable -> 5.0
        TransitMode.bus, TransitMode.other -> 4.0
    }

/** Le point situé à `meters` mètres dans la direction `bearing` (degrés, 0 = nord) ; approximation plane. */
fun Coordinate.offset(meters: Double, bearing: Double): Coordinate {
    val rad = bearing * Math.PI / 180
    val north = meters * cos(rad)
    val east = meters * sin(rad)
    return Coordinate(latitude + north / 111_320, longitude + east / (111_320 * cos(latitude * Math.PI / 180)))
}

/** Quel véhicule a été touché : de près, le long de sa caisse ; de loin, sa pastille. */
object LiveMapHitTest {
    /** Distance (points) du point `p` au segment `a`–`b`. */
    fun distance(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
        val dx = bx - ax
        val dy = by - ay
        val length2 = dx * dx + dy * dy
        var t = 0.0
        if (length2 > 0) t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / length2))
        val x = ax + t * dx - px
        val y = ay + t * dy - py
        return sqrt(x * x + y * y)
    }

    data class Candidate(val id: String, val distance: Double, val priority: Int)

    /** Le plus proche à moins de `tolerance` ; à distance presque égale, le plus prioritaire. */
    fun best(candidates: List<Candidate>, tolerance: Double): String? =
        candidates.filter { it.distance <= tolerance }.minWithOrNull { a, b ->
            when {
                abs(a.distance - b.distance) > 4 -> a.distance.compareTo(b.distance)
                a.priority != b.priority -> b.priority.compareTo(a.priority)
                else -> a.distance.compareTo(b.distance)
            }
        }?.id
}

/** Le temps qu'il fait à Paris, pour la carte : pluie, neige ou brume, et leur intensité (0 à 1). */
data class MapWeather(val kind: Kind, val intensity: Double, val temperature: Double? = null) {
    enum class Kind { clear, rain, snow, fog }

    /** Il pleut, il neige ou il y a de la brume : quelque chose à montrer sur la carte. */
    val isVisible: Boolean get() = kind != Kind.clear && intensity > 0.05

    companion object {
        /** Un temps inconnu (nouvelle valeur du serveur) se lit comme un temps sec. */
        fun decode(body: String): MapWeather {
            val json = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: throw TransitError.Decoding
            val kind = Kind.entries.firstOrNull { it.name == json.string("kind") } ?: Kind.clear
            return MapWeather(kind, max(0.0, min(1.0, json.double("intensity") ?: 0.5)), json.double("temperature"))
        }
    }
}

/** Suivre un véhicule : ce que le serveur a répondu. */
sealed class FollowError : Exception() {
    object VehicleGone : FollowError()
    object Unavailable : FollowError()
}

/** Le temps qu'il fait à Paris (gardé dix minutes par le serveur). */
suspend fun VehicleClient.weather(): MapWeather = MapWeather.decode(get("v1/weather", emptyList()))

/** La progression d'un véhicule, pour sa fiche sur la carte. */
data class LiveVehicleProgress(
    val previous: Stop?,
    val upcoming: List<Stop>,
    /** La part du chemin faite entre l'arrêt d'où il vient et le prochain (0 à 1) ; null sans prochain arrêt. */
    val fraction: Double?,
    /** À quai au prochain arrêt : arrivé, pas encore reparti. */
    val docked: Boolean,
) {
    data class Stop(val name: String, val at: Date, val arrival: Date? = null, val delay: Int? = null) {
        /** L'heure à annoncer pour cet arrêt : l'arrivée à quai, sinon le passage. */
        val arrivesAt: Date get() = arrival ?: at
    }

    /** Le temps avant le prochain arrêt, « à quai » dès que la barre y est arrivée. */
    fun nextETA(now: Date): String? {
        val next = upcoming.firstOrNull() ?: return null
        if ((fraction ?: 0.0) >= 1) return tr("à quai")
        return eta(next.arrivesAt, now)
    }

    companion object {
        /** Un arrêt est derrière le véhicule une fois quitté. */
        fun make(vehicle: LiveVehicle, detail: LiveVehicleDetail?, now: Date, limit: Int = 3): LiveVehicleProgress {
            val calls = detail?.calls ?: emptyList()
            fun date(seconds: Int) = Date(seconds.toDouble())
            fun isBehind(call: LiveVehicleDetail.Call) = date(call.at) <= (if (call.arr != null) now else now - 30.0)
            fun stop(call: LiveVehicleDetail.Call) = Stop(call.name, date(call.at), call.arr?.let { date(it) }, call.delay)
            var ahead = calls.filter { !isBehind(it) }.map { stop(it) }
            if (ahead.isEmpty() && vehicle.next.isNotEmpty() && date(vehicle.nextAt) > now - 30.0) {
                ahead = listOf(Stop(vehicle.next, date(vehicle.nextAt), delay = vehicle.delay))
            }
            var previous: Stop? = null
            val passed = calls.lastOrNull { isBehind(it) }
            val prev = detail?.prev
            if (passed != null && passed.at >= (prev?.at ?: Int.MIN_VALUE)) {
                previous = Stop(passed.name, date(passed.at), delay = passed.delay)
            } else if (prev != null) {
                previous = Stop(prev.name, date(prev.at))
            }
            val first = ahead.firstOrNull()
            if (first != null && previous?.name == first.name) previous = null
            val docked = first?.arrival?.let { it <= now } ?: false
            val fraction: Double? = if (first != null) {
                if (docked) {
                    1.0
                } else if (previous != null && first.arrivesAt > previous.at) {
                    max(0.0, min(1.0, now.timeIntervalSince(previous.at) / first.arrivesAt.timeIntervalSince(previous.at)))
                } else {
                    var leg: TimeInterval = 120.0
                    if (ahead.size > 1) {
                        val following = ahead[1].arrivesAt.timeIntervalSince(first.at)
                        if (following > 0) leg = following
                    }
                    leg = max(60.0, min(600.0, leg))
                    max(0.0, min(1.0, 1 - first.arrivesAt.timeIntervalSince(now) / leg))
                }
            } else null
            return LiveVehicleProgress(previous, ahead.take(limit), fraction, docked)
        }

        /** Le temps avant un passage : « à quai », « à l'approche », sinon « 2 min » (null au-delà d'une heure). */
        fun eta(date: Date, now: Date): String? {
            val seconds = date.timeIntervalSince(now)
            if (seconds <= 0) return tr("à quai")
            if (seconds < 30) return tr("à l'approche")
            if (seconds >= 3600) return null
            return tr("%@ min", max(1, (seconds / 60).roundToIntSwift()))
        }
    }
}

/** La fiche d'un véhicule ne recule pas : un retard qui grandit d'une réponse à l'autre ferait revenir la barre en arrière. */
class LiveProgressHold {
    private var vehicleID: String? = null
    private val passed = HashSet<String>()
    private var next: String? = null
    private var fraction = 0.0

    fun apply(progress: LiveVehicleProgress, vehicleID: String): LiveVehicleProgress {
        if (vehicleID != this.vehicleID) {
            this.vehicleID = vehicleID
            passed.clear()
            next = null
        }
        var previous = progress.previous
        val upcoming = progress.upcoming.toMutableList()
        var fraction = progress.fraction
        var docked = progress.docked
        while (upcoming.size > 1 && upcoming.first().name in passed) {
            val first = upcoming.removeAt(0)
            previous = LiveVehicleProgress.Stop(first.name, first.at, delay = first.delay)
            fraction = 0.0
            docked = false
        }
        previous?.name?.let { passed.add(it) }
        val first = upcoming.firstOrNull()
        val current = fraction
        if (first == null || current == null) {
            next = null
            return LiveVehicleProgress(previous, upcoming, fraction, docked)
        }
        if (first.name == next && this.fraction > current) {
            fraction = this.fraction
        } else {
            next = first.name
            this.fraction = current
        }
        return LiveVehicleProgress(previous, upcoming, fraction, docked)
    }
}
