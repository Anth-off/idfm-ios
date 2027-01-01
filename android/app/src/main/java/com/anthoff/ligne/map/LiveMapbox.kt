@file:OptIn(com.mapbox.maps.MapboxExperimental::class)

package com.anthoff.ligne.map

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LiveLine
import com.anthoff.ligne.core.LiveMap3D
import com.anthoff.ligne.core.LiveMapPolicy
import com.anthoff.ligne.core.LiveMapViewport
import com.anthoff.ligne.core.LiveTrack
import com.anthoff.ligne.core.LiveVehicleModel
import com.anthoff.ligne.core.MapAmbiance
import com.anthoff.ligne.core.RideMapPolicy
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.core.VehicleShape
import com.anthoff.ligne.core.smoothHeading
import com.anthoff.ligne.core.smoothPosition
import com.google.gson.JsonArray
import com.mapbox.android.gestures.MoveGestureDetector
import com.mapbox.bindgen.Value
import com.mapbox.geojson.Feature
import com.mapbox.geojson.FeatureCollection
import com.mapbox.geojson.Point
import com.mapbox.maps.CameraOptions
import com.mapbox.maps.EdgeInsets
import com.mapbox.maps.MapInitOptions
import com.mapbox.maps.MapView
import com.mapbox.maps.MapboxMap
import com.mapbox.maps.RenderedQueryGeometry
import com.mapbox.maps.RenderedQueryOptions
import com.mapbox.maps.ScreenBox
import com.mapbox.maps.ScreenCoordinate
import com.mapbox.maps.Style
import com.mapbox.maps.extension.style.expressions.generated.Expression
import com.mapbox.maps.extension.style.layers.addLayer
import com.mapbox.maps.extension.style.layers.generated.circleLayer
import com.mapbox.maps.extension.style.layers.generated.modelLayer
import com.mapbox.maps.extension.style.layers.generated.symbolLayer
import com.mapbox.maps.extension.style.layers.properties.generated.ModelType
import com.mapbox.maps.extension.style.sources.addSource
import com.mapbox.maps.extension.style.sources.generated.GeoJsonSource
import com.mapbox.maps.extension.style.sources.generated.geoJsonSource
import com.mapbox.maps.extension.style.sources.getSourceAs
import com.mapbox.maps.plugin.animation.MapAnimationOptions
import com.mapbox.maps.plugin.animation.easeTo
import com.mapbox.maps.plugin.attribution.attribution
import com.mapbox.maps.plugin.compass.compass
import com.mapbox.maps.plugin.gestures.OnMapClickListener
import com.mapbox.maps.plugin.gestures.OnMoveListener
import com.mapbox.maps.plugin.gestures.gestures
import com.mapbox.maps.plugin.locationcomponent.createDefault2DPuck
import com.mapbox.maps.plugin.locationcomponent.location
import com.mapbox.maps.plugin.logo.logo
import com.mapbox.maps.plugin.scalebar.scalebar
import com.mapbox.maps.toCameraOptions
import kotlin.math.max
import kotlinx.coroutines.delay

/** Ordres donnés à la carte par l'écran (boutons « Suivre ma position », « Centrer sur ce véhicule »). */
class LiveMapCamera {
    internal var map: MapboxMap? = null
    internal var centeredAt = Date.distantPast
    internal var shown: (String) -> Coordinate? = { null }

    fun center(on: Coordinate, zoom: Double? = null) {
        val map = map ?: return
        val camera = CameraOptions.Builder()
            .center(Point.fromLngLat(on.longitude, on.latitude))
            .apply { zoom?.let { zoom(max(it, map.cameraState.zoom)) } }
            .build()
        map.easeTo(camera, MapAnimationOptions.mapAnimationOptions { duration(700) })
    }

