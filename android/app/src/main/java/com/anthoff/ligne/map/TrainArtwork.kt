package com.anthoff.ligne.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.ui.geometry.Offset
import androidx.core.graphics.createBitmap
import androidx.core.graphics.withTranslation
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/** Quatre dessins réutilisables par livrée. Aucun décodage de modèle ni de texture pendant le suivi. */
internal class TrainArtwork(private val tint: Int) : VehicleArtwork {
    private enum class Body { front, rear, motor, trailer }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val frame = RectF()
    private val images = Body.entries.associateWith(::car)
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x80061122.toInt() }
    private val joint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF142133.toInt() }
    private val coupling = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF778696.toInt() }

    /** Les points sont les extrémités des voitures en pixels de l'écran. */
    override fun draw(canvas: Canvas, points: List<Offset>, density: Float) {
        if (points.size < 2) return
        val length = (1 until points.size).sumOf { (points[it] - points[it - 1]).getDistance().toDouble() }.toFloat()
        if (!length.isFinite() || length < 1f) return
        val step = length / (points.size - 1)
        val width = (step * 0.38f).coerceIn(5f * density, 16f * density)
        // Les soufflets passent sous les caisses, sans combler l'espace entre deux toits.
        for (i in 1 until points.lastIndex) {
            val p = points[i]
            canvas.drawCircle(p.x, p.y, width * 0.31f, joint)
            canvas.drawCircle(p.x, p.y, width * 0.21f, coupling)
        }
        for (i in 0 until points.lastIndex) {
            val a = points[i]
            val b = points[i + 1]
            val delta = b - a
            val span = delta.getDistance()
            if (span < 0.5f) continue
            val h = minOf(width, span * 0.66f)
            val nose = i == points.lastIndex - 1
            val tail = i == 0
            val body = when {
                nose -> Body.front
                tail -> Body.rear
                i % 2 == 0 -> Body.motor
                else -> Body.trailer
            }
            val gap = minOf(h * 0.095f, span * 0.09f)
            val middle = (a + b) * 0.5f
            val angle = Math.toDegrees(atan2(delta.y, delta.x).toDouble()).toFloat()
            canvas.withTranslation(middle.x, middle.y) {
                rotate(angle)
                frame.set(-span / 2 + (if (tail) 0f else gap), -h / 2, span / 2 - (if (nose) 0f else gap), h / 2)
                drawRoundRect(frame.left - h * 0.04f, frame.top - h * 0.02f, frame.right + h * 0.04f,
                    frame.bottom + h * 0.14f, h * 0.19f, h * 0.19f, shadow)
                if (tail) {
                    scale(-1f, 1f)
                    frame.offset(gap, 0f)
                }
                drawBitmap(images.getValue(body), null, frame, paint)
            }
        }
    }

    private fun car(body: Body): Bitmap {
        val image = createBitmap(320, 128)
        val canvas = Canvas(image)
        val ink = Paint(Paint.ANTI_ALIAS_FLAG)
        val cab = body == Body.front || body == Body.rear
        val dark = Color.rgb(19, 34, 51)
        val alloy = Color.rgb(178, 194, 206)
        val rim = Color.rgb(244, 249, 253)
        val steel = Color.rgb(92, 113, 132)
        fun panel(x: Float, y: Float, w: Float, h: Float, r: Float, color: Int) {
            ink.color = color
            canvas.drawRoundRect(x, y, x + w, y + h, r, r, ink)
        }
        fun stroke(x: Float, y: Float, u: Float, v: Float, width: Float, color: Int) {
            ink.strokeWidth = width
            ink.color = color
            canvas.drawLine(x, y, u, v, ink)
        }
        fun shell(inset: Float, color: Int) {
            val l = inset
            val r = 320f - inset
            val b = 128f - inset
            val corner = 14f
            val nose = if (cab) 57f else corner
            val path = Path().apply {
                moveTo(l + corner, l)
                lineTo(r - nose, l)
                quadTo(r, l, r, l + nose)
                lineTo(r, b - nose)
                quadTo(r, b, r - nose, b)
                lineTo(l + corner, b)
                quadTo(l, b, l, b - corner)
                lineTo(l, l + corner)
                quadTo(l, l, l + corner, l)
                close()
            }
            ink.color = color
            canvas.drawPath(path, ink)
        }
        shell(0f, dark)
        shell(5f, rim)
        shell(8f, tint)
        val end = if (cab) 251f else 309f
        for (y in listOf(17f, 104f)) {
            for (x in listOf(24f, 90f, 157f, 224f)) {
                if (x + 43 < end) panel(x, y, 43f, 7f, 3f, dark)
            }
        }
        ink.shader = LinearGradient(0f, 22f, 0f, 106f,
            intArrayOf(alloy, rim, 0xFFDCE6EB.toInt(), alloy), floatArrayOf(0f, 0.18f, 0.72f, 1f), Shader.TileMode.CLAMP)
        panel(11f, 23f, end - 11f, 82f, 9f, Color.WHITE)
        ink.shader = null
        stroke(15f, 27f, end - 6, 27f, 3f, rim)
        stroke(15f, 101f, end - 6, 101f, 3f, steel)
        for (x in listOf(25f, end - 16f)) {
            stroke(x, 30f, x, 98f, 3f, alloy)
            stroke(x + 3, 30f, x + 3, 98f, 2f, rim)
        }
        // Groupes de ventilation et trappes du pavillon.
        fun vents(x: Float) {
            panel(x, 35f, 70f, 60f, 7f, steel)
            panel(x + 2, 34f, 66f, 56f, 6f, alloy)
            for (i in 0..5) {
                val y = 41f + 8 * i
                stroke(x + 9, y, x + 61, y, 4f, steel)
                stroke(x + 9, y + 3, x + 61, y + 3, 2f, rim)
            }
        }
        fun fan(x: Float) {
            ink.color = steel
            canvas.drawCircle(x, 64f, 24f, ink)
            ink.color = dark
            canvas.drawCircle(x, 64f, 19f, ink)
            repeat(8) { i ->
                val angle = i * Math.PI / 4
                stroke(x, 64f, x + 17 * cos(angle).toFloat(), 64 + 17 * sin(angle).toFloat(), 4f, alloy)
            }
            ink.color = rim
            canvas.drawCircle(x, 64f, 6f, ink)
        }
        vents(38f)
        if (cab) {
            fan(146f)
            panel(186f, 40f, 36f, 48f, 4f, alloy)
            panel(189f, 41f, 30f, 42f, 4f, rim)
            // Pare-brise bombé et feux distincts aux deux extrémités.
            val glass = Path().apply {
                moveTo(239f, 20f)
                cubicTo(291f, 15f, 299f, 25f, 300f, 64f)
                cubicTo(299f, 103f, 291f, 113f, 239f, 108f)
                quadTo(261f, 64f, 239f, 20f)
                close()
            }
            ink.shader = LinearGradient(249f, 25f, 295f, 89f, intArrayOf(dark, 0xFF47748A.toInt(), dark),
                null, Shader.TileMode.CLAMP)
            canvas.drawPath(glass, ink)
            ink.shader = null
            stroke(248f, 64f, 300f, 64f, 4f, dark)
            stroke(260f, 26f, 277f, 28f, 3f, rim)
            val light = if (body == Body.front) 0xFFFFF2A5.toInt() else 0xFFFF3542.toInt()
            for (y in listOf(31f, 97f)) {
                ink.color = dark
                canvas.drawCircle(295f, y, 12f, ink)
                ink.color = light
                canvas.drawCircle(295f, y, 9f, ink)
            }
        } else {
            vents(212f)
            if (body == Body.motor) {
                panel(121f, 39f, 78f, 50f, 4f, alloy)
                for (y in listOf(40f, 88f)) {
                    stroke(118f, 64f, 165f, y, 5f, dark)
                    stroke(165f, y, 202f, 64f, 5f, dark)
                }
                stroke(165f, 28f, 165f, 100f, 6f, steel)
                stroke(169f, 28f, 169f, 100f, 3f, rim)
            } else {
                fan(160f)
            }
        }
        image.setHasMipMap(true)
        return image
    }
}
