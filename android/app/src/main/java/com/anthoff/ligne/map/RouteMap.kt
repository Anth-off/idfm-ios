@file:OptIn(com.mapbox.maps.MapboxExperimental::class)

package com.anthoff.ligne.map

import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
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
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.PolylineMath
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.RideMapPolicy
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.LiveMap3D
import com.anthoff.ligne.core.LiveVehicleModel
import com.anthoff.ligne.core.RailFormation
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.core.cssColorOf
import com.anthoff.ligne.ui.*
import com.google.gson.JsonArray
import com.mapbox.bindgen.Value
import com.mapbox.geojson.*
import com.mapbox.maps.*
import com.mapbox.maps.extension.style.layers.addLayer
import com.mapbox.maps.extension.style.expressions.generated.Expression
import com.mapbox.maps.extension.style.layers.generated.circleLayer
import com.mapbox.maps.extension.style.layers.generated.lineLayer
import com.mapbox.maps.extension.style.sources.addSource
import com.mapbox.maps.extension.style.sources.generated.GeoJsonSource
import com.mapbox.maps.extension.style.sources.generated.geoJsonSource
import com.mapbox.maps.extension.style.sources.getSourceAs
import com.mapbox.maps.plugin.animation.MapAnimationOptions
import com.mapbox.maps.plugin.animation.easeTo
import com.mapbox.maps.plugin.attribution.attribution
import com.mapbox.maps.plugin.compass.compass
import com.mapbox.maps.plugin.logo.logo
import com.mapbox.maps.plugin.scalebar.scalebar
import kotlin.math.*

private fun Coordinate.point() = Point.fromLngLat(longitude, latitude)

