package com.anthoff.ligne.core

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** Silhouette de carte, sans présumer de la composition réelle de la mission. */
data class VehicleShape private constructor(val kind: Kind, val cars: Int, val length: Double) {
    enum class Kind { rail, bus, cabin }

    val hasVolume: Boolean get() = kind == Kind.rail || kind == Kind.bus

    companion object {
        fun during(progress: TripProgress?): VehicleShape? =
            if (progress?.phase == TripProgress.Phase.riding) progress.leg?.line?.let(::of) else null

        fun of(line: LineInfo): VehicleShape {
            val model = LiveVehicleModel.of(line.mode, line.code)
            return when (line.mode) {
                TransitMode.bus, TransitMode.other -> VehicleShape(Kind.bus, 1, model.length)
                TransitMode.cable -> VehicleShape(Kind.cabin, 1, model.length)
                TransitMode.rer, TransitMode.train, TransitMode.metro, TransitMode.tram -> {
                    val cars = when (model) {
                        LiveVehicleModel.metro3, LiveVehicleModel.tram -> 3
                        LiveVehicleModel.metro6 -> 6
                        LiveVehicleModel.rerB, LiveVehicleModel.metro8 -> 8
                        else -> 5
                    }
                    VehicleShape(Kind.rail, cars, model.length)
                }
            }
        }
    }

    /** Longueur lisible à l'écran en suivant la rame. À grande échelle, garder les extrémités visibles. */
    fun displayLength(zoom: Double, latitude: Double, width: Double): Double {
        if (kind != Kind.rail) {
            val base = if (kind == Kind.bus) 66.0 else 34.0
            val scale = 2.0.pow((zoom - 16.7) * 0.32).coerceIn(0.55, 1.32)
            return min(base * scale, width * 0.32).coerceAtLeast(1.0)
        }
        val natural = length / LiveMap3D.metersPerPoint(zoom, latitude)
        val floor = max(40.0, min(cars * 39.0, 246.0) * 2.0.pow(min(zoom - 15.6, 0.0) * 0.85))
        return min(max(natural, floor), min(width * 0.76, cars * 49.0)).coerceAtLeast(1.0)
    }
}

/** Échantillonner les attelages sur la voie. Chaque caisse relie deux attelages consécutifs.
 * On prolonge la tangente aux extrémités pour ne pas empiler les voitures à la première gare. */
class CarriagePath(points: List<Coordinate>) {
    private val path = buildList {
        for (point in points) {
            if (point.latitude.isFinite() && point.longitude.isFinite() &&
                (isEmpty() || point.distance(last()) > 0.1)
            ) add(point)
        }
    }
    private val distances = PolylineMath.cumulative(path)
    private val total = distances.lastOrNull() ?: 0.0

    fun locate(position: Coordinate): Double = PolylineMath.project(position, path, distances)

    fun near(distance: Double, position: Coordinate): Boolean =
        total >= 1 && sample(distance).distance(position) <= 35.0

    private fun sample(distance: Double): Coordinate {
        val found = distances.binarySearch(distance)
        if (found >= 0) return path[found]
        val i = (-found - 2).coerceIn(0, path.lastIndex - 1)
        val part = (distance - distances[i]) / (distances[i + 1] - distances[i])
        val a = path[i]
        val b = path[i + 1]
        return Coordinate(a.latitude + (b.latitude - a.latitude) * part, a.longitude + (b.longitude - a.longitude) * part)
    }

    /** Le milieu d'un bus reste sur la route, même dans une épingle. La taille du dessin
     * ne doit pas modifier le cap ni faire couper un virage quand on dézoome. */
    fun pose(distance: Double, length: Double): Pair<Coordinate, Double>? {
        if (total < 1 || length <= 0) return null
        val center = sample(distance)
        val back = sample(distance - length / 2)
        val front = sample(distance + length / 2)
        val bearing = if (back.distance(front) > 0.1) back.bearing(front) else center.bearing(front)
        return center to bearing
    }

    /** Le premier point est le centre utilisé par la caméra, puis viennent les attelages de la queue au nez. */
    fun anchors(distance: Double, span: Double, cars: Int): List<Coordinate> {
        if (total < 1 || span <= 0 || cars < 1) return emptyList()
        return buildList(cars + 2) {
            add(sample(distance))
            for (i in 0..cars) add(sample(distance + span * (i.toDouble() / cars - 0.5)))
        }
    }
}