    /** Au toucher on conserve l'échelle et l'orientation. La cible permet de suivre le véhicule de trois quarts. */
    fun centerOnVehicle(selection: LiveMapSelection, relief: Boolean, zoomIn: Boolean = true) {
        val map = map ?: return
        val point = shown(selection.id) ?: return
        val threeQuarter = relief && VehicleShape.of(selection.line.info).hasVolume
        val camera = CameraOptions.Builder().center(Point.fromLngLat(point.longitude, point.latitude))
        if (zoomIn) {
            camera.zoom(max(if (relief) 17.1 else 14.5, map.cameraState.zoom))
            if (threeQuarter) {
                selection.vehicle.heading?.let { camera.bearing(RideMapPolicy.sideBearing(it, threeQuarter = true)) }
            }
        }
        if (threeQuarter && (zoomIn || map.cameraState.zoom >= LiveMap3D.modelMinZoom)) {
            camera.pitch(RideMapPolicy.threeQuarterPitch)
        } else if (zoomIn) {
            camera.pitch(if (relief) 48.0 else 0.0)
        }
        centeredAt = Date.now()
        map.easeTo(camera.build(), MapAnimationOptions.mapAnimationOptions { duration(600) })
    }

    fun zoom(delta: Double, relief: Boolean) {
        val map = map ?: return
        val zoom = (map.cameraState.zoom + delta).coerceIn(8.0, 19.0)
        map.easeTo(CameraOptions.Builder().zoom(zoom).pitch(if (relief && zoom >= 15) 48.0 else 0.0).build(),
            MapAnimationOptions.mapAnimationOptions { duration(360) })
    }
}

private const val SOURCE = "vehicules"
private const val DOTS = "vehicules-points"
private const val LABELS = "vehicules-numeros"

private data class SelectedVehicle(
    val id: String, val line: LiveLine, val track: LiveTrack, val position: Coordinate, val heading: Double?,
)

/** Le même dessin qu'en guidage, au-dessus des bâtiments, sans superposer un deuxième modèle 3D. */
@Composable
private fun SelectedVehicleLayer(map: MapboxMap, id: String?, frame: State<SelectedVehicle?>) {
    val vehicle = frame.value?.takeIf { it.id == id } ?: return
    val line = remember(vehicle.line) { vehicle.line.info }
    val route = remember(vehicle.track) {
        (vehicle.track.path?.points ?: vehicle.track.points).map { Point.fromLngLat(it.longitude, it.latitude) }
    }
    // La position de la carte est déjà interpolée à chaque image.
    GuidanceVehicle(map, line, VehicleShape.of(line), route, vehicle.position, vehicle.heading, reduced = true)
}

/**
 * La carte Mapbox (style Standard, lumière du moment) et les véhicules en direct : un point de la couleur de leur
 * ligne qui avance le long de sa trajectoire, avec son numéro de près. Touché, un véhicule ouvre sa fiche.
 */
