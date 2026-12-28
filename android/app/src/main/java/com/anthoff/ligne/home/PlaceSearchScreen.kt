package com.anthoff.ligne.home

import android.content.Context
import android.location.Geocoder
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.foundation.layout.fillMaxHeight
import com.anthoff.ligne.core.distance
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.rounded.DirectionsBus
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LocationCity
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Storefront
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material.icons.rounded.Work
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.PlaceField
import com.anthoff.ligne.core.Coordinate
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.Place
import com.anthoff.ligne.core.PlaceResults
import com.anthoff.ligne.core.PlaceSearch
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.GroupTitle
import com.anthoff.ligne.ui.PageTitle
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.SearchBar
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** L'icône d'un lieu : gare, arrêt de bus, adresse, commerce… */
object PlaceIcons {
    fun of(place: Place): ImageVector = when (place.kind) {
        Place.Kind.stopArea, Place.Kind.stopPoint ->
            if (place.label.contains("bus", ignoreCase = true)) Icons.Rounded.DirectionsBus else Icons.Rounded.Train
        Place.Kind.poi -> Icons.Rounded.Storefront
        Place.Kind.city -> Icons.Rounded.LocationCity
        Place.Kind.currentLocation -> Icons.Rounded.MyLocation
        else -> Icons.Rounded.Place
    }
}

/** Les adresses et lieux d'Android (le géocodeur du téléphone), comme Plans sur l'iPhone : en plus des gares de PRIM. */
object AndroidPlaces {
    @Suppress("DEPRECATION")
    suspend fun search(context: Context, query: String, around: Coordinate?): List<Place> = withContext(Dispatchers.IO) {
        if (!Geocoder.isPresent()) return@withContext emptyList()
        val geocoder = Geocoder(context, java.util.Locale.FRANCE)
        // L'Île-de-France : PRIM ne fait pas d'itinéraire au-delà.
        val nearby = around?.takeIf { PlaceSearch.isInIleDeFrance(it) }?.let { p ->
            runCatching { geocoder.getFromLocationName(query, 8, p.latitude - 0.045, p.longitude - 0.065,
                p.latitude + 0.045, p.longitude + 0.065) }.getOrNull()
        }.orEmpty()
        val found = nearby.ifEmpty {
            runCatching { geocoder.getFromLocationName(query, 8, 48.10, 1.40, 49.25, 3.60) }.getOrNull() ?: emptyList()
        }
        found.mapNotNull { address ->
            if (!address.hasLatitude() || !address.hasLongitude()) return@mapNotNull null
            val coordinate = Coordinate(address.latitude, address.longitude)
            if (!PlaceSearch.isInIleDeFrance(coordinate)) return@mapNotNull null
            val street = listOfNotNull(address.subThoroughfare, address.thoroughfare).joinToString(" ").ifBlank { null }
            val name = address.featureName?.takeIf { it != address.subThoroughfare && it.isNotBlank() && street?.contains(it) != true }
                ?: street ?: address.locality ?: return@mapNotNull null
            val city = address.locality ?: address.subAdminArea
            val label = listOfNotNull(name, street?.takeIf { it != name }, city?.takeIf { it != name }).joinToString(", ")
            Place(
                id = Place.MAPS_PREFIX + "%.6f;%.6f".format(java.util.Locale.ROOT, coordinate.longitude, coordinate.latitude),
                name = name,
                label = label,
                kind = if (street != null && name == street) Place.Kind.address else Place.Kind.poi,
                coordinate = coordinate,
            )
        }.distinctBy { it.label }
    }
}

