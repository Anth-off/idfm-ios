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
import com.anthoff.ligne.core.VehicleShape
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/** Même dessin sur la carte de guidage, en plein écran et sur le schéma hors ligne. */
internal interface VehicleArtwork {
    fun draw(canvas: Canvas, points: List<Offset>, density: Float, pitch: Double = 0.0)

    companion object {
        fun of(kind: VehicleShape.Kind, tint: Int): VehicleArtwork = when (kind) {
            VehicleShape.Kind.rail -> TrainArtwork(tint)
            VehicleShape.Kind.bus -> BusArtwork(tint, SingleVehicleArtwork(bus(tint)))
            VehicleShape.Kind.cabin -> SingleVehicleArtwork(cabin(tint))
        }
    }
}

/** En relief, la perspective raccourcit l'axe vertical de la route. Garder la silhouette lisible. */
internal fun rigidBody(center: Offset, bearing: Double, length: Float, pitch: Double = 0.0): List<Offset> {
    val angle = Math.toRadians(bearing)
    val axis = Offset(sin(angle).toFloat(), (-cos(angle) * cos(Math.toRadians(pitch))).toFloat())
    val half = axis * (length / (2f * axis.getDistance().coerceAtLeast(0.01f)))
    return listOf(center - half, center + half)
}

/** Une seule texture par livrée, tournée autour de la position et indépendante du zoom du fond. */
private class SingleVehicleArtwork(private val image: Bitmap) : VehicleArtwork {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val frame = RectF()

    override fun draw(canvas: Canvas, points: List<Offset>, density: Float, pitch: Double) {
        val center = (points.first() + points.last()) * 0.5f
        val delta = points.last() - points.first()
        val x = delta.getDistance() / 2f
        if (!x.isFinite() || x < 1f) return
        val y = x * image.height / image.width
        frame.set(-x, -y, x, y)
        canvas.withTranslation(center.x, center.y) {
            rotate(Math.toDegrees(atan2(delta.y, delta.x).toDouble()).toFloat())
            drawBitmap(image, null, frame, paint)
        }
    }
}

private val glass = 0xff102035.toInt()
private val alloy = 0xffa4b7c8.toInt()
private val steel = 0xff516881.toInt()
private val ivory = 0xfff6fbff.toInt()

private class Roof(val canvas: Canvas, val tint: Int) {
    val ink = Paint(Paint.ANTI_ALIAS_FLAG)

    fun panel(left: Float, top: Float, right: Float, bottom: Float, r: Float, color: Int) {
        ink.color = color
        canvas.drawRoundRect(left, top, right, bottom, r, r, ink)
    }

    fun metal(left: Float, top: Float, right: Float, bottom: Float, r: Float) {
        ink.shader = LinearGradient(0f, top, 0f, bottom, intArrayOf(alloy, ivory, 0xffdde8f0.toInt(), alloy),
            floatArrayOf(0f, 0.25f, 0.72f, 1f), Shader.TileMode.CLAMP)
        panel(left, top, right, bottom, r, Color.WHITE)
        ink.shader = null
    }
}

internal fun bus(color: Int, roofOnly: Boolean = false): Bitmap {
    val image = createBitmap(384, if (roofOnly) 120 else 160)
    with(Roof(Canvas(image), color)) {
        if (roofOnly) canvas.translate(0f, -20f)
        // Carrosserie et bandeaux vitrés, avant à droite.
        panel(0f, 24f, 384f, 145f, 24f, 0x91020b17.toInt())
        panel(3f, 20f, 381f, 140f, 22f, glass)
        panel(7f, 24f, 377f, 136f, 19f, ivory)
        panel(11f, 28f, 373f, 132f, 16f, tint)
        if (!roofOnly) for (i in 0..5) {
            val x = 36f + i * 47f
            for (y in listOf(30f, 120f)) panel(x, y, x + 42, y + 10, 3f, glass)
        }
        if (roofOnly) metal(18f, 32f, 353f, 128f, 10f) else metal(29f, 44f, 325f, 116f, 8f)
        // Grille arrière, climatisation à deux ventilateurs, lanterneau.
        panel(16f, 42f, 26f, 118f, 4f, glass)
        repeat(5) { i ->
            val x = 43f + i * 7f
            panel(x, 54f, x + 4, 106f, 2f, steel)
        }
        panel(96f, 50f, 223f, 112f, 8f, steel)
        panel(98f, 49f, 221f, 107f, 7f, ivory)
        for (x in listOf(130f, 188f)) {
            ink.color = steel
            canvas.drawCircle(x, 78f, 23f, ink)
            ink.color = glass
            canvas.drawCircle(x, 78f, 18f, ink)
            ink.color = alloy
            ink.strokeWidth = 4f
            repeat(8) { i ->
                val angle = i * Math.PI / 4
                canvas.drawLine(x, 78f, x + 18 * cos(angle).toFloat(), 78f + 18 * sin(angle).toFloat(), ink)
            }
            ink.color = ivory
            canvas.drawCircle(x, 78f, 6f, ink)
        }
        panel(258f, 57f, 299f, 104f, 6f, steel)
        panel(262f, 60f, 295f, 98f, 4f, 0xffcee0ed.toInt())
        if (roofOnly) {
            panel(344f, 30f, 377f, 130f, 11f, glass)
            panel(353f, 40f, 359f, 120f, 2f, steel)
            return image.vehicleTexture()
        }
        // Pare-brise bombé, rétroviseurs saillants et feux indiquant le sens de marche.
        val windscreen = Path().apply {
            moveTo(316f, 34f)
            cubicTo(369f, 31f, 368f, 34f, 368f, 80f)
            cubicTo(368f, 126f, 369f, 129f, 316f, 126f)
            quadTo(335f, 80f, 316f, 34f)
            close()
        }
        ink.shader = LinearGradient(325f, 48f, 358f, 104f, intArrayOf(glass, 0xff476982.toInt(), glass),
            null, Shader.TileMode.CLAMP)
        canvas.drawPath(windscreen, ink)
        ink.shader = null
        for (y in listOf(0f, 160f)) {
            val sign = if (y == 0f) 1f else -1f
            ink.strokeWidth = 8f
            ink.color = glass
            canvas.drawLine(326f, y + 30f * sign, 347f, y + 8f * sign, ink)
            val top = if (y == 0f) 1f else 143f
            panel(330f, top, 356f, top + 16, 7f, glass)
            panel(333f, top + 3, 353f, top + 12, 4f, ivory)
        }
        for (y in listOf(46f, 114f)) {
            panel(7f, y - 10, 18f, y + 10, 4f, 0xffff3346.toInt())
            panel(363f, y - 10, 376f, y + 10, 5f, 0xfffff2a4.toInt())
        }
    }
    image.setHasMipMap(true)
    return image
}

private fun cabin(color: Int): Bitmap {
    val image = createBitmap(208, 168)
    with(Roof(Canvas(image), color)) {
        panel(25f, 10f, 183f, 166f, 58f, 0x99061122.toInt())
        panel(27f, 6f, 181f, 156f, 56f, ivory)
        panel(32f, 11f, 176f, 151f, 50f, tint)
        panel(40f, 20f, 168f, 142f, 46f, glass)
        metal(58f, 37f, 150f, 125f, 25f)
        panel(4f, 71f, 204f, 91f, 9f, glass)
        panel(6f, 74f, 202f, 84f, 5f, alloy)
        panel(76f, 57f, 132f, 105f, 17f, steel)
        panel(82f, 61f, 126f, 96f, 13f, ivory)
    }
    image.setHasMipMap(true)
    return image
}
