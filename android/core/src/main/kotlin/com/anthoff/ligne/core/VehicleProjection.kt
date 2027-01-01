package com.anthoff.ligne.core

import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** Volume d'un véhicule à partir de son axe déjà projeté sur la carte. */
class VehicleProjection(pitch: Double) {
    private val radians = Math.toRadians(pitch.coerceIn(0.0, 85.0))
    val depth = cos(radians).toFloat()
    private val elevation = sin(radians).toFloat()

    data class Section(val acrossX: Float, val acrossY: Float, val lift: Float, val width: Float)

    /** Retrouver la tangente au sol avant de calculer sa normale. Une voiture de face garde ainsi sa largeur. */
    fun section(dx: Float, dy: Float, density: Float, kind: VehicleShape.Kind): Section? {
        val groundY = dy / depth
        val length = hypot(dx, groundY)
        if (!length.isFinite() || length < 0.5f) return null
        val width = when (kind) {
            VehicleShape.Kind.rail -> (length * 0.37f).coerceIn(5f * density, 16f * density)
            VehicleShape.Kind.bus -> (length * 0.28f).coerceIn(9f * density, 22f * density)
            VehicleShape.Kind.cabin -> return null
        }.coerceAtMost(length * 0.66f)
        val height = if (kind == VehicleShape.Kind.bus) width * 1.16f else width
        return Section(-groundY / length * width, dx / length * width * depth, height * elevation, width)
    }
}