@Composable
fun LiveMapbox(
    live: LiveMapStore,
    active: Boolean,
    showsUser: Boolean,
    selectedID: String?,
    follow: LiveMapFollow?,
    userPosition: Coordinate?,
    initialCenter: Coordinate?,
    camera: LiveMapCamera,
    viewport: LiveMapViewport,
    onSelect: (String?) -> Unit,
    onUserMoved: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val select by rememberUpdatedState(onSelect)
    val moved by rememberUpdatedState(onUserMoved)
    val mapView = remember {
        val start = initialCenter ?: Coordinate(48.8566, 2.3522)
        MapView(
            context,
            MapInitOptions(
                context,
                cameraOptions = CameraOptions.Builder()
                    .center(Point.fromLngLat(start.longitude, start.latitude))
                    .zoom(if (initialCenter == null) 11.5 else 14.0)
                    .build(),
                styleUri = null,
            ),
        )
    }
    // Mapbox garde ces marges pour le centrage, le zoom et chaque mouvement du suivi.
    // Modifier uniquement les marges préserve le point choisi si on a déplacé la carte à la main.
    LaunchedEffect(mapView, viewport.top, viewport.bottom) {
        val padding = EdgeInsets(viewport.top.toDouble(), 0.0, viewport.bottom.toDouble(), 0.0)
        mapView.mapboxMap.setCamera(CameraOptions.Builder().padding(padding).build())
    }
    val margin = viewport.attributionBottom.toFloat()
    val compassMargin = with(LocalDensity.current) { 144.dp.toPx() }
    LaunchedEffect(mapView, margin, compassMargin) {
        mapView.compass.marginTop = compassMargin
        mapView.logo.marginBottom = margin
        mapView.attribution.marginBottom = margin
    }
    var style by remember { mutableStateOf<Style?>(null) }
    /** Les positions montrées à l'écran : un véhicule ne recule pas quand une nouvelle réponse arrive. */
    val shown = remember { HashMap<String, Coordinate>() }

    DisposableEffect(mapView) {
        val map = mapView.mapboxMap
        var disposed = false
        camera.map = map
        camera.shown = { id -> shown[id] }
        mapView.scalebar.enabled = false
        mapView.compass.enabled = true
        mapView.gestures.rotateEnabled = false
        mapView.gestures.pitchEnabled = false
        map.loadStyle(Style.STANDARD) { loaded ->
            if (disposed) return@loadStyle
            loaded.setStyleImportConfigProperty("basemap", "showPointOfInterestLabels", Value.valueOf(false))
            loaded.setStyleImportConfigProperty("basemap", "showTransitLabels", Value.valueOf(true))
            applyLight(loaded, live)
            for (model in LiveVehicleModel.all) for (suffix in listOf("", "-nuit", "-livree")) {
                val name = model.name + suffix
                loaded.addStyleModel(name, "asset://$name.glb")
            }
            addVehicleLayers(loaded)
            style = loaded
            live.regionChanged(region(map))
        }
        // Le point GPS et les véhicules animés peuvent empêcher Mapbox de devenir inactif.
        // Échantillonner le cadrage, y compris à la fin d'un geste et pendant un suivi.
        var scheduled = false
        val updateRegion = Runnable {
            scheduled = false
            if (!disposed && mapView.width > 0 && mapView.height > 0) live.regionChanged(region(map))
        }
        val motion = map.subscribeCameraChanged {
            if (!disposed && !scheduled) {
                scheduled = mapView.postDelayed(updateRegion, 180L)
            }
        }
        val layout = android.view.View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            mapView.removeCallbacks(updateRegion)
            updateRegion.run()
        }
        mapView.addOnLayoutChangeListener(layout)
        val click = OnMapClickListener { point ->
            val pixel = map.pixelForCoordinate(point)
            val box = ScreenBox(ScreenCoordinate(pixel.x - 24, pixel.y - 24), ScreenCoordinate(pixel.x + 24, pixel.y + 24))
            map.queryRenderedFeatures(RenderedQueryGeometry(box), RenderedQueryOptions(listOf(DOTS), null)) { result ->
                val id = result.value?.firstNotNullOfOrNull { it.queriedFeature.feature.getStringProperty("id") }
                if (!disposed) select(id)
            }
            true
        }
        val move = object : OnMoveListener {
            override fun onMoveBegin(detector: MoveGestureDetector) = moved()
            override fun onMove(detector: MoveGestureDetector): Boolean = false
            override fun onMoveEnd(detector: MoveGestureDetector) = Unit
        }
        mapView.gestures.addOnMapClickListener(click)
        mapView.gestures.addOnMoveListener(move)
        onDispose {
            disposed = true
            motion.cancel()
            mapView.removeCallbacks(updateRegion)
            mapView.removeOnLayoutChangeListener(layout)
            mapView.gestures.removeOnMapClickListener(click)
            mapView.gestures.removeOnMoveListener(move)
            camera.map = null
            camera.shown = { null }
            style = null
            mapView.onDestroy()
        }
    }

    // Votre position (point bleu) : seulement avec l'autorisation, et carte à l'écran.
    LaunchedEffect(showsUser, active) {
        mapView.location.locationPuck = createDefault2DPuck(withBearing = false)
        mapView.location.pulsingEnabled = true
        mapView.location.enabled = showsUser && active
    }

    // La carte suit votre position tant qu'on ne la fait pas glisser.
    LaunchedEffect(follow, userPosition) {
        if (follow == LiveMapFollow.User && userPosition != null) camera.center(userPosition)
    }

    // Lumière du moment (jour, aube, crépuscule, nuit), revue au retour sur la carte.
    LaunchedEffect(style, active, live.light, live.relief) {
        val loaded = style ?: return@LaunchedEffect
        if (active && loaded.isValid()) {
            applyLight(loaded, live)
            mapView.gestures.pitchEnabled = live.relief
            mapView.gestures.rotateEnabled = live.relief
            if (!live.relief) mapView.mapboxMap.setCamera(CameraOptions.Builder().pitch(0.0).bearing(0.0).build())
            for (layer in listOf("caisses", "livrees")) {
                loaded.setStyleLayerProperty(layer, "visibility", Value.valueOf(if (live.relief) "visible" else "none"))
            }
        }
    }

    val reduced by rememberUpdatedState(com.anthoff.ligne.LigneApplication.model.reducedEffects)
    val foreground = remember { mutableStateOf<SelectedVehicle?>(null) }
    val selected by rememberUpdatedState(selectedID)
    val following by rememberUpdatedState(follow)
    // Les véhicules avancent : toutes les secondes de près (numéros visibles), toutes les 3 s de loin.
    LaunchedEffect(style, live.generation, active, live.light, live.relief) {
        val loaded = style ?: return@LaunchedEffect
        if (!active) return@LaunchedEffect
        val response = live.response
        val start = Date.now()
        val tracks = response.vehicles.map { vehicle ->
            vehicle to LiveTrack(vehicle, response.step).holding(shown[vehicle.id], start)
        }
        val alive = response.vehicles.mapTo(HashSet()) { it.id }
        shown.keys.retainAll(alive)
        val dark = ambiance(live).isDark
        var lastCamera = Date.now()
        var lastModelMode: Boolean? = null
        while (loaded.isValid()) {
            val now = Date.now()
            val zoom = mapView.mapboxMap.cameraState.zoom
            val models = live.relief && zoom >= LiveMap3D.modelMinZoom
            if (lastModelMode != models) {
                lastModelMode = models
                loaded.setStyleLayerProperty(LABELS, "visibility", Value.valueOf(if (models) "none" else "visible"))
            }
            var chosen: SelectedVehicle? = null
            val features = ArrayList<Feature>(tracks.size)
            for ((vehicle, track) in tracks) {
                val position = (if (models) track.smoothPosition(now) else track.position(now)) ?: continue
                shown[vehicle.id] = position
                val line = response.lines[vehicle.line]
                val isSelected = vehicle.id == selected
                val feature = Feature.fromGeometry(Point.fromLngLat(position.longitude, position.latitude))
                feature.addStringProperty("id", vehicle.id)
                feature.addStringProperty("color", "#" + (line?.color ?: "8A93A3"))
                feature.addStringProperty("text", "#" + (line?.text ?: "FFFFFF"))
                feature.addStringProperty("label", line?.code ?: "")
                feature.addNumberProperty("stroke", if (isSelected) 3.5 else 1.2)
                feature.addNumberProperty("order", if (isSelected) 1 else 0)
                if (models && isSelected && line != null) {
                    chosen = SelectedVehicle(vehicle.id, line, track, position, track.smoothHeading(now) ?: vehicle.heading)
                    feature.addNumberProperty("opacity", 0.0)
                } else if (models) {
                    feature.addNumberProperty("opacity", 0.045)
                    val model = line?.let { LiveVehicleModel.of(it) } ?: LiveVehicleModel.bus
                    val scale = LiveMap3D.modelScale(zoom, model.length, position.latitude)
                    feature.addStringProperty("modele", model.name + if (dark) "-nuit" else "")
                    feature.addStringProperty("livree", model.name + "-livree")
                    feature.addProperty("angle", JsonArray().apply { add(0); add(0); add(track.smoothHeading(now) ?: 0.0) })
                    feature.addProperty("echelle", JsonArray().apply { repeat(3) { add(scale) } })
                } else {
                    feature.addNumberProperty("opacity", 1.0)
                }
                features.add(feature)
                // Laisser le zoom demandé à l'ouverture de la fiche se terminer avant le premier recentrage.
                if (isSelected && following == LiveMapFollow.Vehicle(vehicle.id) && now - lastCamera >= 0.95 &&
                    now - camera.centeredAt >= 0.8) {
                    lastCamera = now
                    val target = CameraOptions.Builder().center(Point.fromLngLat(position.longitude, position.latitude))
                    // Le bus change de rue. Ne tourner la carte que pendant le suivi demandé.
                    if (models && line?.transitMode == TransitMode.bus) {
                        chosen?.heading?.let { heading ->
                            val angle = RideMapPolicy.sideBearing(heading, threeQuarter = true)
                            target.bearing(RideMapPolicy.smoothedBearing(mapView.mapboxMap.cameraState.bearing, angle, 1.0))
                        }
                    }
                    mapView.mapboxMap.easeTo(
                        target.build(),
                        MapAnimationOptions.mapAnimationOptions { duration(900) },
                    )
                }
            }
            foreground.value = chosen
            loaded.getSourceAs<GeoJsonSource>(SOURCE)?.featureCollection(FeatureCollection.fromFeatures(features))
            val span = live.region?.scaleSpan ?: 1.0
            delay(when {
                reduced -> if (models) 600L else 1800L
                models && tracks.size <= 120 -> 85L
                models -> 250L
                span <= LiveMapPolicy.badgeMaxSpan -> 600L
                else -> 1500L
            })
        }
    }

    AndroidView(factory = { mapView }, modifier = modifier)
    if (active && live.relief && selectedID != null) SelectedVehicleLayer(mapView.mapboxMap, selectedID, foreground)
}

