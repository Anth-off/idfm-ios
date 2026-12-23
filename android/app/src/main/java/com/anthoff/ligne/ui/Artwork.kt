package com.anthoff.ligne.ui

import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.anthoff.ligne.LigneApplication

/** Le même tracé que AppMark sur l'écran de bienvenue de l'iPhone. */
@Composable
fun AppMark(side: Dp) {
    val shape = RoundedCornerShape(side * 0.225f)
    Canvas(Modifier.size(side).clip(shape).background(Palette.background).border(0.5.dp, Palette.stroke, shape)) {
        val w = size.width
        fun p(x: Int, y: Int) = Offset(x * w / 1024, y * w / 1024)
        val streets = listOf(p(160, 0) to p(420, 1024), p(690, 0) to p(560, 1024),
            p(0, 340) to p(1024, 550), p(0, 810) to p(1024, 640))
        for ((a, b) in streets) drawLine(Color(0xFF1C202A), a, b, w * 0.022f)
        listOf(p(210, 330), p(330, 470), p(535, 585), p(720, 690), p(860, 800)).zipWithNext { a, b ->
            drawLine(Color(0xFFD4D400), a, b, w * 0.065f, StrokeCap.Round)
        }
        drawCircle(Palette.text, w * 0.06f, p(210, 330))
        drawCircle(Palette.background, w * 0.029f, p(210, 330))
        drawCircle(Palette.text, w * 0.068f, p(535, 585))
        drawCircle(Palette.position, w * 0.045f, p(535, 585))
    }
}

/** La pastille de position de l'app accompagne les écrans vides. */
@Composable
fun PositionMascot(side: Dp = 106.dp, sad: Boolean = false) {
    val motion = if (!LigneApplication.model.reducedEffects) {
        rememberInfiniteTransition(label = "Mascotte").animateFloat(0f, 1f,
            infiniteRepeatable(tween(1600, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "Respiration")
    } else null
    Canvas(Modifier.size(side)) {
        val s = size.minDimension
        val r = s * 0.31f
        val phase = motion?.value ?: 0.45f
        val ink = Color(0xFF0B1640)
        drawOval(Color.Black.copy(alpha = 0.32f), Offset(0.24f * s, 0.86f * s), Size(0.52f * s, 0.08f * s))
        translate(s / 2, (0.50f - phase * 0.045f) * s) {
            drawCircle(Palette.position.copy(alpha = 0.22f), r + (0.09f + phase * 0.05f) * s, Offset.Zero, style = Stroke(s * 0.021f))
            drawCircle(Color.White, r + s * 0.055f, Offset.Zero)
            drawCircle(Brush.radialGradient(listOf(Color(0xFF6E97FF), Palette.position, Color(0xFF2457D6)),
                Offset(-0.35f * r, -0.4f * r), 1.45f * r), r, Offset.Zero)
            for (sign in listOf(-1f, 1f)) {
                val x = sign * 0.36f * r
                drawOval(Color.White, Offset(x - 0.20f * r, -0.37f * r), Size(0.4f * r, 0.50f * r))
                val look = Offset(x + (phase - 0.5f) * r * 0.12f, if (sad) 0f else -r * 0.08f)
                drawCircle(ink, 0.11f * r, look)
                drawCircle(Color.White, 0.034f * r, look + Offset(0.04f * r, -0.04f * r))
            }
            val mouth = Path().apply {
                moveTo(-0.22f * r, 0.36f * r)
                quadraticTo(0f, (if (sad) 0.16f else 0.60f) * r, 0.22f * r, 0.36f * r)
            }
            drawPath(mouth, ink, style = Stroke(0.07f * r, cap = StrokeCap.Round))
        }
    }
}
