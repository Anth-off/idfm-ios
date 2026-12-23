package com.anthoff.ligne.pass

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.Palette

/** Même tracé et même talon décoratif que sur l’iPhone. Aucune donnée n'est encodée. */
@Composable
internal fun PassTicket() {
    val ink = passInk
    val accent = Palette.accent
    BoxWithConstraints(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp))) {
        val perforated = maxWidth >= 280.dp && LocalDensity.current.fontScale <= 1.25f
        Canvas(Modifier.matchParentSize()) {
            val x = size.width - 68.dp.toPx()
            val white = Color.White
            drawRect(Brush.linearGradient(listOf(ink, Color(0xFF092059))))
            drawRect(Brush.radialGradient(listOf(accent.copy(alpha = 0.55f), Color.Transparent),
                Offset(0f, size.height), 170.dp.toPx()))
            if (perforated) {
                val r = 8.dp.toPx()
                drawLine(white.copy(alpha = 0.65f), Offset(x, r), Offset(x, size.height - r), 1.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())))
                val trail = intArrayOf(1, 3, 1, 1, 4, 2, 1, 2, 3, 1)
                var y = 17.dp.toPx()
                var i = 0
                while (y < size.height - 18.dp.toPx()) {
                    val h = trail[i++ % trail.size].dp.toPx()
                    drawRect(white.copy(alpha = 0.86f), Offset(x + 16.dp.toPx(), y), Size(36.dp.toPx(), h))
                    y += h + 2.dp.toPx()
                }
                for (cy in listOf(0f, size.height)) drawCircle(Color(0xFF0B2053), r, Offset(x, cy))
            }
        }
        Column(Modifier.fillMaxWidth().padding(end = if (perforated) 68.dp else 0.dp)
            .padding(horizontal = 22.dp, vertical = 19.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text("MON RÉSEAU IDF", color = Color.White, fontWeight = FontWeight.Bold,
                fontSize = 11.sp, letterSpacing = 1.7.sp)
            Text("Pass Réseau", color = Color.White, style = Fonts.display(if (this@BoxWithConstraints.maxWidth < 326.dp) 29.sp else 34.sp),
                modifier = Modifier.semantics { heading() })
            Canvas(Modifier.padding(top = 5.dp).fillMaxWidth().height(20.dp)) {
                val w = size.width
                val top = 6.dp.toPx()
                val bottom = 14.dp.toPx()
                val path = Path().apply {
                    moveTo(top, bottom)
                    lineTo(w * 0.39f, bottom)
                    lineTo(w * 0.39f + 10.dp.toPx(), top)
                    lineTo(w - 7.dp.toPx(), top)
                }
                drawPath(path, Color.White.copy(alpha = 0.85f), style = Stroke(3.dp.toPx()))
                listOf(Offset(top, bottom), Offset(w * 0.30f, bottom), Offset(w * 0.65f, top),
                    Offset(w - 7.dp.toPx(), top)).forEachIndexed { index, point ->
                    val radius = if (index == 3) 5.dp.toPx() else 3.5.dp.toPx()
                    drawCircle(if (index == 3) Color.White else ink, radius, point)
                    drawCircle(Color.White, radius, point, style = Stroke(2.dp.toPx()))
                }
            }
        }
    }
}
