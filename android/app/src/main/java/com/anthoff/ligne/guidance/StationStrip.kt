package com.anthoff.ligne.guidance

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.StopState
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.core.TripProgress
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

/** Le prochain arrêt reste visible à côté du nombre d'arrêts avant la descente. */
@Composable
internal fun StationStrip(progress: TripProgress, state: StopState, color: Color) {
    val stop = state.stop ?: progress.nextStop ?: return
    val bus = progress.leg?.line?.mode == TransitMode.bus
    val label = when (state) {
        is StopState.Arriving -> t("En approche")
        is StopState.Docked -> t(if (bus) "À l’arrêt" else "À quai")
        is StopState.Departing -> t("Départ de ").trim()
        StopState.Moving -> t("Prochain arrêt")
    }
    val stops = progress.upcomingStops
    var expanded by remember(progress.leg?.id) { mutableStateOf(false) }
    val description = if (expanded) t("Masquer les arrêts") else t("Voir les arrêts")
    Column(Modifier.fillMaxWidth().padding(top = 8.dp).clip(RoundedCornerShape(14.dp))
        .background(Palette.surfaceRaised)
        .then(if (stops.isNotEmpty()) Modifier.semantics { stateDescription = description }
            .pressable { expanded = !expanded } else Modifier)
        .padding(12.dp, 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            VehicleAtStop(state, bus, color)
            Column(Modifier.weight(1f)) {
                Text(label, color = Palette.textSecondary, fontSize = 12.sp)
                Text(LigneFormat.shortName(stop.name), color = Palette.text, fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold)
            }
            if (stops.isNotEmpty()) Icon(Icons.Rounded.ExpandMore, null,
                tint = Palette.textSecondary, modifier = Modifier.rotate(if (expanded) 180f else 0f))
        }
        AnimatedVisibility(expanded) {
            Column(Modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                for (s in stops) {
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(LigneFormat.time(s.arrival), color = Palette.textSecondary, fontSize = 13.sp)
                        Text(LigneFormat.shortName(s.name), color = Palette.text, fontSize = 13.sp)
                    }
                }
            }
        }
    }
}

/** Freinage, ouverture une fois l'arrêt confirmé, fermeture avant le redémarrage. */
@Composable
private fun VehicleAtStop(state: StopState, bus: Boolean, color: Color) {
    val leaving = state is StopState.Departing
    val docked = state is StopState.Docked
    val target = when (state) {
        StopState.Moving -> -0.15f
        is StopState.Arriving -> -0.04f
        is StopState.Docked -> 0f
        is StopState.Departing -> 0.18f
    }
    val shift by animateFloatAsState(target,
        if (leaving) tween(1500, 320, FastOutLinearInEasing) else tween(if (docked) 240 else 1900, easing = LinearOutSlowInEasing),
        label = "Approche de la rame")
    val door by animateFloatAsState(if (docked) 1f else 0f, tween(290, if (docked) 260 else 0), label = "Portes")
    Canvas(Modifier.size(62.dp, 34.dp)) {
        val u = size.width / 62f
        val body = Color(0xFFE6EDF8)
        val glass = Color(0xFF142237)
        fun rectangle(x: Float, y: Float, w: Float, h: Float, paint: Color, radius: Float = 0f) {
            drawRoundRect(paint, Offset(x * u, y * u), Size(w * u, h * u), CornerRadius(radius * u), alpha = 1f)
        }
        rectangle(0f, 30f, 62f, 2f, Palette.muted, 1f)
        clipRect {
            translate(shift * size.width) {
                val count = if (bus) 1 else 2
                val width = if (bus) 40f else 25f
                repeat(count) { i ->
                    val x = if (bus) 11f else 5f + 27f * i
                    for (wheel in listOf(x + 5, x + width - 5)) {
                        drawCircle(glass, 3.5f * u, Offset(wheel * u, 26f * u))
                        drawCircle(body, 1.6f * u, Offset(wheel * u, 26f * u))
                    }
                    rectangle(x, 6f, width, 20f, body, 4f)
                    rectangle(x + 1, 9f, width - 2, 8f, glass, 2f)
                    rectangle(x, 18f, width, 4f, color)
                    val middle = x + width / 2
                    rectangle(middle - 5, 9f, 10f, 17f, glass)
                    for (side in listOf(-1f, 1f)) {
                        val edge = middle + side * (0.5f + 3.5f * door) - if (side < 0) 4f else 0f
                        rectangle(edge, 9f, 4f, 16f, body)
                        rectangle(edge + 0.5f, 10f, 3f, 6f, glass)
                    }
                    if (i == count - 1) rectangle(x + width - 2, 21f, 2f, 3f, Color(0xFFFFD968))
                }
            }
        }
    }
}
