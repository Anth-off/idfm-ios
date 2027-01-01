package com.anthoff.ligne.map

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.FormatListBulleted
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DirectionsBus
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.LiveLine
import com.anthoff.ligne.core.LiveProgressHold
import com.anthoff.ligne.core.LiveVehicle
import com.anthoff.ligne.core.LiveVehicleDetail
import com.anthoff.ligne.core.LiveVehicleProgress
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.core.VehicleClient
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/** Le véhicule touché sur la carte, pour sa fiche. */
data class LiveMapSelection(val vehicle: LiveVehicle, val line: LiveLine) {
    val id: String get() = vehicle.id
}

/** Les détails d'un véhicule (ses prochains arrêts), relus toutes les 15 s tant que sa fiche est ouverte. */
@Composable
private fun rememberDetail(id: String, client: VehicleClient?): Pair<LiveVehicleDetail?, Boolean> {
    var detail by remember(id) { mutableStateOf<LiveVehicleDetail?>(null) }
    var failed by remember(id) { mutableStateOf(false) }
    LaunchedEffect(id, client) {
        client ?: return@LaunchedEffect
        while (true) {
            try {
                detail = client.detail(id)
                failed = false
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Throwable) {
                failed = true
            }
            delay(15_000)
        }
    }
    return detail to failed
}

@Composable
private fun clock(periodMillis: Long): Date {
    val now by produceState(Date.now(), periodMillis) {
        while (true) {
            delay(periodMillis)
            value = Date.now()
        }
    }
    return now
}

private data class Punctuality(val text: String, val color: Color)

private fun punctuality(delay: Int): Punctuality {
    val minutes = (abs(delay) / 60.0).roundToInt()
    if (minutes == 0) return Punctuality(t("À l'heure"), Palette.live)
    if (delay > 0) return Punctuality(t("Retard de %lld min", minutes), Palette.warning)
    return Punctuality(t("En avance de %lld min", minutes), Palette.live)
}

private fun destination(text: String): String = if (text.isEmpty()) t("Destination inconnue") else t("vers %@", text)

/**
 * La fiche du véhicule, en bas de la carte : sa ligne et sa destination, sa ponctualité, d'où il vient et son
 * prochain arrêt (barre de progression), puis les deux arrêts suivants.
 */
