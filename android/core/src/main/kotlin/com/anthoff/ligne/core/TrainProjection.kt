package com.anthoff.ligne.core

import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** Section d'une voiture projetée dans la vue de la carte. Les deux attelages sont déjà projetés par Mapbox. */
class TrainProjection(pitch: Double) {
    private val radians = Math.toRadians(pitch.coerceIn(0.0, 85.0))
    val depth = cos(radians).toFloat()
    private val elevation = sin(radians).toFloat()

    data class Section(val acrossX: Float, val acrossY: Float, val lift: Float, val width: Float)

    /** Retrouver la tangente au sol avant de calculer sa normale. Une voiture de face garde ainsi sa largeur. */
    fun section(dx: Float, dy: Float, density: Float): Section? {
        val groundY = dy / depth
        val length = hypot(dx, groundY)
        if (!length.isFinite() || length < 0.5f) return null
        val width = minOf((length * 0.37f).coerceIn(5f * density, 16f * density), length * 0.66f)
        return Section(-groundY / length * width, dx / length * width * depth, width * elevation, width)
    }
}
