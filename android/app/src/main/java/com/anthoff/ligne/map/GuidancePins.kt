package com.anthoff.ligne.map

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.t
import com.mapbox.geojson.Point
import com.mapbox.maps.MapboxMap
import com.mapbox.maps.ScreenCoordinate
import kotlin.math.roundToInt

/** Le seul libellé superposé en cours de trajet indique où descendre. */
@Composable
internal fun AlightingPin(map: MapboxMap, station: Point, line: LineInfo) {
    val stopPoint by rememberUpdatedState(station)
    var there by remember(map) { mutableStateOf<ScreenCoordinate?>(null) }
    fun project() {
        there = map.pixelForCoordinate(stopPoint)
    }
    DisposableEffect(map) {
        val camera = map.subscribeCameraChanged { project() }
        onDispose { camera.cancel() }
    }
    LaunchedEffect(map, station) { project() }

    val tint = hex(line.colorHex)
    val content = hex(line.textColorHex)
    val outline = Palette.text
    val largeText = LocalDensity.current.fontScale > 1.15f
    // À l'approche, la caméra s'aligne sur le trajet. Ne pas couvrir les voitures devant le voyageur.
    Layout(content = {
        Row(Modifier.background(tint, RoundedCornerShape(24.dp)).border(2.dp, outline, RoundedCornerShape(24.dp))
            .padding(horizontal = if (largeText) 6.dp else 11.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            if (!largeText) Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = content,
                modifier = Modifier.size(15.dp))
            Text(t("Descendez ici"), color = content, fontWeight = FontWeight.ExtraBold, fontSize = 13.sp,
                textAlign = TextAlign.Center)
        }
        Canvas(Modifier.size(7.dp, 12.dp)) {
            drawPath(Path().apply {
                moveTo(size.width, 0f)
                lineTo(0f, center.y)
                lineTo(size.width, size.height)
                close()
            }, tint)
        }
    }) { children, constraints ->
        val gap = 22.dp.roundToPx()
        val free = constraints.copy(minWidth = 0, minHeight = 0)
        val arrow = children[1].measure(free)
        val width = (constraints.maxWidth / 2 - gap - arrow.width - 4.dp.roundToPx()).coerceAtLeast(0)
        val pin = children[0].measure(free.copy(maxWidth = width))
        // Lire la projection au placement, sans recomposer la carte à chaque image.
        layout(constraints.maxWidth, constraints.maxHeight) place@{
            val p = there ?: return@place
            if (!p.x.isFinite() || !p.y.isFinite() || p.x < 0 || p.y < 0) return@place
            val x = p.x.roundToInt()
            val y = p.y.roundToInt()
            val right = x + gap + arrow.width + pin.width <= constraints.maxWidth - 4.dp.roundToPx()
            val tip = if (right) x + gap else x - gap
            pin.place(if (right) tip + arrow.width else tip - arrow.width - pin.width, y - pin.height / 2)
            arrow.placeWithLayer(if (right) tip else tip - arrow.width, y - arrow.height / 2) {
                scaleX = if (right) 1f else -1f
            }
        }
    }
}