/** Choisir un lieu : départ, arrivée, maison, travail ou favori. Les gares de PRIM et les adresses d'Android, classées ensemble. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun PlaceSearchScreen(model: AppModel, field: PlaceField, onClose: () -> Unit) {
    val context = LocalContext.current
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf(PlaceResults()) }
    var loading by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    var area by remember { mutableStateOf<Place?>(null) }
    var chooseArea by remember { mutableStateOf(false) }
    var showMap by remember { mutableStateOf(false) }
    var previousQuery by remember { mutableStateOf("") }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }

    val saved = remember(model.favorites, model.recents, model.home, model.work) {
        listOfNotNull(model.home, model.work) + model.favorites.map { it.place } + model.recents
    }

    LaunchedEffect(query, area) {
        val text = query.trim()
        if (text.length < 2) {
            results = PlaceResults()
            loading = false
            return@LaunchedEffect
        }
        loading = true
        results = PlaceResults()
        delay(250)
        failed = false
        val around = area?.coordinate ?: model.location.coordinate ?: model.location.approximateCoordinate
        val (transit, nearby) = coroutineScope {
            val prim = async { runCatching { model.service.places(text, around) }.getOrNull() }
            val android = async { if (model.isDemo) emptyList() else AndroidPlaces.search(context, text, around) }
            prim.await() to android.await()
        }
        failed = transit == null && nearby.isEmpty()
        results = PlaceSearch.merge(text, transit ?: emptyList(), nearby, around ?: PlaceSearch.parisCenter, saved)
        loading = false
    }

    fun choose(place: Place) {
        if (chooseArea) {
            area = place
            chooseArea = false
            query = previousQuery
            return
        }
        when (field) {
            PlaceField.origin -> model.origin = if (place.kind == Place.Kind.currentLocation) null else place
            PlaceField.destination -> model.destination = place
            PlaceField.home -> model.home = place
            PlaceField.work -> model.work = place
            PlaceField.favorite -> model.addFavorite(place)
        }
        if (place.kind != Place.Kind.currentLocation) model.remember(place)
        onClose()
    }

    val title = if (chooseArea) t("Autour de…") else when (field) {
        PlaceField.origin -> t("Départ")
        PlaceField.destination -> t("Arrivée")
        PlaceField.home -> t("Maison")
        PlaceField.work -> t("Travail")
        PlaceField.favorite -> t("Ajouter un lieu favori")
    }

    fun close() {
        if (chooseArea) { query = previousQuery; chooseArea = false } else onClose()
    }
    ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = Palette.background, dragHandle = null, shape = RoundedCornerShape(topStart = 30.dp, topEnd = 30.dp)) {
        if (showMap) MapPicker(area?.coordinate ?: model.location.coordinate, { showMap = false }) {
            showMap = false
            choose(it)
        }
        LaunchedEffect(showMap) {
            if (!showMap) {
                androidx.compose.runtime.withFrameNanos { }
                focus.requestFocus()
            }
        }
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.94f)) {
            Box(Modifier.align(Alignment.CenterHorizontally).padding(top = 7.dp).size(38.dp, 5.dp)
                .background(Palette.faint.copy(alpha = 0.6f), CircleShape))
            Column(Modifier.padding(horizontal = 18.dp)) {
                PageTitle(title, ::close, back = chooseArea)
                SearchBar(query, { query = it }, t("Gare, adresse, lieu…"), Modifier.focusRequester(focus), loading) {
                    results.places.firstOrNull()?.let(::choose)
                }
            }
            com.anthoff.ligne.ui.ScrollingChips {
                androidx.compose.foundation.layout.Spacer(Modifier.size(4.dp))
                if (!model.isDemo) ChipButton(if (chooseArea) t("Annuler") else area?.let { it.name + " ×" } ?: t("Près de…"), isOn = chooseArea || area != null) {
                    if (area != null) area = null
                    else if (chooseArea) { query = previousQuery; chooseArea = false }
                    else { previousQuery = query; query = ""; chooseArea = true; focus.requestFocus() }
                }
            }
            LazyColumn(
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                if (query.trim().length < 2) {
                    if (field == PlaceField.origin && !chooseArea) {
                        item {
                            PlaceRow(Icons.Rounded.MyLocation, t("Ma position"), null, "") {
                                model.origin = null
                                onClose()
                            }
                        }
                    }
                    if (model.config.mapboxToken != null && !model.isDemo) {
                        item {
                            PlaceRow(Icons.Rounded.Map, t("Choisir sur la carte"), t("Commerces, monuments, adresses…"), "") {
                                keyboard?.hide()
                                showMap = true
                            }
                        }
                    }
                    if (!model.isDemo && !chooseArea && field in listOf(PlaceField.origin, PlaceField.destination)) {
                        item {
                            GroupTitle(area?.let { t("À proximité de %@", it.name) } ?: t("À proximité"))
                            com.anthoff.ligne.ui.ScrollingChips {
                                for ((category, icon) in listOf("Gare" to Icons.Rounded.Train, "Restaurants" to Icons.Rounded.Restaurant,
                                    "Pharmacies" to Icons.Rounded.LocalPharmacy, "Hôpitaux" to Icons.Rounded.LocalHospital,
                                    "Café" to Icons.Rounded.LocalCafe, "Musées" to Icons.Rounded.Museum, "Parcs" to Icons.Rounded.Park)) {
                                    ChipButton(t(category), icon = icon) { query = t(category) }
                                }
                            }
                        }
                    }
                    if (model.isDemo) {
                        items(com.anthoff.ligne.core.DemoService.suggestions) { place ->
                            PlaceRow(PlaceIcons.of(place), place.name, place.label, "") { choose(place) }
                        }
                    }
                    val shortcuts = listOfNotNull(
                        model.home?.let { Triple(Icons.Rounded.Home, t("Maison"), it) },
                        model.work?.let { Triple(Icons.Rounded.Work, t("Travail"), it) },
                    ) + model.favorites.map { Triple(Icons.Rounded.Star, it.name, it.place) }
                    if (shortcuts.isNotEmpty() && field != PlaceField.home && field != PlaceField.work) {
                        item { Eyebrow(t("Favoris"), modifier = Modifier.padding(start = 8.dp, top = 12.dp, bottom = 6.dp)) }
                        items(shortcuts, key = { "fav-" + it.third.id + it.second }) { (icon, name, place) ->
                            PlaceRow(icon, name, LigneFormat.shortName(place.label), "") { choose(place) }
                        }
                    }
                    if (model.recents.isNotEmpty()) {
                        item { Eyebrow(t("Récents"), modifier = Modifier.padding(start = 8.dp, top = 12.dp, bottom = 6.dp)) }
                        items(model.recents, key = { "recent-" + it.id }) { place ->
                            PlaceRow(PlaceIcons.of(place), LigneFormat.shortName(place.name), place.label.takeIf { it != place.name }, "") { choose(place) }
                        }
                    }
                } else if (results.isEmpty && !loading) {
                    item {
                        if (failed) Text(com.anthoff.ligne.core.tr("Pas de connexion. Vérifiez le réseau et réessayez."),
                            color = Palette.muted, fontSize = 14.sp, modifier = Modifier.padding(16.dp))
                        else EmptyState(t("Aucun résultat pour « %@ »", query),
                            t("Vérifiez l'orthographe, ou essayez une gare, une adresse ou un commerce proche."))
                    }
                } else {
                    for (section in results.sections) {
                        val heading = when (section.group) {
                            PlaceResults.Group.best -> t("Meilleur résultat")
                            PlaceResults.Group.nearest -> section.near?.let { t("Les plus proches de %@", LigneFormat.shortName(it.name)) } ?: t("Les plus proches")
                            PlaceResults.Group.results -> null
                            PlaceResults.Group.others -> t("Autres résultats")
                            PlaceResults.Group.approximate -> t("Résultats approchants")
                        }
                        if (heading != null) {
                            item(key = "h-" + section.id) { Eyebrow(heading, modifier = Modifier.padding(start = 8.dp, top = 12.dp, bottom = 6.dp)) }
                        }
                        items(section.places, key = { section.id + "-" + it.id }) { place ->
                            PlaceRow(PlaceIcons.of(place), place.name, place.label.takeIf { it != place.name }, query,
                                PlaceSearch.distance(place, area?.coordinate ?: model.location.coordinate)) { choose(place) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlaceRow(icon: ImageVector, title: String, subtitle: String?, query: String, distance: Double? = null, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .pressable(0.98f, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(36.dp).clip(CircleShape).background(Palette.surface), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = Palette.text, modifier = Modifier.size(18.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(highlighted(title, query), color = Palette.text, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (subtitle != null) Text(subtitle, color = Palette.muted, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (distance != null) Text(LigneFormat.distance(distance), color = Palette.muted, fontSize = 12.sp)
    }
}

/** Le nom, les mots tapés en gras. */
private fun highlighted(name: String, query: String) = buildAnnotatedString {
    if (query.isBlank()) {
        withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(name) }
        return@buildAnnotatedString
    }
    for (segment in PlaceSearch.highlights(name, query)) {
        withStyle(SpanStyle(fontWeight = if (segment.matched) FontWeight.Bold else FontWeight.Normal)) { append(segment.text) }
    }
}
