package com.anthoff.ligne.map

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

import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import kotlinx.coroutines.delay

@Composable
internal fun MapOptions(model: AppModel, active: Boolean, camera: LiveMapCamera, change: () -> Unit) {
    val live = model.liveMap
    var menu by remember { mutableStateOf(false) }
    var weather by remember { mutableStateOf<MapWeather?>(null) }
    LaunchedEffect(live.weather, active) {
        while (active && live.weather && !model.isDemo) {
            weather = runCatching { live.client?.weather() }.getOrNull()
            delay(600_000)
        }
    }
    Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (live.weather) weather?.let { current ->
            val kind = when (current.kind) {
                MapWeather.Kind.rain -> "Pluie"
                MapWeather.Kind.fog -> "Brume"
                MapWeather.Kind.snow -> "Neige"
                else -> "Ciel dégagé"
            }
            Text(t(kind) + (current.temperature?.let { " · ${kotlin.math.round(it).toInt()} °C" } ?: ""),
                fontSize = 12.sp, color = Palette.text,
                modifier = Modifier.clip(RoundedCornerShape(14.dp)).background(Palette.surface).padding(10.dp, 6.dp))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            CircleButton(Icons.Rounded.Remove, t("Dézoomer"), size = 44.dp) { camera.zoom(-1.25, live.relief) }
            CircleButton(Icons.Rounded.Add, t("Zoomer"), size = 44.dp) { camera.zoom(1.25, live.relief) }
        }
        Box {
            CircleButton(Icons.Rounded.Layers, t("Options de la carte"), size = 46.dp) { menu = true }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                fun save() {
                    model.store.setBool("carte.relief", live.relief)
                    model.store.setBool("carte.meteo", live.weather)
                    model.store.setString("carte.lumiere", live.light)
                    menu = false
                    change()
                }
                DropdownMenuItem(text = { Text(t("Véhicules et bâtiments en 3D")) },
                    trailingIcon = { if (live.relief) Icon(Icons.Rounded.Check, null) },
                    onClick = { live.relief = !live.relief; save() })
                DropdownMenuItem(text = { Text(t("Météo")) }, trailingIcon = { if (live.weather) Icon(Icons.Rounded.Check, null) },
                    onClick = { live.weather = !live.weather; save() })
                Divider()
                for ((value, label) in listOf("auto" to "Lumière automatique", "day" to "Jour", "night" to "Nuit", "dawn" to "Aube", "dusk" to "Crépuscule")) {
                    DropdownMenuItem(text = { Text(t(label)) }, trailingIcon = { if (live.light == value) Icon(Icons.Rounded.Check, null) },
                        onClick = { live.light = value; save() })
                }
                if (VehicleWatch.tracked != null) DropdownMenuItem(text = { Text(t("Arrêter le suivi")) },
                    onClick = { VehicleWatch.stop(model.app); menu = false })
            }
        }
    }
}
