package com.anthoff.ligne.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import androidx.compose.ui.geometry.Offset
import androidx.core.graphics.createBitmap
import androidx.core.graphics.scale
import com.anthoff.ligne.core.VehicleProjection
import kotlin.math.abs

/** Préfiltrer les détails fins une seule fois pour éviter le scintillement des montants en mouvement. */
internal fun Bitmap.vehicleTexture(): Bitmap = scale(width / 2, height / 2).apply { setHasMipMap(true) }

/** Faces des véhicules, dessinées dans un repère commun de 144 pixels de haut. */
internal class VehiclePanel(width: Int) {
    val image = createBitmap(width, 144)
    val canvas = Canvas(image)
    val ink = Paint(Paint.ANTI_ALIAS_FLAG)

    fun rect(x: Float, y: Float, w: Float, h: Float, color: Int, radius: Float = 0f) {
        ink.color = color
        canvas.drawRoundRect(x, y, x + w, y + h, radius, radius, ink)
    }

    fun window(x: Float, y: Float, w: Float, h: Float) {
        rect(x, y, w, h, 0xFF101D2A.toInt(), 5f)
        ink.shader = LinearGradient(x, y, x + w * 0.4f, y + h,
            intArrayOf(0xFF64A2BE.toInt(), 0xFF1B374E.toInt(), 0xFF101D2A.toInt()), null, Shader.TileMode.CLAMP)
        rect(x + 2, y + 3, w - 4, h - 6, Color.WHITE, 4f)
        ink.shader = null
    }
}

/** Projette les faces visibles d'une voiture ou d'un bus. Les textures et la matrice sont réutilisées. */
internal class VehiclePainter {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val matrix = Matrix()
    private val values = FloatArray(9).apply { this[8] = 1f }

    private fun face(canvas: Canvas, image: Bitmap, origin: Offset, u: Offset, v: Offset) {
        values[0] = u.x / image.width
        values[1] = v.x / image.height
        values[2] = origin.x
        values[3] = u.y / image.width
        values[4] = v.y / image.height
        values[5] = origin.y
        matrix.setValues(values)
        canvas.drawBitmap(image, matrix, paint)
    }

    fun body(
        canvas: Canvas, start: Offset, end: Offset, section: VehicleProjection.Section,
        roof: Bitmap, front: Bitmap, rear: Bitmap, right: Bitmap, left: Bitmap = right,
    ) {
        val axis = end - start
        val across = Offset(section.acrossX, section.acrossY)
        val down = Offset(0f, section.lift)
        if (section.lift > 0.2f) {
            // Faire passer les parois sous le bord du pavillon pour éviter une fente d'un pixel.
            val wall = down * 1.10f
            if (abs(axis.x) > 0.3f) {
                val near = if (across.y >= 0f) across else -across
                face(canvas, if (across.y >= 0f) right else left, start + near * 0.5f - wall, axis, wall)
            }
            if (abs(across.x) > 0.3f) {
                val tip = if (axis.y > 0f) end else start
                face(canvas, if (axis.y > 0f) front else rear, tip - across * 0.5f - wall, across, wall)
            }
        }
        face(canvas, roof, start - across * 0.5f - down, axis, across)
    }
}
