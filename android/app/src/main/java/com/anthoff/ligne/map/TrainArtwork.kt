package com.anthoff.ligne.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import androidx.compose.ui.geometry.Offset
import androidx.core.graphics.createBitmap
import com.anthoff.ligne.core.TrainProjection
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** Les textures de la rame sont préparées une fois par livrée et réutilisées le long de la voie. */
internal class TrainArtwork(private val tint: Int) : VehicleArtwork {
    private enum class Body { front, rear, motor, trailer }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val roofs = Body.entries.associateWith { car(it) }
    private val flatCabins = listOf(Body.front, Body.rear).associateWith { car(it, flat = true) }
    private val side = TrainPanels.side(tint)
    private val front = TrainPanels.side(tint, front = true)
    private val rear = TrainPanels.side(tint, front = false)
    private val ends = listOf(Body.front, Body.rear, Body.trailer).associateWith {
        TrainPanels.end(tint, front = if (it == Body.trailer) null else it == Body.front)
    }
    private val matrix = Matrix()
    private val values = FloatArray(9).apply { this[8] = 1f }
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0x66061122
        strokeCap = Paint.Cap.ROUND
    }
    private val joint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF142133.toInt() }

    /** Les deux axes sont les arêtes d'une face dans le repère de la carte. */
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

    /** Les attelages restent sur la voie. Chaque caisse a sa normale au sol et une hauteur projetée vers le haut. */
    override fun draw(canvas: Canvas, points: List<Offset>, density: Float, pitch: Double) {
        if (points.size < 2) return
        val projection = TrainProjection(pitch)
        // Ombres et soufflets sous toute la rame, y compris dans les courbes.
        for (i in 0 until points.lastIndex) {
            val a = points[i]
            val b = points[i + 1]
            val d = b - a
            val section = projection.section(d.x, d.y, density) ?: continue
            val offset = Offset(0f, section.width * 0.1f)
            shadow.strokeWidth = section.width * (projection.depth + 0.16f)
            val from = a + d * 0.1f + offset
            val to = b - d * 0.1f + offset
            canvas.drawLine(from.x, from.y, to.x, to.y, shadow)
            if (i > 0) {
                joint.strokeWidth = section.width * 0.58f
                canvas.drawLine(a.x, a.y, a.x, a.y - section.lift, joint)
                canvas.drawCircle(a.x, a.y - section.lift, section.width * 0.28f, joint)
            }
        }
        // Les voitures du premier plan masquent celles de l'arrière-plan.
        for (i in (0 until points.lastIndex).sortedBy { points[it].y + points[it + 1].y }) {
            val first = points[i]
            val last = points[i + 1]
            val delta = last - first
            val section = projection.section(delta.x, delta.y, density) ?: continue
            val body = when (i) {
                0 -> Body.rear
                points.lastIndex - 1 -> Body.front
                else -> if (i % 2 == 0) Body.motor else Body.trailer
            }
            val gap = delta * 0.023f
            // Les deux cabines sont dessinées vers l'extérieur.
            val start = if (body == Body.rear) last - gap else first + gap
            val end = when (body) {
                Body.rear -> first
                Body.front -> last
                else -> last - gap
            }
            val axis = end - start
            val across = Offset(section.acrossX, section.acrossY)
            val down = Offset(0f, section.lift)
            if (section.lift > 0.2f) {
                val near = if (across.y >= 0f) across else -across
                // Faire passer les parois sous le bord du pavillon pour éviter une fente d'un pixel.
                val wall = down * 1.10f
                if (abs(axis.x) > 0.3f) {
                    val panel = when (body) {
                        Body.front -> front
                        Body.rear -> rear
                        else -> side
                    }
                    face(canvas, panel, start + near * 0.5f - wall, axis, wall)
                }
                if (abs(across.x) > 0.3f) {
                    val tip = if (axis.y > 0f) end else start
                    val panel = if (axis.y > 0f && body != Body.motor) body else Body.trailer
                    face(canvas, ends.getValue(panel), tip - across * 0.5f - wall, across, wall)
                }
            }
            val top = if (section.lift < density) flatCabins[body] else null
            face(canvas, top ?: roofs.getValue(body), start - across * 0.5f - down, axis, across)
        }
    }

    private fun car(body: Body, flat: Boolean = false): Bitmap {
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
            val corner = 7f
            val nose = if (flat) 57f else if (cab) 21f else corner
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
        shell(0f, steel)
        shell(4f, tint)
        val end = if (flat) 251f else 311f
        ink.shader = LinearGradient(0f, 11f, 0f, 117f,
            intArrayOf(alloy, rim, 0xFFDCE6EB.toInt(), alloy), floatArrayOf(0f, 0.18f, 0.72f, 1f), Shader.TileMode.CLAMP)
        panel(9f, 11f, end - 9f, 106f, 9f, Color.WHITE)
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
            if (!flat) {
                panel(254f, 14f, 54f, 100f, 13f, tint)
                panel(275f, 16f, 33f, 96f, 16f, 0xFF25485F.toInt())
                stroke(281f, 31f, 289f, 63f, 4f, alloy)
            }
        }
        if (flat) {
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
        } else if (!cab) {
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
        return TrainPanels.texture(image)
    }
}
