package com.anthoff.ligne.home

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.WorkOutline
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.PlaceField
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.Place
import com.anthoff.ligne.core.TrafficLevel
import com.anthoff.ligne.data.FavoritePlace
import com.anthoff.ligne.ui.Card
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.DemoBadge
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LineBadge
import com.anthoff.ligne.ui.LocalBottomBar
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.PrimaryButton
import com.anthoff.ligne.ui.SectionTitle
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.TrafficAlert
import com.anthoff.ligne.ui.combinedPressable
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** L'accueil : « Où va-t-on ? », départ et arrivée, l'heure, les lieux favoris et récents, l'état du trafic. */
@Composable
fun HomeScreen(
    model: AppModel,
    onPick: (PlaceField) -> Unit,
    onShowResults: () -> Unit,
    onShowTraffic: () -> Unit,
) {
    var showTime by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<FavoritePlace?>(null) }

    LaunchedEffect(Unit) {
        if (model.statuses.isEmpty()) model.refreshTraffic()
    }

    fun open(place: Place?, field: PlaceField) {
        if (place == null) {
            onPick(field)
            return
        }
        model.destination = place
        onShowResults()
        model.search()
    }

    Column(
        Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp)
            .padding(top = 12.dp, bottom = 24.dp + LocalBottomBar.current),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Header(model)
        if (model.offline && !model.isDemo) Card {
            com.anthoff.ligne.ui.SectionTitle(t("Hors connexion"))
            com.anthoff.ligne.ui.SmallText(t("Les horaires en direct reprendront au retour du réseau. L’historique reste disponible."))
        }
        SearchCard(model, onPick)
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            ChipButton(timeLabel(model), icon = Icons.Rounded.Schedule) { showTime = true }
            ChipButton(
                t("Sans escaliers"),
                icon = if (model.wheelchair) Icons.Rounded.Check else Icons.Rounded.Accessible,
                isOn = model.wheelchair,
            ) { model.wheelchair = !model.wheelchair }
        }
        PrimaryButton(
            t("Voir les itinéraires"),
            icon = Icons.AutoMirrored.Rounded.ArrowForward,
            trailingIcon = true,
            enabled = model.destination != null,
        ) {
            onShowResults()
            model.search()
        }
        TravelCards(model, model::showRoute)
        Spacer(Modifier.height(0.dp))
        Favorites(model, onOpen = ::open, onPick = onPick, onRename = { renaming = it })
        if (model.recents.isNotEmpty()) Recents(model) { open(it, PlaceField.destination) }
        TrafficSummary(model, onShowTraffic)
    }

    if (showTime) TimeSheet(model) { showTime = false }
    renaming?.let { favorite ->
        RenameDialog(favorite, onDone = { name ->
            if (name != null) model.renameFavorite(favorite, name)
            renaming = null
        })
    }
}

@Composable
private fun Header(model: AppModel) {
    val initials = model.account.name.orEmpty().split(' ').filter { it.isNotBlank() }.take(2)
        .joinToString("") { it.take(1) }.uppercase(Texts.locale)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            Eyebrow(if (model.isDemo || model.offline) t("Mon Réseau IDF") else t("%@ · Temps réel", "Mon Réseau IDF"))
            Text(t("Où va-t-on ?"), style = Fonts.display(44.sp), lineHeight = 48.sp)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (initials.isEmpty()) {
                com.anthoff.ligne.ui.CircleButton(Icons.Outlined.Person, t("Profil"), size = 40.dp,
                    background = Palette.surfaceRaised, border = true) { model.showProfile = true }
            } else {
                Box(Modifier.size(40.dp).clip(CircleShape)
                    .background(Brush.linearGradient(listOf(Palette.position, Palette.violet)))
                    .pressable { model.showProfile = true }, contentAlignment = Alignment.Center) {
                    Text(initials, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.sp)
                }
            }
            if (model.isDemo) DemoBadge()
        }
    }
}

