package com.anthoff.ligne.guidance

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import com.anthoff.ligne.core.CarriagePath
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.RailFormation
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.map.TrainArtwork
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.hex

/** Quand il n'y a pas de fond de carte, le tracé et les arrêts restent ceux de l'itinéraire. */
@Composable
internal fun RouteDiagram(journey: Journey, progress: TripProgress, top: Int, bottom: Int) {
    val sections = remember(journey) {
        journey.legs.map { leg ->
            val points = leg.path.takeIf { it.size > 1 } ?: leg.stops.mapNotNull { it.coordinate }.takeIf { it.size > 1 }
                ?: listOfNotNull(leg.from?.coordinate, leg.to?.coordinate)
            points to (leg.line?.let { hex(it.colorHex) } ?: Palette.walk)
        }
    }
    val stops = remember(journey) { journey.legs.flatMap { it.stops.mapNotNull { stop -> stop.coordinate } } }
    val points = remember(sections) { sections.flatMap { it.first } }
    if (points.isEmpty()) return
    val section = sections.getOrNull(progress.legIndex ?: -1)
    val formation = if (progress.phase == TripProgress.Phase.riding) RailFormation.of(progress.leg?.line) else null
    val rail = remember(section, formation) {
        if (section != null && formation != null) CarriagePath(section.first) to TrainArtwork(section.second.toArgb())
        else null
    }
    val left = points.minOf { it.longitude }
    val north = points.maxOf { it.latitude }
    val dx = (points.maxOf { it.longitude } - left) * kotlin.math.cos(Math.toRadians(north))
    val dy = north - points.minOf { it.latitude }
    Canvas(Modifier.fillMaxSize()) {
        val available = size.height - top - bottom
        if (available < 1f) return@Canvas
        val scale = minOf(size.width * 0.8 / dx.coerceAtLeast(0.00001), available * 0.72 / dy.coerceAtLeast(0.00001))
        fun project(p: Coordinate) = Offset(
            (size.width / 2 + ((p.longitude - left) * kotlin.math.cos(Math.toRadians(north)) - dx / 2) * scale).toFloat(),
            (top + available / 2 + (north - p.latitude - dy / 2) * scale).toFloat(),
        )
        for ((path, color) in sections) {
            val shape = Path()
            path.map { project(it) }.forEachIndexed { index, p ->
                if (index == 0) shape.moveTo(p.x, p.y) else shape.lineTo(p.x, p.y)
            }
            drawPath(shape, color, style = Stroke(5 * density, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        for (stop in stops) {
            drawCircle(Palette.background, 4.5f * density, project(stop))
            drawCircle(Palette.text, 2.8f * density, project(stop))
        }
        progress.position?.let { point ->
            if (rail != null && formation != null) {
                val (track, train) = rail
                val distance = track.locate(point)
                if (track.near(distance, point)) {
                    val width = minOf(formation.cars * 13f * density, available * 0.7f, size.width * 0.3f)
                    val joints = track.anchors(distance, width * 111_195.0 / scale, formation.cars).drop(1).map(::project)
                    drawIntoCanvas { train.draw(it.nativeCanvas, joints, density) }
                    return@Canvas
                }
            }
            drawCircle(Palette.position.copy(alpha = 0.34f), 19 * density, project(point))
            drawCircle(Palette.text, 10 * density, project(point))
            drawCircle(Palette.position, 7 * density, project(point))
        }
    }
}