/** La zone à l'écran, pour le serveur. */
private fun region(map: MapboxMap): LiveMapRegion {
    val bounds = map.coordinateBoundsForCamera(map.cameraState.toCameraOptions())
    val north = bounds.northeast.latitude()
    val east = bounds.northeast.longitude()
    val south = bounds.southwest.latitude()
    val west = bounds.southwest.longitude()
    val lonSpan = max(0.0005, east - west)
    return LiveMapRegion(
        center = Coordinate((north + south) / 2, (east + west) / 2),
        latitudeSpan = max(0.0005, north - south),
        longitudeSpan = lonSpan,
        scaleSpan = lonSpan,
    )
}

internal fun ambiance(live: LiveMapStore): MapAmbiance {
    val center = com.anthoff.ligne.core.PlaceSearch.parisCenter
    return MapAmbiance.entries.firstOrNull { it.name == live.light } ?: MapAmbiance.at(Date.now(), center.latitude, center.longitude)
}

private fun applyLight(style: Style, live: LiveMapStore) {
    val ambiance = ambiance(live)
    style.setStyleImportConfigProperty("basemap", "show3dObjects", Value.valueOf(live.relief))
    style.setStyleImportConfigProperty("basemap", "lightPreset", Value.valueOf(ambiance.name))
}

