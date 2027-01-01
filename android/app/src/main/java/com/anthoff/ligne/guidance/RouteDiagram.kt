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
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.core.VehicleShape
import com.anthoff.ligne.map.VehicleArtwork
import com.anthoff.ligne.map.rigidBody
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
    val formation = VehicleShape.during(progress)
    val drawing = remember(section, formation) {
        if (section != null && formation != null) CarriagePath(section.first) to VehicleArtwork.of(formation.kind, section.second.toArgb())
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
            if (drawing != null && formation != null) {
                val (track, vehicle) = drawing
                val distance = track.locate(point)
                if (formation.cars == 1) {
                    val pose = if (track.near(distance, point)) track.pose(distance, formation.length) else null
                    val heading = pose?.second ?: progress.nextStop?.coordinate?.let { point.bearing(it) } ?: 90.0
                    val width = minOf(if (formation.kind == VehicleShape.Kind.bus) 42f else 26f,
                        available * 0.6f / density, size.width * 0.25f / density)
                    val body = rigidBody(project(pose?.first ?: point), heading, width * density)
                    drawIntoCanvas { vehicle.draw(it.nativeCanvas, body, density) }
                    return@Canvas
                }
                if (track.near(distance, point)) {
                    val width = minOf(formation.cars * 13f * density, available * 0.7f, size.width * 0.3f)
                    val joints = track.anchors(distance, width * 111_195.0 / scale, formation.cars).drop(1).map(::project)
                    drawIntoCanvas { vehicle.draw(it.nativeCanvas, joints, density) }
                    return@Canvas
                }
            }
            val color = if (progress.phase == TripProgress.Phase.waiting && progress.positionIsEstimated)
                Palette.muted else Palette.position
            drawCircle(color.copy(alpha = 0.34f), 19 * density, project(point))
            drawCircle(Palette.text, 10 * density, project(point))
            drawCircle(color, 7 * density, project(point))
        }
    }
}
