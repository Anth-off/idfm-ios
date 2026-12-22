package com.anthoff.ligne.home

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.AlertDialog
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import kotlinx.coroutines.launch

import androidx.compose.ui.viewinterop.AndroidView
import com.mapbox.geojson.Point
import com.mapbox.maps.*
import com.mapbox.maps.plugin.scalebar.scalebar
import com.mapbox.maps.plugin.compass.compass

/** Le centre de la carte est le point retenu. Aucun nom de lieu n’est transmis au service de cartographie. */
@Composable
internal fun MapPicker(initial: Coordinate?, close: () -> Unit, select: (Place) -> Unit) {
    val context = LocalContext.current
    val fallback = PlaceSearch.parisCenter
    val map = remember {
        val c = initial?.takeIf { PlaceSearch.isInIleDeFrance(it) } ?: fallback
        MapView(context, MapInitOptions(context, cameraOptions = CameraOptions.Builder()
            .center(Point.fromLngLat(c.longitude, c.latitude)).zoom(15.0).build(), styleUri = Style.MAPBOX_STREETS))
    }
    DisposableEffect(map) {
        map.compass.enabled = false
        map.scalebar.enabled = false
        onDispose { map.onDestroy() }
    }
    var name by remember { mutableStateOf("") }
    var outside by remember { mutableStateOf(false) }
    androidx.compose.ui.window.Dialog(onDismissRequest = close,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(Palette.background).safeDrawingPadding().imePadding()) {
            Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(t("Choisir sur la carte"), color = Palette.text, style = Fonts.display(25.sp), modifier = Modifier.weight(1f))
                CircleButton(Icons.Rounded.Close, t("Fermer")) { close() }
            }
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                AndroidView(factory = { map }, modifier = Modifier.fillMaxSize())
                Icon(Icons.Rounded.LocationOn, null, tint = Palette.position, modifier = Modifier.size(44.dp).offset(y = (-19).dp))
            }
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (outside) Text(t("Choisis un point en Île-de-France."), color = Palette.warning)
                OutlinedTextField(name, { name = it.take(100) }, label = { Text(t("Nom du lieu (facultatif)")) },
                    modifier = Modifier.fillMaxWidth(), singleLine = true)
                PrimaryButton(t("Choisir ce point")) {
                    val point = map.mapboxMap.cameraState.center
                    val c = Coordinate(point.latitude(), point.longitude())
                    outside = !PlaceSearch.isInIleDeFrance(c)
                    if (!outside) select(Place(Place.MAPS_PREFIX + c.navitiaValue, name.trim().ifBlank { t("Point sur la carte") },
                        kind = Place.Kind.address, coordinate = c))
                }
            }
        }
    }
}