@Composable
private fun SearchCard(model: AppModel, onPick: (PlaceField) -> Unit) {
    var turns by remember { mutableFloatStateOf(0f) }
    val rotation by animateFloatAsState(turns, label = "inverser")
    Box(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(24.dp))
            .background(Palette.surface)
            .animateContentSize(),
    ) {
        Column(Modifier.padding(6.dp)) {
            Field(t("Départ"), model.originLabel, isOrigin = true) { onPick(PlaceField.origin) }
            Box(
                Modifier
                    .padding(start = 40.dp, end = 64.dp)
                    .fillMaxWidth()
                    .height(1.dp)
                    .background(Palette.divider),
            )
            Field(
                t("Arrivée"), model.destination?.label ?: t("Choisir une destination"), isOrigin = false,
                isPlaceholder = model.destination == null,
            ) { onPick(PlaceField.destination) }
        }
        // Pointillés entre le départ et l'arrivée.
        Canvas(Modifier.align(Alignment.CenterStart).padding(start = 25.dp).size(2.dp, 40.dp)) {
            drawLine(
                Color(0xFF5A6372), Offset(size.width / 2, 0f), Offset(size.width / 2, size.height), strokeWidth = size.width,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())),
            )
        }
        Box(
            Modifier
                .align(Alignment.CenterEnd)
                .padding(end = 16.dp)
                .size(44.dp)
                .clip(CircleShape)
                .background(Palette.surfaceRaised)
                .border(1.dp, Palette.stroke, CircleShape)
                .pressable(0.92f, haptic = true) {
                    turns += 180f
                    model.swapPlaces()
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.SwapVert, t("Inverser départ et arrivée"), tint = Palette.text, modifier = Modifier.size(20.dp).rotate(rotation))
        }
    }
}

@Composable
private fun Field(label: String, value: String, isOrigin: Boolean, isPlaceholder: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .pressable(0.98f, onClick = onClick)
            .padding(14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            Modifier
                .size(12.dp)
                .let {
                    if (isOrigin) it.border(3.dp, Palette.text, CircleShape)
                    else it.clip(RoundedCornerShape(3.dp)).background(Palette.text)
                },
        )
        Column(Modifier.weight(1f).padding(end = 50.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Eyebrow(label)
            Text(
                value, color = if (isPlaceholder) Palette.muted else Palette.text, fontSize = 16.sp, fontWeight = FontWeight.Medium,
                maxLines = 2, lineHeight = 19.sp, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** « Partir maintenant », ou « Départ 18:30 », « Arrivée sam. 14 09:00 ». */
fun timeLabel(model: AppModel): String {
    val date = model.date ?: return t("Partir maintenant")
    val prefix = if (model.timeMode == JourneyRequest.TimeMode.departure) t("Départ") else t("Arrivée")
    val zone = ZoneId.of("Europe/Paris")
    val day = date.instant.atZone(zone).toLocalDate()
    val dayText = if (day == LocalDate.now(zone)) "" else DateTimeFormatter.ofPattern("EEE d", Texts.locale).format(day) + " "
    return "$prefix $dayText${LigneFormat.time(date)}"
}

@Composable
private fun Favorites(
    model: AppModel,
    onOpen: (Place?, PlaceField) -> Unit,
    onPick: (PlaceField) -> Unit,
    onRename: (FavoritePlace) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            FavoriteTile(t("Maison"), Icons.Outlined.Home, model.home, Modifier.weight(1f),
                onClick = { onOpen(model.home, PlaceField.home) }, onEdit = { onPick(PlaceField.home) },
                onClear = { model.clearPlace(PlaceField.home) })
            FavoriteTile(t("Travail"), Icons.Outlined.WorkOutline, model.work, Modifier.weight(1f),
                onClick = { onOpen(model.work, PlaceField.work) }, onEdit = { onPick(PlaceField.work) },
                onClear = { model.clearPlace(PlaceField.work) })
        }
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (favorite in model.favorites) {
                var menu by remember(favorite.id) { mutableStateOf(false) }
                Box {
                    ChipButton(favorite.name, icon = Icons.Rounded.Star, onLongClick = { menu = true }) {
                        onOpen(favorite.place, PlaceField.destination)
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text(t("Renommer")) }, onClick = { menu = false; onRename(favorite) })
                        DropdownMenuItem(text = { Text(t("Retirer")) }, onClick = { menu = false; model.removeFavorite(favorite) })
                    }
                }
            }
            ChipButton(
                if (model.favorites.isEmpty()) t("Ajouter un lieu favori") else t("Ajouter"), icon = Icons.Rounded.Add, isOn = false,
            ) { onPick(PlaceField.favorite) }
        }
    }
}