/** Un point coloré par véhicule (bordure blanche, plus épaisse pour celui de la fiche) et le numéro de sa ligne. */
private fun addVehicleLayers(style: Style) {
    style.addSource(geoJsonSource(SOURCE) { featureCollection(FeatureCollection.fromFeatures(emptyList())) })
    addTrainModels(style, SOURCE)
    style.addLayer(
        circleLayer(DOTS, SOURCE) {
            circleRadius(
                Expression.interpolate {
                    linear()
                    zoom()
                    stop { literal(9.0); literal(2.5) }
                    stop { literal(12.0); literal(4.5) }
                    stop { literal(13.5); literal(9.0) }
                    stop { literal(17.0); literal(12.0) }
                },
            )
            circleColor(Expression.toColor(Expression.get("color")))
            circleOpacity(Expression.get("opacity"))
            circleStrokeOpacity(Expression.get("opacity"))
            circleStrokeColor("#FFFFFF")
            circleStrokeWidth(Expression.get("stroke"))
            circleSortKey(Expression.get("order"))
            circleEmissiveStrength(1.0)
        },
    )
    style.addLayer(
        symbolLayer(LABELS, SOURCE) {
            minZoom(13.0)
            textField(Expression.get("label"))
            textFont(listOf("DIN Pro Bold", "Arial Unicode MS Bold"))
            textSize(
                Expression.interpolate {
                    linear()
                    zoom()
                    stop { literal(13.0); literal(8.0) }
                    stop { literal(17.0); literal(11.0) }
                },
            )
            textColor(Expression.toColor(Expression.get("text")))
            textAllowOverlap(true)
            textIgnorePlacement(true)
            symbolSortKey(Expression.get("order"))
            textEmissiveStrength(1.0)
        },
    )
}

private fun addTrainModels(style: Style, source: String) {
    for ((id, property) in listOf("caisses" to "modele", "livrees" to "livree")) {
        style.addLayer(modelLayer(id, source) {
            minZoom(LiveMap3D.modelMinZoom)
            filter(Expression.has("modele"))
            modelId(Expression.get(property))
            modelType(ModelType.COMMON_3D)
            modelRotation(Expression.get("angle"))
            modelScale(Expression.get("echelle"))
            if (property == "livree") {
                modelColor(Expression.toColor(Expression.get("color")))
                modelColorMixIntensity(1.0)
            }
        })
    }
}