/** Les coordonnées de la rame viennent du même calcul que les consignes, même sans signal GPS. */
@Composable
fun RouteMap(journey: Journey, progress: TripProgress? = null) {
    var expanded by remember(journey.id) { mutableStateOf(false) }
    if (expanded) Dialog(onDismissRequest = { expanded = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        RouteCanvas(journey, progress, true) { expanded = false }
    } else RouteCanvas(journey, progress, false) { expanded = true }
}

@Composable
internal fun RouteCanvas(
    journey: Journey, progress: TripProgress?, expanded: Boolean,
    topInset: Int = 0, bottomInset: Int = 0, behindPanel: Boolean = false,
    stopState: StopState = StopState.Moving, now: Date = Date.now(), reduced: Boolean = false, toggle: () -> Unit,
) {
    val context = LocalContext.current
    var follow by remember { mutableStateOf(progress != null) }
    val formation = if (progress?.phase == TripProgress.Phase.riding) RailFormation.of(progress.leg?.line) else null
    var relief by remember { mutableStateOf(expanded && progress != null && (behindPanel || formation == null)) }
    val shape = if (expanded) RoundedCornerShape(0.dp) else RoundedCornerShape(22.dp)
    val size = if (expanded) Modifier.fillMaxSize() else Modifier.fillMaxWidth().height(222.dp)
    // Changer de train conserve l'identifiant du trajet, mais peut changer le tracé et les quais.
    val routeKey = journey.id to journey.legs.map { it.vehicleJourneyID }
    val models = remember(routeKey) {
        journey.lines.filter { RailFormation.of(it) == null }.map { LiveVehicleModel.of(it.mode, it.code) }.distinct()
    }
    val paths = remember(routeKey) {
        journey.legs.map { leg ->
            val route = leg.path.takeIf { it.size > 1 } ?: leg.stops.mapNotNull { it.coordinate }.takeIf { it.size > 1 }
                ?: listOfNotNull(leg.from?.coordinate, leg.to?.coordinate)
            route.map { it.point() } to (leg.line?.let { hex(it.colorHex) } ?: Palette.walk)
        }
    }
    val points = remember(paths) { paths.flatMap { it.first } }
    if (points.isEmpty()) return
    key(routeKey) {
        val map = remember {
            val left = points.minOf { it.longitude() }
            val right = points.maxOf { it.longitude() }
            val north = points.maxOf { it.latitude() }
            val south = points.minOf { it.latitude() }
            val center = Point.fromLngLat((left + right) / 2, (north + south) / 2)
            val extent = max(right - left, (north - south) * 2.8).coerceAtLeast(0.001)
            val start = CameraOptions.Builder().center(progress?.position?.point() ?: center)
                .zoom(if (progress == null) log2(168.0 / extent).coerceIn(6.0, 16.0) else if (expanded) 16.8 else 15.0)
                .pitch(if (relief && formation == null) 52.0 else 0.0).build()
            MapView(context, MapInitOptions(context, cameraOptions = start, styleUri = null))
        }
        var style by remember { mutableStateOf<Style?>(null) }
        val density = LocalDensity.current.density
        var rideView by remember { mutableStateOf<RideMapPolicy.View?>(null) }
        var previousHeading by remember { mutableStateOf<Double?>(null) }
        val spacing = with(LocalDensity.current) { 4.dp.toPx() }
        LaunchedEffect(map, bottomInset, spacing) {
            if (behindPanel) {
                val margin = bottomInset + spacing
                map.logo.marginBottom = margin
                map.attribution.marginBottom = margin
            }
        }
        DisposableEffect(map) {
            var disposed = false
            map.scalebar.enabled = false
            map.compass.enabled = false
            map.mapboxMap.loadStyle(if (behindPanel) Style.STANDARD else Style.DARK) { loaded ->
                if (disposed) return@loadStyle
                if (behindPanel) {
                    loaded.setStyleImportConfigProperty("basemap", "lightPreset", Value.valueOf("night"))
                    loaded.setStyleImportConfigProperty("basemap", "showPointOfInterestLabels", Value.valueOf(false))
                }
                paths.forEachIndexed { index, (line, color) ->
                    if (line.size < 2) return@forEachIndexed
                    val name = "trajet-$index"
                    loaded.addSource(geoJsonSource(name) { geometry(LineString.fromLngLats(line)) })
                    if (behindPanel) loaded.addGuidancePath(name, color.toArgb(), journey.legs[index].line == null)
                    else {
                        loaded.addLayer(lineLayer("contour-$index", name) { lineColor(Palette.background.toArgb()); lineWidth(8.0) })
                        loaded.addLayer(lineLayer("voie-$index", name) { lineColor(color.toArgb()); lineWidth(5.0) })
                    }
                }
                if (behindPanel) loaded.addGuidanceStops(journey)
                else {
                    val stops = journey.legs.flatMap { leg -> leg.stops.mapNotNull { it.coordinate?.point() } }
                        .plus(listOf(points.first(), points.last())).map { Feature.fromGeometry(it) }
                    loaded.addSource(geoJsonSource("arrets") { featureCollection(FeatureCollection.fromFeatures(stops)) })
                    loaded.addLayer(circleLayer("stations", "arrets") {
                        circleColor("#FFFFFF"); circleStrokeColor("#0B112A"); circleStrokeWidth(1.5); circleRadius(4.0)
                    })
                }
                if (progress != null) {
                    loaded.addSource(geoJsonSource("position") { featureCollection(FeatureCollection.fromFeatures(emptyList())) })
                    for (train in models) for (suffix in listOf("-nuit", "-livree")) {
                        val name = train.name + suffix
                        loaded.addStyleModel(name, "asset://$name.glb")
                    }
                    if (models.isNotEmpty()) {
                        if (behindPanel) loaded.addVehicleHalo()
                        addTrainModels(loaded, "position", nightGuidance = behindPanel)
                    }
                    loaded.addLayer(circleLayer("cible", "position") {
                        if (behindPanel) filter(Expression.not(Expression.has("modele")))
                        circleColor("#367BFF"); circleRadius(if (expanded && !behindPanel) 5.0 else 8.0)
                        circleStrokeColor("#FFFFFF"); circleStrokeWidth(if (expanded && !behindPanel) 1.5 else 3.0)
                        circleEmissiveStrength(1.0)
                    })
                    if (behindPanel) loaded.addBoardingMarker()
                }
                style = loaded
            }
            onDispose { disposed = true; map.onDestroy() }
        }
        fun zoom(delta: Double) {
            val value = (map.mapboxMap.cameraState.zoom + delta).coerceIn(6.0, 19.0)
            map.mapboxMap.easeTo(CameraOptions.Builder().zoom(value).build(),
                MapAnimationOptions.mapAnimationOptions { duration(320) })
        }
        LaunchedEffect(style, relief) {
            if (style != null && !behindPanel) map.mapboxMap.easeTo(CameraOptions.Builder()
                .pitch(if (relief) 52.0 else 0.0).build(), MapAnimationOptions.mapAnimationOptions { duration(350) })
        }
        LaunchedEffect(style, progress?.position, progress?.phase, follow, relief, progress?.leg?.id, progress?.nextStop?.id, topInset, bottomInset,
            stopState.key, progress?.stopsRemaining, progress?.positionIsEstimated, reduced) {
            val point = progress?.position?.point() ?: return@LaunchedEffect
            val loaded = style ?: return@LaunchedEffect
            val pos = progress.position ?: return@LaunchedEffect
            val feature = Feature.fromGeometry(point)
            val line = progress.leg?.line
            val riding = progress.phase == TripProgress.Phase.riding
            val zoom = map.mapboxMap.cameraState.zoom
            // Suivre la tangente de la voie dans les courbes, même quand le prochain quai est derrière le virage.
            val direction = if (riding) progress.leg?.let { PolylineMath.direction(pos, it.path) } else null
            val bearing = direction?.let { (a, b) -> a.bearing(b) }
                ?: progress.nextStop?.coordinate?.takeIf { pos.distance(it) > 2 }?.let { pos.bearing(it) }
                ?: previousHeading
            if (riding && bearing != null) previousHeading = bearing else if (!riding) previousHeading = null
            val target = if (riding || progress.phase == TripProgress.Phase.arrived) null else progress.nextTransitLeg
            val platform = target?.boardingStop?.coordinate
            if (behindPanel) {
                val marker = platform?.let { coordinate ->
                    target.line?.let { route ->
                        Feature.fromGeometry(coordinate.point()).apply {
                            addStringProperty("badge", loaded.boardingBadge(route))
                            addStringProperty("color", cssColorOf(route.colorHex))
                        }
                    }
                }
                loaded.getSourceAs<GeoJsonSource>("quai")?.featureCollection(FeatureCollection.fromFeatures(listOfNotNull(marker)))
            }
            if (line != null && relief && riding && formation == null) {
                val train = LiveVehicleModel.of(line.mode, line.code)
                val scale = LiveMap3D.modelScale(zoom, train.length, pos.latitude)
                feature.addStringProperty("modele", train.name + "-nuit")
                feature.addStringProperty("livree", train.name + "-livree")
                feature.addStringProperty("color", cssColorOf(line.colorHex))
                if (behindPanel) {
                    val length = train.length * scale / LiveMap3D.metersPerPoint(zoom, pos.latitude)
                    feature.addNumberProperty("halo", (0.3 * length + 10).coerceIn(18.0, 34.0))
                }
                feature.addProperty("angle", JsonArray().apply { add(0); add(0); add(bearing ?: 0.0) })
                feature.addProperty("echelle", JsonArray().apply { repeat(3) { add(scale) } })
            }
            // Une rame articulée remplace le modèle rigide, le point GPS et son halo.
            loaded.getSourceAs<GeoJsonSource>("position")?.let { source ->
                if (formation != null) source.featureCollection(FeatureCollection.fromFeatures(emptyList()))
                else source.feature(feature)
            }
            if (follow) {
                val camera = CameraOptions.Builder().center(point).pitch(if (relief) 52.0 else 0.0)
                if (behindPanel && map.height > topInset + bottomInset) {
                    camera.padding(EdgeInsets(topInset.toDouble(), 0.0, bottomInset.toDouble(), 0.0))
                }
                if (behindPanel) {
                    val view = RideMapPolicy.view(progress, stopState, pos, progress.positionIsEstimated, now, rideView)
                    val heading = bearing ?: map.mapboxMap.cameraState.bearing
                    val width = map.width / density.toDouble()
                    val height = (map.height - topInset - bottomInset).coerceAtLeast(1) / density.toDouble()
                    val landing = progress.leg?.alightingStop?.coordinate
                    when {
                        view == RideMapPolicy.View.relief && line != null -> {
                            val angle = RideMapPolicy.sideBearing(heading)
                            camera.pitch(if (formation == null) RideMapPolicy.reliefPitch else 0.0)
                                .zoom(RideMapPolicy.reliefZoom(line.mode))
                                .bearing(if (rideView != view || reduced) angle else
                                    RideMapPolicy.smoothedBearing(map.mapboxMap.cameraState.bearing, angle, 1.0))
                        }
                        view == RideMapPolicy.View.approach && landing != null -> {
                            val frame = RideMapPolicy.approachFrame(pos, landing, heading, width, height)
                            camera.center(frame.first.point()).bearing(heading).pitch(0.0).zoom(frame.second)
                        }
                        platform != null && pos.distance(platform) < 1200 -> {
                            val frame = RideMapPolicy.approachFrame(pos, platform, 0.0, width, height)
                            camera.center(frame.first.point()).bearing(0.0).pitch(0.0).zoom(frame.second.coerceAtMost(17.0))
                        }
                        else -> camera.pitch(0.0).bearing(0.0).zoom(16.0)
                    }
                    rideView = view
                } else {
                    if (riding && relief && bearing != null) camera.bearing(bearing)
                    if (!relief) camera.bearing(0.0)
                }
                if (reduced) map.mapboxMap.setCamera(camera.build())
                else map.mapboxMap.easeTo(camera.build(), MapAnimationOptions.mapAnimationOptions { duration(850) })
            }
        }
        Box(size.clip(shape).background(Palette.surface)) {
            AndroidView(factory = { map }, modifier = Modifier.matchParentSize())
            if (style != null && progress?.phase == TripProgress.Phase.riding) {
                val leg = progress.leg
                val line = leg?.line
                val position = progress.position
                if (line != null && position != null) {
                    val stop = leg.alightingStop?.takeIf { rideView == RideMapPolicy.View.approach }
                    if (formation != null) {
                        val path = paths.getOrNull(progress.legIndex ?: -1)?.first.orEmpty()
                        key(leg.id) {
                            GuidanceTrain(map.mapboxMap, line, formation, path, position, previousHeading, reduced)
                        }
                    }
                    if (behindPanel && (formation == null || stop?.coordinate != null)) {
                        GuidancePins(map.mapboxMap, if (formation == null) position.point() else null,
                            stop?.coordinate?.point(), line, stopState, previousHeading, reduced)
                    }
                }
            }
            if (!behindPanel) Column(Modifier.align(Alignment.TopEnd).safeDrawingPadding().padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CircleButton(if (expanded) Icons.Rounded.Close else Icons.Rounded.Fullscreen,
                    t(if (expanded) "Fermer" else "Agrandir la carte"), size = 40.dp, onClick = toggle)
                if (expanded) {
                    CircleButton(Icons.Rounded.Add, t("Zoomer")) { zoom(1.0) }
                    CircleButton(Icons.Rounded.Remove, t("Dézoomer")) { zoom(-1.0) }
                    CircleButton(Icons.Rounded.ViewInAr, t("Relief"), tint = if (relief) Palette.live else Palette.text) { relief = !relief }
                    if (progress != null) CircleButton(Icons.Rounded.MyLocation, t("Suivre le trajet"),
                        tint = if (follow) Palette.live else Palette.text) { follow = !follow }
                }
            }
            if (!behindPanel && progress?.position != null) Text(t(if (progress.positionIsEstimated) "Position estimée" else "Position GPS"),
                fontSize = 12.sp, color = Palette.text, modifier = Modifier.align(Alignment.TopStart).padding(10.dp)
                    .background(Palette.background.copy(alpha = 0.88f), RoundedCornerShape(20.dp)).padding(10.dp, 5.dp))
        }
    }
}
