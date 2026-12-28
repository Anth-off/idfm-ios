package com.anthoff.ligne.guidance

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*

/** Chaque segment se remplit à son heure, sans faire avancer les correspondances à l'avance. */
@Composable
internal fun JourneyRail(session: GuidanceSession, modifier: Modifier = Modifier) {
    val label = t("Progression du trajet")
    Row(modifier.fillMaxWidth().height(6.dp).semantics { contentDescription = label },
        horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        for (leg in session.journey.meaningfulLegs.filter { it.kind != Leg.Kind.wait }) {
            val color = leg.line?.let { hex(it.colorHex) } ?: Palette.walk
            val fraction = ((session.now - leg.departure) / leg.duration.coerceAtLeast(1.0)).toFloat().coerceIn(0f, 1f)
            Box(Modifier.weight(leg.duration.toFloat().coerceAtLeast(30f)).fillMaxHeight().clip(CircleShape)
                .background(color.copy(alpha = 0.25f))) {
                Box(Modifier.fillMaxHeight().fillMaxWidth(fraction).background(color, CircleShape))
            }
        }
    }
}

@Composable
internal fun ConnectionLink(session: GuidanceSession, open: () -> Unit) {
    val path = session.connection ?: return
    val line = path.target.line ?: return
    val label = path.walk?.let {
        t(if (line.mode.sharesTheRoad) "%@ à pied jusqu’à l’arrêt du %@" else "%@ à pied jusqu’au quai du %@",
            LigneFormat.duration(it.duration), line.displayName)
    } ?: t("%@ à %@", line.displayName, LigneFormat.shortName(path.target.boardingStop?.name.orEmpty()))
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Palette.surfaceRaised)
        .pressable(onClick = open).padding(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = Palette.text, modifier = Modifier.size(34.dp)
            .background(Palette.track, RoundedCornerShape(10.dp)).padding(7.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(t(if (session.progress.phase == TripProgress.Phase.riding) "Ensuite" else "Correspondance"),
                color = Palette.muted, fontSize = 12.sp)
            Text(label, color = Palette.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        }
        LineBadge(line, 26.dp)
        Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(16.dp))
    }
}

/** On peut préparer la marche et lire les départs du prochain quai en restant dans le guidage. */
@Composable
internal fun ConnectionScreen(session: GuidanceSession, close: () -> Unit) {
    BackHandler(onBack = close)
    val path = session.connection
    val target = path?.target
    val line = target?.line
    val station = LigneFormat.shortName(target?.boardingStop?.name.orEmpty())
    Column(Modifier.fillMaxSize().background(Palette.background).safeDrawingPadding().padding(horizontal = 20.dp)) {
        Row(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically) {
            CircleButton(Icons.Rounded.ChevronLeft, t("Retour au guidage"), size = 44.dp, onClick = close)
            JourneyRail(session, Modifier.weight(1f))
            Text(LigneFormat.time(session.now), color = Palette.muted, fontSize = 13.sp)
        }
        Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(key(target?.id) { rememberScrollState() })
            .padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Eyebrow(t("Correspondance"))
                Text(if (line == null) t("Dernière étape") else t("Vers le %@ à %@", line.displayName, station),
                    style = Fonts.display(40.sp), color = Palette.text)
            }
            if (path == null || line == null) {
                SmallText(t("Plus de correspondance : la prochaine étape est votre destination."))
            } else {
                path.walk?.let { walk ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        path.previous?.line?.let { LineBadge(it, 22.dp) }
                        Text(LigneFormat.shortName(walk.from?.name.orEmpty()), color = Palette.textSecondary,
                            fontSize = 14.sp, modifier = Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = Palette.muted, modifier = Modifier.size(18.dp))
                        Text(station, color = Palette.textSecondary, fontSize = 14.sp, modifier = Modifier.weight(1f),
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                        LineBadge(line, 22.dp)
                    }
                    val details = walk.instructions.ifEmpty {
                        listOf(t("Marchez jusqu’à %@ · %@", station, LigneFormat.duration(walk.duration)),
                            session.boarding?.platform?.let { t("Rejoignez la voie %@, direction %@", it, line.shortDirection) }
                                ?: t(if (line.mode.sharesTheRoad) "Rejoignez l’arrêt direction %@" else "Rejoignez le quai direction %@", line.shortDirection))
                    }
                    val fraction = ((session.now - walk.departure) / walk.duration.coerceAtLeast(1.0)).coerceIn(0.0, 1.0)
                    Card(Modifier.fillMaxWidth(), padding = 16.dp, radius = 22.dp) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(t("À pied"), color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f))
                            Text(LigneFormat.duration(walk.duration), color = Palette.muted, fontSize = 14.sp)
                        }
                        details.forEachIndexed { index, text ->
                            val done = fraction * details.size >= index + 1
                            Row(Modifier.padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Box(Modifier.size(26.dp).background(if (done) Palette.live else Palette.track, CircleShape),
                                    contentAlignment = Alignment.Center) {
                                    if (done) Icon(Icons.Rounded.Check, null, tint = Palette.background, modifier = Modifier.size(16.dp))
                                    else Text((index + 1).toString(), fontSize = 13.sp, color = Palette.text, fontWeight = FontWeight.Bold)
                                }
                                Text(text, color = if (done) Palette.muted else Palette.text, fontSize = 15.sp)
                            }
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(line, 32.dp)
                    Column {
                        Text(t("Prochains passages"), color = Palette.text, fontWeight = FontWeight.Bold, fontSize = 18.sp)
                        SmallText(t("dir. %@", line.shortDirection))
                    }
                }
                val departures = session.departures.filter { it.time >= session.now - 60 }
                val ready = maxOf(session.now, path.walk?.arrival ?: path.previous?.arrival ?: session.now)
                val statuses = Catchability.classify(departures, ready)
                if (departures.isEmpty()) {
                    Card(Modifier.fillMaxWidth()) {
                        Text(LigneFormat.time(path.target.departure), style = Fonts.display(30.sp))
                        SmallText(t(if (path.target.isRealtime) "Temps réel" else "Horaire prévu"))
                    }
                }
                departures.forEachIndexed { index, dep ->
                    val status = statuses[index]
                    val yours = status is Catchability.Yours
                    val shape = RoundedCornerShape(18.dp)
                    Column(Modifier.fillMaxWidth().alpha(if (status == Catchability.TooTight) 0.5f else 1f)
                        .background(Palette.surface, shape)
                        .then(if (yours) Modifier.border(1.5.dp, Palette.live, shape) else Modifier)
                        .padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (yours) Eyebrow(t("Votre départ"), color = Palette.live)
                        DepartureRow(dep, session)
                        val extra = when (status) {
                            Catchability.TooTight -> t("Trop juste")
                            is Catchability.Yours -> t("%lld min de marge", status.marginMinutes)
                            else -> null
                        }
                        val hints = listOfNotNull(dep.mission, dep.crowding?.title, extra)
                        if (hints.isNotEmpty()) SmallText(hints.joinToString(" · "))
                    }
                }
            }
        }
        Row(Modifier.padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column {
                Text(t("Arrivée prévue"), fontSize = 12.sp, color = Palette.muted)
                Text(LigneFormat.time(session.journey.arrival), style = Fonts.display(28.sp))
            }
            PrimaryButton(t("Voir sur la carte"), Modifier.weight(1f), icon = Icons.Rounded.Navigation, onClick = close)
        }
    }
}
