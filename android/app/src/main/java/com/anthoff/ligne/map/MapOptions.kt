package com.anthoff.ligne.map

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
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
        Box {
            Box(Modifier.size(46.dp).shadow(8.dp, CircleShape).clip(CircleShape)
                .background(Palette.surface.copy(alpha = 0.88f))
                .pressable { menu = true }, contentAlignment = Alignment.Center) {
                Text(if (live.relief) "3D" else "2D", color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold)
            }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                fun save() {
                    model.store.setBool("carte.relief", live.relief)
                    model.store.setBool("carte.meteo", live.weather)
                    model.store.setString("carte.lumiere", live.light)
                    menu = false
                    change()
                }
                DropdownMenuItem(text = { Text(t("Zoomer")) }, leadingIcon = { Icon(Icons.Rounded.Add, null) },
                    onClick = { camera.zoom(1.25, live.relief); menu = false })
                DropdownMenuItem(text = { Text(t("Dézoomer")) }, leadingIcon = { Icon(Icons.Rounded.Remove, null) },
                    onClick = { camera.zoom(-1.25, live.relief); menu = false })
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
