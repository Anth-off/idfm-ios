package com.anthoff.ligne.map

import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.t
import com.mapbox.geojson.Point
import com.mapbox.maps.MapboxMap
import com.mapbox.maps.ScreenCoordinate
import kotlin.math.roundToInt

/** Les bâtiments peuvent cacher le modèle. Le repère reste au point de la rame, y compris
 * pendant un zoom ou une rotation, indépendamment du centrage de la caméra sur le quai. */
@Composable
internal fun GuidancePins(
    map: MapboxMap, vehicle: Point?, station: Point?, line: LineInfo,
    state: StopState, direction: Double?, reduced: Boolean,
) {
    val vehiclePoint by rememberUpdatedState(vehicle)
    val stopPoint by rememberUpdatedState(station)
    var here by remember(map) { mutableStateOf<ScreenCoordinate?>(null) }
    var there by remember(map) { mutableStateOf<ScreenCoordinate?>(null) }
    var bearing by remember(map) { mutableDoubleStateOf(0.0) }
    fun project() {
        here = vehiclePoint?.let { map.pixelForCoordinate(it) }
        there = stopPoint?.let { map.pixelForCoordinate(it) }
        bearing = map.cameraState.bearing
    }
    DisposableEffect(map) {
        val camera = map.subscribeCameraChanged { project() }
        onDispose { camera.cancel() }
    }
    LaunchedEffect(map, vehicle, station) { project() }

    val tint = hex(line.colorHex)
    val content = hex(line.textColorHex)
    val outline = Palette.text
    val docked = state is StopState.Docked
    val leaving = state is StopState.Departing
    val arriving = state is StopState.Arriving
    val pulse = if (vehicle != null && !reduced && docked) {
        rememberInfiniteTransition(label = "quai").animateFloat(0f, 1f,
            infiniteRepeatable(tween(1600, easing = LinearEasing)), label = "ondes")
    } else null
    val scale by animateFloatAsState(
        when {
            reduced -> 1f
            arriving -> 0.92f
            leaving -> 1.08f
            else -> 1f
        },
        animationSpec = if (reduced) snap() else spring(dampingRatio = 0.74f), label = "freinage",
    )
    val symbol = when (line.mode) {
        TransitMode.bus -> Icons.Rounded.DirectionsBus
        TransitMode.tram -> Icons.Rounded.Tram
        TransitMode.metro -> Icons.Rounded.Subway
        TransitMode.cable -> Icons.Rounded.DirectionsTransit
        else -> Icons.Rounded.Train
    }
    val shape = RoundedCornerShape(12.dp)
    if (vehicle != null) Box(
        Modifier.atPoint { here }.size(40.dp).drawBehind {
            pulse?.let {
                repeat(2) { i ->
                    val phase = (it.value + i * 0.5f) % 1f
                    val extra = 23.dp.toPx() * phase
                    val r = 13.dp.toPx() + extra * 0.6f
                    drawRoundRect(tint.copy(alpha = 0.8f * (1f - phase)), Offset(-extra, -extra),
                        Size(size.width + extra * 2, size.height + extra * 2), CornerRadius(r), style = Stroke(2.dp.toPx()))
                }
            }
            if (!reduced && !docked && direction != null) {
                rotate((direction - bearing - 90).toFloat()) {
                    for (i in -1..1) {
                        val y = center.y + i * 5.dp.toPx()
                        val length = (if (leaving) 22 else 13) + if (i == 0) 7 else 0
                        drawLine(tint.copy(alpha = 0.88f), Offset(-length.dp.toPx(), y), Offset(2.dp.toPx(), y),
                            2.dp.toPx())
                    }
                }
            }
        }.graphicsLayer {
            scaleX = scale
            scaleY = 1f + (1f - scale) / 2f
            this.shape = shape
            shadowElevation = 6.dp.toPx()
            ambientShadowColor = tint
            spotShadowColor = tint
        }.background(tint, shape).border(2.5.dp, outline, shape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(symbol, line.displayName, tint = content, modifier = Modifier.size(22.dp))
    }
    if (station != null) {
        Column(Modifier.atPoint(above = true) { there }, horizontalAlignment = Alignment.CenterHorizontally) {
            Row(Modifier.background(tint, RoundedCornerShape(24.dp)).border(2.dp, outline, RoundedCornerShape(24.dp))
                .padding(horizontal = 11.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = content, modifier = Modifier.size(15.dp))
                Text(t("Descendez ici"), color = content, fontWeight = FontWeight.ExtraBold, fontSize = 13.sp)
            }
            Canvas(Modifier.size(12.dp, 7.dp)) {
                drawPath(Path().apply {
                    moveTo(0f, 0f)
                    lineTo(size.width, 0f)
                    lineTo(center.x, size.height)
                    close()
                }, tint)
            }
        }
    }
}

/** Lire la projection au placement, sans recomposer la carte à chaque image. */
private fun Modifier.atPoint(above: Boolean = false, point: () -> ScreenCoordinate?) = layout { measurable, constraints ->
    val pin = measurable.measure(constraints.copy(minWidth = 0, minHeight = 0))
    layout(constraints.maxWidth, constraints.maxHeight) place@{
        val p = point() ?: return@place
        if (p.x.isFinite() && p.y.isFinite()) {
            val x = p.x.roundToInt() - pin.width / 2
            val y = p.y.roundToInt() - if (above) pin.height + 21.dp.roundToPx() else pin.height / 2
            pin.place(if (above) x.coerceIn(0, constraints.maxWidth - pin.width) else x, y)
        }
    }
}
