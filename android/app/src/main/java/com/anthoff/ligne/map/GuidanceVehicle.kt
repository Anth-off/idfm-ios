package com.anthoff.ligne.map

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import com.anthoff.ligne.core.CarriagePath
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.LiveMap3D
import com.anthoff.ligne.core.VehicleShape
import com.anthoff.ligne.ui.hex
import com.mapbox.geojson.Point
import com.mapbox.maps.MapboxMap
import com.mapbox.maps.ScreenCoordinate
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

private fun ScreenCoordinate.visibleOffset(): Offset? =
    if (x.isFinite() && y.isFinite() && x >= 0.0 && y >= 0.0) Offset(x.toFloat(), y.toFloat()) else null

private fun screenAxis(bearing: Double, pitch: Double): Offset {
    val angle = Math.toRadians(bearing)
    return Offset(sin(angle).toFloat(), (-cos(angle) * cos(Math.toRadians(pitch))).toFloat())
}

/** Un seul dessin au-dessus des bâtiments. Les projections Mapbox intègrent le zoom, le cap et le cadrage. */
@Composable
internal fun GuidanceVehicle(
    map: MapboxMap, line: LineInfo, formation: VehicleShape, route: List<Point>,
    position: Coordinate, heading: Double?, reduced: Boolean,
) {
    val track = remember(route) { CarriagePath(route.map { Coordinate(it.latitude(), it.longitude()) }) }
    val target = remember(track, position) { track.locate(position).toFloat() }
    val nearTrack = remember(track, target, position) { track.near(target.toDouble(), position) }
    val motion = remember(track) { Animatable(target) }
    val artwork = remember(formation.kind, line.colorHex) { VehicleArtwork.of(formation.kind, hex(line.colorHex).toArgb()) }
    val camera = remember(map) { mutableStateOf(map.cameraState) }
    DisposableEffect(map) {
        val observation = map.subscribeCameraChanged { camera.value = map.cameraState }
        onDispose { observation.cancel() }
    }
    LaunchedEffect(motion, target, reduced) {
        if (reduced || abs(target - motion.value) > 85f) motion.snapTo(target)
        else motion.animateTo(target, tween(850, easing = LinearEasing))
    }
    val label = line.displayName
    Canvas(Modifier.fillMaxSize().semantics { contentDescription = label }) {
        val view = camera.value
        val length = formation.displayLength(view.zoom, position.latitude, (size.width / density).toDouble())
        if (formation.cars == 1) {
            val pose = if (nearTrack) track.pose(motion.value.toDouble(), formation.length) else null
            val center = pose?.first ?: position
            val pixel = map.pixelForCoordinate(Point.fromLngLat(center.longitude, center.latitude))
                .visibleOffset() ?: return@Canvas
            val bearing = (pose?.second ?: heading ?: 90.0) - view.bearing
            val span = length.toFloat() * density
            val body = if (formation.hasVolume) {
                val half = screenAxis(bearing, view.pitch) * (span / 2f)
                listOf(pixel - half, pixel + half)
            } else rigidBody(pixel, bearing, span, view.pitch)
            drawIntoCanvas { artwork.draw(it.nativeCanvas, body, density, view.pitch) }
            return@Canvas
        }
        val metres = LiveMap3D.metersPerPoint(view.zoom, position.latitude)
        // Modifier la longueur échantillonnée, jamais les écarts à la courbe après projection.
        val span = length * metres
        val anchors = if (nearTrack) track.anchors(motion.value.toDouble(), span, formation.cars) else emptyList()
        val joints = if (anchors.isNotEmpty()) {
            val projected = map.pixelsForCoordinates(anchors.map { Point.fromLngLat(it.longitude, it.latitude) })
                .map { it.visibleOffset() }
            if (projected.size != anchors.size || projected.none { it != null }) return@Canvas
            // Hors du cadre, Mapbox peut renvoyer (-1, -1). Prolonger la voie depuis le point
            // visible le plus proche, sinon la cabine s'étire jusqu'au coin supérieur gauche.
            List(formation.cars + 1) { i ->
                val j = i + 1
                projected[j] ?: run {
                    val end = anchors[j]
                    val k = projected.indices.filter { projected[it] != null }.minBy { anchors[it].distance(end) }
                    val axis = screenAxis(anchors[k].bearing(end) - view.bearing, view.pitch)
                    projected[k]!! + axis * (anchors[k].distance(end) / metres * density).toFloat()
                }
            }
        } else {
            // Tracé absent ou recalage en dehors de la voie. Garder la position du guidage.
            val vehicle = map.pixelForCoordinate(Point.fromLngLat(position.longitude, position.latitude))
                .visibleOffset() ?: return@Canvas
            val axis = screenAxis((heading ?: 90.0) - view.bearing, view.pitch)
            List(formation.cars + 1) { i ->
                vehicle + axis * (length.toFloat() * density * (i.toFloat() / formation.cars - 0.5f))
            }
        }
        drawIntoCanvas { artwork.draw(it.nativeCanvas, joints, density, view.pitch) }
    }
}