@Composable
private fun FavoriteTile(
    title: String,
    icon: ImageVector,
    place: Place?,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
    onEdit: () -> Unit,
    onClear: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Box(modifier) {
        Column(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Palette.surface)
                .combinedPressable(onClick = onClick, onLongClick = { menu = true }).padding(14.dp),
        ) {
            Box(Modifier.size(34.dp).background(Palette.surfaceRaised, RoundedCornerShape(11.dp)),
                contentAlignment = Alignment.Center) {
                Icon(icon, null, tint = Palette.text, modifier = Modifier.size(20.dp))
            }
            Spacer(Modifier.height(10.dp))
            Text(title, color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(3.dp))
            Text(place?.let { LigneFormat.shortName(it.label) } ?: t("Ajouter"),
                color = Palette.muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(t("Modifier")) }, onClick = { menu = false; onEdit() })
            if (place != null) DropdownMenuItem(text = { Text(t("Retirer")) }, onClick = { menu = false; onClear() })
        }
    }
}

@Composable
private fun Recents(model: AppModel, onOpen: (Place) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(t("Récents"), color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold)
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (place in model.recents.take(6)) {
                ChipButton(LigneFormat.shortName(place.name), icon = PlaceIcons.of(place)) { onOpen(place) }
            }
        }
    }
}

/** L'état du trafic sur l'accueil : les lignes perturbées en premier, sinon « Trafic normal ». */
@Composable
private fun TrafficSummary(model: AppModel, onShowTraffic: () -> Unit) {
    val statuses = model.shownStatuses
    Column(Modifier.fillMaxWidth().pressable(0.99f, onClick = onShowTraffic),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(t("État du trafic"), Modifier.weight(1f))
            model.trafficUpdated?.let { updated ->
                val age = (Date.now().timeIntervalSince(updated) / 60).toInt().coerceAtLeast(0)
                Text(if (age == 0) t("Maintenant") else t("il y a %lld min", age), color = Palette.muted, fontSize = 12.sp)
            }
        }
        when {
            statuses.isEmpty() && model.trafficLoad.isLoading -> com.anthoff.ligne.ui.Spinner(16.dp, Palette.muted)
            statuses.isEmpty() -> Text(t("Info trafic indisponible pour l'instant."), color = Palette.muted, fontSize = 13.sp)
            else -> {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    statuses.forEach { status ->
                        Box {
                            LineBadge(status.line, 32.dp)
                            if (status.level != TrafficLevel.normal) Box(
                                Modifier.align(Alignment.TopEnd).offset(3.dp, (-3).dp).size(13.dp)
                                    .background(if (status.level == TrafficLevel.blocked) Palette.blocked else Palette.warning, CircleShape)
                                    .border(2.dp, Palette.background, CircleShape))
                        }
                    }
                }
                model.worstStatuses.firstOrNull()?.let { alert ->
                    alert.messages.firstOrNull()?.let { TrafficAlert(alert.line.displayName, it) }
                }
            }
        }
    }
}

@Composable
private fun RenameDialog(favorite: FavoritePlace, onDone: (String?) -> Unit) {
    var name by remember { mutableStateOf(favorite.name) }
    AlertDialog(
        onDismissRequest = { onDone(null) },
        title = { Text(t("Renommer le favori")) },
        text = { OutlinedTextField(name, { name = it }, singleLine = true, label = { Text(t("Nom")) }) },
        confirmButton = { TextButton({ onDone(name) }) { Text(t("Renommer")) } },
        dismissButton = { TextButton({ onDone(null) }) { Text(t("Annuler")) } },
        containerColor = Palette.surfaceRaised,
    )
}
