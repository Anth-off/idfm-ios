package com.anthoff.ligne.map

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.ui.*
import com.mapbox.geojson.*
import com.mapbox.maps.*
import com.mapbox.maps.extension.style.layers.addLayer
import com.mapbox.maps.extension.style.layers.generated.circleLayer
import com.mapbox.maps.extension.style.layers.generated.lineLayer
import com.mapbox.maps.extension.style.sources.addSource
import com.mapbox.maps.extension.style.sources.generated.GeoJsonSource
import com.mapbox.maps.extension.style.sources.generated.geoJsonSource
import com.mapbox.maps.extension.style.sources.getSourceAs
import com.mapbox.maps.plugin.animation.MapAnimationOptions
import com.mapbox.maps.plugin.animation.easeTo
import com.mapbox.maps.plugin.compass.compass
import com.mapbox.maps.plugin.scalebar.scalebar
import kotlin.math.*

private fun Coordinate.point() = Point.fromLngLat(longitude, latitude)

/** Les coordonnées de la rame viennent du même calcul que les consignes, même sans signal GPS. */
@Composable
fun RouteMap(journey: Journey, progress: TripProgress? = null) {
    val context = LocalContext.current
    val paths = remember(journey.id) {
        journey.legs.map { leg ->
            val route = leg.path.takeIf { it.size > 1 } ?: leg.stops.mapNotNull { it.coordinate }.takeIf { it.size > 1 }
                ?: listOfNotNull(leg.from?.coordinate, leg.to?.coordinate)
            route.map { it.point() } to (leg.line?.let { hex(it.colorHex) } ?: Palette.walk)
        }
    }
    val points = remember(paths) { paths.flatMap { it.first } }
    if (points.isEmpty()) return
    key(journey.id) {
        val map = remember {
            val left = points.minOf { it.longitude() }
            val right = points.maxOf { it.longitude() }
            val north = points.maxOf { it.latitude() }
            val south = points.minOf { it.latitude() }
            val center = Point.fromLngLat((left + right) / 2, (north + south) / 2)
            val extent = max(right - left, (north - south) * 2.8).coerceAtLeast(0.001)
            val start = CameraOptions.Builder().center(progress?.position?.point() ?: center)
                .zoom(if (progress == null) log2(168.0 / extent).coerceIn(6.0, 16.0) else 15.0).build()
            MapView(context, MapInitOptions(context, cameraOptions = start, styleUri = null))
        }
        var style by remember { mutableStateOf<Style?>(null) }
        DisposableEffect(map) {
            var disposed = false
            map.scalebar.enabled = false
            map.compass.enabled = false
            map.mapboxMap.loadStyle(Style.DARK) { loaded ->
                if (disposed) return@loadStyle
                paths.forEachIndexed { index, (line, color) ->
                    if (line.size < 2) return@forEachIndexed
                    val name = "trajet-$index"
                    loaded.addSource(geoJsonSource(name) { geometry(LineString.fromLngLats(line)) })
                    loaded.addLayer(lineLayer("contour-$index", name) { lineColor(Palette.background.toArgb()); lineWidth(8.0) })
                    loaded.addLayer(lineLayer("voie-$index", name) { lineColor(color.toArgb()); lineWidth(5.0) })
                }
                val stops = journey.legs.flatMap { leg -> leg.stops.mapNotNull { it.coordinate?.point() } }
                    .plus(listOf(points.first(), points.last())).map { Feature.fromGeometry(it) }
                loaded.addSource(geoJsonSource("arrets") { featureCollection(FeatureCollection.fromFeatures(stops)) })
                loaded.addLayer(circleLayer("stations", "arrets") {
                    circleColor("#FFFFFF"); circleStrokeColor("#0B112A"); circleStrokeWidth(1.5); circleRadius(4.0)
                })
                if (progress != null) {
                    loaded.addSource(geoJsonSource("position") { featureCollection(FeatureCollection.fromFeatures(emptyList())) })
                    loaded.addLayer(circleLayer("cible", "position") {
                        circleColor("#367BFF"); circleRadius(8.0); circleStrokeColor("#FFFFFF"); circleStrokeWidth(3.0)
                    })
                }
                style = loaded
            }
            onDispose { disposed = true; map.onDestroy() }
        }
        LaunchedEffect(style, progress?.position) {
            val point = progress?.position?.point() ?: return@LaunchedEffect
            val loaded = style ?: return@LaunchedEffect
            loaded.getSourceAs<GeoJsonSource>("position")?.geometry(point)
            map.mapboxMap.easeTo(CameraOptions.Builder().center(point).build(), MapAnimationOptions.mapAnimationOptions { duration(850) })
        }
        Box(Modifier.fillMaxWidth().height(222.dp).clip(RoundedCornerShape(22.dp)).background(Palette.surface)) {
            AndroidView(factory = { map }, modifier = Modifier.matchParentSize())
            if (progress?.position != null) Text(t(if (progress.positionIsEstimated) "Position estimée" else "Position GPS"),
                fontSize = 12.sp, color = Palette.text, modifier = Modifier.align(Alignment.TopStart).padding(10.dp)
                    .background(Palette.background.copy(alpha = 0.88f), RoundedCornerShape(20.dp)).padding(10.dp, 5.dp))
        }
    }
}
