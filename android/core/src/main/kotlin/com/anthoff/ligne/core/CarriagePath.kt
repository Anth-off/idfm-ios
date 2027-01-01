package com.anthoff.ligne.core

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** Silhouette de carte, sans présumer de la composition réelle de la mission. */
data class RailFormation(val cars: Int, val length: Double) {
    companion object {
        fun of(line: LineInfo?): RailFormation? {
            if (line == null) return null
            val model = LiveVehicleModel.of(line.mode, line.code)
            val cars = when (model) {
                LiveVehicleModel.metro3, LiveVehicleModel.tram -> 3
                LiveVehicleModel.metro6 -> 6
                LiveVehicleModel.rerB, LiveVehicleModel.metro8 -> 8
                LiveVehicleModel.metro5, LiveVehicleModel.rer, LiveVehicleModel.train -> 5
                else -> return null
            }
            return RailFormation(cars, model.length)
        }
    }

    /** Longueur lisible à l'écran en suivant la rame. À grande échelle, garder les extrémités visibles. */
    fun displayLength(zoom: Double, latitude: Double, width: Double): Double {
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

    /** Le premier point est le centre utilisé par la caméra, puis viennent les attelages de la queue au nez. */
    fun anchors(distance: Double, span: Double, cars: Int): List<Coordinate> {
        if (total < 1 || span <= 0 || cars < 1) return emptyList()
        return buildList(cars + 2) {
            add(sample(distance))
            for (i in 0..cars) add(sample(distance + span * (i.toDouble() / cars - 0.5)))
        }
    }
}
