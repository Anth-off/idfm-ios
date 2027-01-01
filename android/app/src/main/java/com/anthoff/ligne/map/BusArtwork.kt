package com.anthoff.ligne.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import androidx.compose.ui.geometry.Offset
import com.anthoff.ligne.core.VehicleProjection
import com.anthoff.ligne.core.VehicleShape

/** Un seul châssis, de l'arrière vers l'avant. Les portes sont du côté droit dans le sens de marche. */
internal class BusArtwork(tint: Int, private val flat: VehicleArtwork) : VehicleArtwork {
    private val painter = VehiclePainter()
    private val roof = bus(tint, roofOnly = true)
    private val right = flank(tint, doors = true)
    private val left = flank(tint, doors = false)
    private val front = end(tint, front = true)
    private val rear = end(tint, front = false)
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0x66061122
        strokeCap = Paint.Cap.ROUND
    }

    override fun draw(canvas: Canvas, points: List<Offset>, density: Float, pitch: Double) {
        if (points.size < 2) return
        if (pitch <= 1.0) return flat.draw(canvas, points, density)
        val back = points.first()
        val nose = points.last()
        val axis = nose - back
        val projection = VehicleProjection(pitch)
        val section = projection.section(axis.x, axis.y, density, VehicleShape.Kind.bus) ?: return
        val offset = Offset(0f, section.width * 0.1f)
        val a = back + axis * 0.08f + offset
        val b = nose - axis * 0.08f + offset
        shadow.strokeWidth = section.width * (projection.depth + 0.16f)
        canvas.drawLine(a.x, a.y, b.x, b.y, shadow)
        painter.body(canvas, back, nose, section, roof, front, rear, right, left)
    }

    private fun VehiclePanel.wheel(x: Float) {
        for ((radius, color) in listOf(27f to rubber, 15f to alloy, 8f to glass, 3f to ivory)) {
            ink.color = color
            canvas.drawCircle(x, 117f, radius, ink)
        }
    }

    private fun flank(tint: Int, doors: Boolean): Bitmap = with(VehiclePanel(448)) {
        rect(0f, 0f, 448f, 126f, rubber, 10f)
        rect(3f, 2f, 442f, 116f, ivory, 8f)
        rect(4f, 77f, 440f, 32f, tint)
        rect(2f, 10f, 444f, 12f, tint)
        rect(4f, 21f, 440f, 50f, rubber)
        for (i in 0..7) window(10f + i * 47f, 21f, 44f, 49f)
        window(385f, 20f, 62f, 65f)
        // Prise d'air du moteur, clignotants, essieux et portes à deux vantaux.
        repeat(3) { rect(10f, 81f + it * 9f, 39f, 5f, glass) }
        rect(3f, 72f, 10f, 33f, red, 3f)
        rect(429f, 88f, 18f, 14f, headlight, 4f)
        if (doors) for (x in listOf(144f, 354f)) {
            rect(x, 17f, 68f, 105f, rubber, 4f)
            for (dx in listOf(4f, 36f)) {
                rect(x + dx, 20f, 28f, 94f, tint, 3f)
                window(x + dx + 2f, 24f, 24f, 76f)
            }
            rect(x + 4f, 111f, 60f, 5f, ivory)
        }
        wheel(93f)
        wheel(310f)
        image.vehicleTexture()
    }

    private fun end(tint: Int, front: Boolean): Bitmap = with(VehiclePanel(128)) {
        rect(0f, 0f, 128f, 125f, rubber, 10f)
        rect(2f, 4f, 124f, 110f, tint, 10f)
        rect(5f, 5f, 118f, 82f, rubber, 8f)
        rect(20f, 14f, 24f, 7f, amber)
        rect(50f, 14f, 51f, 7f, amber)
        window(7f, 24f, 114f, if (front) 60f else 46f)
        if (front) {
            rect(58f, 27f, 4f, 53f, rubber)
        } else {
            repeat(3) { rect(26f, 74f + it * 9f, 76f, 5f, alloy) }
        }
        for (x in listOf(7f, 98f)) rect(x, 88f, 23f, 17f, if (front) headlight else red, 5f)
        rect(46f, 103f, 36f, 8f, ivory)
        image.vehicleTexture()
    }

    private companion object {
        const val rubber = 0xff0a1422.toInt()
        const val glass = 0xff17364e.toInt()
        const val alloy = 0xffb3c5d5.toInt()
        const val ivory = 0xfff1f7fa.toInt()
        const val amber = 0xffffb44d.toInt()
        const val headlight = 0xfffff4bd.toInt()
        const val red = 0xffff344f.toInt()
    }
}