@Composable
fun VehicleCard(
    selection: LiveMapSelection,
    client: VehicleClient?,
    following: Boolean,
    onCenter: () -> Unit,
    onStops: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val (detail, _) = rememberDetail(selection.id, client)
    val hold = remember(selection.id) { LiveProgressHold() }
    val now = clock(1_000)
    val progress = hold.apply(LiveVehicleProgress.make(selection.vehicle, detail, now), selection.id)
    val color = hex(selection.line.color)
    val delay = detail?.delay ?: selection.vehicle.delay
    val observed = detail?.observed ?: selection.vehicle.observed

    Column(
        modifier
            .fillMaxWidth()
            .shadow(14.dp, RoundedCornerShape(24.dp))
            .clip(RoundedCornerShape(24.dp))
            .background(Color(0xF32A2E36))
            .border(1.dp, Palette.stroke, RoundedCornerShape(24.dp))
            .verticalScroll(key(selection.id) { rememberScrollState() })
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            LineBadge(selection.line.info, size = 34.dp)
            Column(Modifier.weight(1f)) {
                Text(selection.line.info.displayName, color = Palette.muted, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    destination(detail?.dest ?: selection.vehicle.dest),
                    color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
            CircleButton(
                Icons.Rounded.MyLocation,
                if (following) t("La carte suit ce véhicule") else t("Suivre ce véhicule sur la carte"),
                size = 38.dp, background = Palette.surfaceRaised,
                tint = if (following) Palette.position else Palette.text,
                onClick = onCenter,
            )
            CircleButton(Icons.Rounded.Close, t("Fermer la fiche"), size = 38.dp, background = Palette.surfaceRaised, onClick = onClose)
        }

        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            delay?.let {
                val style = punctuality(it)
                Text(style.text, color = style.color, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.background(style.color.copy(alpha = 0.13f), CircleShape).padding(10.dp, 5.dp))
            }
            Text(if (observed != null) t("Position réelle") else t("Position estimée"), color = Palette.textSecondary,
                fontSize = 12.sp, modifier = Modifier.background(Palette.text.copy(alpha = 0.08f), CircleShape).padding(10.dp, 5.dp))
        }
        val next = progress.upcoming.firstOrNull()
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(progress.previous?.name.orEmpty(), color = Palette.muted, fontSize = 13.sp,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(next?.name ?: t("Prochain arrêt inconnu"), color = Palette.text, fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold, textAlign = TextAlign.End,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1.2f))
        }
        val fraction = (progress.fraction ?: 0.0).toFloat().coerceIn(0f, 1f)
        BoxWithConstraints(Modifier.fillMaxWidth().height(20.dp), contentAlignment = Alignment.CenterStart) {
            val position = (maxWidth - 24.dp) * fraction
            Box(Modifier.fillMaxWidth().height(6.dp).background(Palette.faint.copy(alpha = 0.24f), CircleShape)) {
                Box(Modifier.fillMaxHeight().fillMaxWidth(fraction).background(color, CircleShape))
            }
            val icon = if (selection.line.info.mode == TransitMode.bus) Icons.Rounded.DirectionsBus else Icons.Rounded.Train
            Icon(icon, null, tint = hex(selection.line.info.textColorHex),
                modifier = Modifier.offset(x = position).size(24.dp).background(color, CircleShape)
                    .border(2.dp, Color.White, CircleShape).padding(4.dp))
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            val previous = progress.previous
            Text(if (previous != null) t("parti à %@", LigneFormat.time(previous.at)) else "",
                color = Palette.muted, fontSize = 12.sp, modifier = Modifier.weight(1f))
            if (next != null) {
                val eta = if (progress.docked) t("départ %@", LigneFormat.time(next.at))
                    else progress.nextETA(now) ?: LigneFormat.time(next.arrivesAt)
                if (progress.docked) Text(t("À quai") + " · ", color = Palette.live, fontSize = 13.sp)
                Text(eta, color = Palette.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        val later = progress.upcoming.drop(1).take(2)
        if (later.isNotEmpty()) {
            Row(Modifier.horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(t("Puis"), color = Palette.muted, fontSize = 12.sp)
                for (stop in later) {
                    Row(Modifier.background(Palette.surfaceRaised, CircleShape).padding(8.dp, 5.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                        Box(Modifier.size(8.dp).border(2.dp, color, CircleShape))
                        Text(stop.name + " " + LigneFormat.time(stop.arrivesAt), color = Palette.textSecondary, fontSize = 12.sp)
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).clip(CircleShape).background(Palette.surfaceRaised).pressable(onClick = onStops)
                .padding(vertical = 12.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Rounded.FormatListBulleted, null, tint = Palette.text, modifier = Modifier.size(18.dp))
                Text(" " + t("Arrêts"), color = Palette.text, fontSize = 14.sp)
            }
            if (client != null) WatchButton(selection)
        }
    }
}

/** Tous les arrêts à venir du véhicule (jusqu'à 12), dans une feuille par-dessus la carte. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VehicleStopsSheet(selection: LiveMapSelection, client: VehicleClient?, onDismiss: () -> Unit) {
    val (detail, failed) = rememberDetail(selection.id, client)
    val now = clock(15_000)
    val color = hex(selection.line.color)
    val observed = detail?.observed ?: selection.vehicle.observed
    val calls = detail?.calls?.takeIf { it.isNotEmpty() }
        ?.filter { Date(it.at.toDouble()) > (if (it.arr != null) now else now - 30.0) }
        ?: if (selection.vehicle.next.isNotEmpty()) {
            listOf(LiveVehicleDetail.Call(selection.vehicle.next, selection.vehicle.nextAt, null, selection.vehicle.delay))
        } else {
            emptyList()
        }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false),
        containerColor = Palette.background,
    ) {
        LazyColumn(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 20.dp)) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    LineBadge(selection.line.info, size = 34.dp)
                    Text(
                        destination(detail?.dest ?: selection.vehicle.dest),
                        color = Palette.text, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f),
                    )
                }
                Spacer(Modifier.height(10.dp))
                (detail?.delay ?: selection.vehicle.delay)?.let {
                    val style = punctuality(it)
                    Text(
                        style.text, color = style.color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.clip(CircleShape).background(style.color.copy(alpha = 0.14f)).padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                    Spacer(Modifier.height(10.dp))
                }
                Text(
                    if (observed == null) {
                        t("Position estimée d'après les horaires en temps réel d'Île-de-France Mobilités : les véhicules ne transmettent pas leur position GPS.")
                    } else {
                        t("Position réelle : un voyageur à bord partage celle de ce véhicule (sans compte ni identifiant). Ses prochains passages sont corrigés d'autant pour tous.")
                    },
                    color = Palette.muted, fontSize = 13.sp,
                )
                Spacer(Modifier.height(18.dp))
                Eyebrow(t("Prochains arrêts"))
                Spacer(Modifier.height(10.dp))
                if (calls.isEmpty()) {
                    Text(
                        if (failed) t("Arrêts indisponibles pour le moment.") else t("Chargement…"),
                        color = Palette.muted, fontSize = 14.sp,
                    )
                }
            }
            itemsIndexed(calls) { index, call ->
                StopRow(call, color, first = index == 0, last = index == calls.lastIndex, now = now)
            }
            item { Spacer(Modifier.height(24.dp)) }
        }
    }
}

@Composable
private fun StopRow(call: LiveVehicleDetail.Call, color: Color, first: Boolean, last: Boolean, now: Date) {
    // L'arrivée à quai quand le véhicule y reste (RER, trains), sinon l'heure de passage ; une fois à quai, son départ.
    val arrival = call.arr?.let { Date(it.toDouble()) }
    val docked = arrival?.let { it <= now } ?: false
    val date = if (docked) Date(call.at.toDouble()) else arrival ?: Date(call.at.toDouble())
    val seconds = date.timeIntervalSince(now)
    val whenText = when {
        docked -> t("à quai · départ")
        seconds < 60 -> t("à l'approche")
        else -> t("dans %lld min", (seconds / 60).roundToInt())
    }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(16.dp).height(48.dp), contentAlignment = Alignment.Center) {
            Column(Modifier.fillMaxHeight()) {
                Box(Modifier.width(4.dp).weight(1f).background(if (first) Color.Transparent else color))
                Box(Modifier.width(4.dp).weight(1f).background(if (last) Color.Transparent else color))
            }
            Box(
                Modifier.size(12.dp).clip(CircleShape).background(if (first) color else Palette.background)
                    .border(3.dp, color, CircleShape),
            )
        }
        Spacer(Modifier.width(12.dp))
        Text(
            call.name, color = if (first) Palette.text else Palette.textSecondary, fontSize = 15.sp,
            fontWeight = if (first) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(8.dp))
        Column(horizontalAlignment = Alignment.End) {
            Text(LigneFormat.time(date), color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(whenText, color = if (docked) Palette.live else Palette.muted, fontSize = 11.sp)
        }
    }
}
