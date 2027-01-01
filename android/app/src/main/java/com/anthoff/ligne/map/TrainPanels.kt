package com.anthoff.ligne.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import androidx.core.graphics.createBitmap

/** Flancs et faces d'extrémité des voitures. Les montants restent contrastés aux petits niveaux de zoom. */
internal object TrainPanels {
    private val chassis = Color.rgb(16, 29, 42)
    private val metal = Color.rgb(141, 164, 182)
    private val pearl = Color.rgb(235, 243, 246)
    private val glass = Color.rgb(27, 55, 78)
    private val sky = Color.rgb(100, 162, 190)

    /** Préfiltrer les détails fins une seule fois pour éviter le scintillement des montants en mouvement. */
    fun texture(image: Bitmap): Bitmap =
        Bitmap.createScaledBitmap(image, image.width / 2, image.height / 2, true).apply { setHasMipMap(true) }

    private class Panel(width: Int) {
        val image = createBitmap(width, 144)
        val canvas = Canvas(image)
        val ink = Paint(Paint.ANTI_ALIAS_FLAG)

        fun rect(x: Float, y: Float, w: Float, h: Float, color: Int, radius: Float = 0f) {
            ink.color = color
            canvas.drawRoundRect(x, y, x + w, y + h, radius, radius, ink)
        }

        fun window(x: Float, y: Float, w: Float, h: Float) {
            rect(x, y, w, h, chassis, 5f)
            ink.shader = LinearGradient(x, y, x + w * 0.4f, y + h,
                intArrayOf(sky, glass, chassis), null, Shader.TileMode.CLAMP)
            rect(x + 2, y + 3, w - 4, h - 6, Color.WHITE, 4f)
            ink.shader = null
        }
    }

    fun side(tint: Int, front: Boolean? = null): Bitmap = with(Panel(448)) {
        rect(0f, 0f, 448f, 131f, chassis, 6f)
        rect(3f, 0f, 442f, 119f, metal)
        rect(4f, 3f, 440f, 94f, pearl)
        rect(4f, 9f, 440f, 10f, tint)
        rect(4f, 88f, 440f, 22f, tint)
        rect(6f, 109f, 436f, 4f, metal)
        // Deux bogies et un coffre sous le plancher.
        for (x in listOf(26f, 348f)) {
            rect(x, 120f, 74f, 24f, chassis, 9f)
            rect(x + 8, 126f, 58f, 5f, metal, 2f)
        }
        rect(139f, 122f, 170f, 16f, chassis, 4f)
        for (x in listOf(14f, 50f, 159f, 194f, 229f, 264f)) window(x, 27f, 30f, 51f)
        // Portes doubles aux couleurs de la ligne, baies et joint central.
        for (x in listOf(87f, 301f)) {
            rect(x, 12f, 65f, 108f, chassis, 4f)
            rect(x + 3, 14f, 59f, 102f, tint, 3f)
            window(x + 8, 24f, 20f, 52f)
            window(x + 37, 24f, 20f, 52f)
            rect(x + 30, 17f, 5f, 98f, chassis)
            rect(x + 5, 113f, 55f, 5f, pearl)
        }
        if (front != null) {
            rect(370f, 0f, 78f, 116f, tint, 6f)
            window(382f, 10f, 66f, 69f)
            rect(407f, 82f, 38f, 18f, if (front) 0xFFFFEF99.toInt() else 0xFFFF3641.toInt(), 6f)
        } else {
            window(373f, 27f, 30f, 51f)
            window(409f, 27f, 30f, 51f)
        }
        texture(image)
    }

    fun end(tint: Int, front: Boolean?): Bitmap = with(Panel(128)) {
        rect(0f, 0f, 128f, 136f, chassis, 9f)
        if (front == null) {
            rect(8f, 0f, 112f, 112f, metal, 5f)
            rect(24f, 16f, 80f, 106f, chassis, 8f)
        } else {
            rect(1f, 0f, 126f, 119f, tint, 12f)
            window(5f, 0f, 118f, 76f)
            rect(61f, 2f, 6f, 73f, chassis)
            rect(19f, 107f, 90f, 7f, pearl, 3f)
            val lights = if (front) 0xFFFFF1AC.toInt() else 0xFFFF3748.toInt()
            for (x in listOf(9f, 91f)) rect(x, 81f, 28f, 17f, lights, 6f)
        }
        texture(image)
    }
}
