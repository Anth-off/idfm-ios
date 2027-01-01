package com.anthoff.ligne.map

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material.icons.rounded.NearMe
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.LiveMapViewport
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.LiveDot
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.Spinner
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

/**
 * Onglet « Carte » : les métros, RER, trains, trams et bus de la zone affichée, qui avancent en direct (positions
 * estimées par le serveur de l'app d'après les horaires en temps réel d'Île-de-France Mobilités). Rien ne tourne hors
 * de l'écran : ni requêtes, ni animation, ni localisation.
 */
@Composable
fun MapScreen(model: AppModel, bottomInset: Dp) {
    val live = model.liveMap
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val active = lifecycle.isAtLeast(Lifecycle.State.RESUMED)
    var selection by remember { mutableStateOf<LiveMapSelection?>(null) }
    var stopsOf by remember { mutableStateOf<LiveMapSelection?>(null) }
    var follow by remember { mutableStateOf<LiveMapFollow?>(null) }
    var showsInfo by remember { mutableStateOf(false) }
    val camera = remember { LiveMapCamera() }
    var marker by remember { mutableStateOf(model.mapFocus) }
    DisposableEffect(Unit) { onDispose { model.mapFocus = null } }
    val showsUser = model.location.isAuthorized
    val hasMap = model.config.mapboxToken != null

    LaunchedEffect(active) {
        live.setActive(active)
        if (active) live.run()
    }
    DisposableEffect(Unit) {
        onDispose {
            live.setActive(false)
            live.vehicleOpened(null)
        }
    }
    LaunchedEffect(selection?.id) { live.vehicleOpened(selection?.id) }
    // La fiche reprend le véhicule de chaque nouvelle réponse (prochain arrêt, retard à jour).
    LaunchedEffect(live.generation) {
        val current = selection ?: return@LaunchedEffect
        val fresh = live.response.vehicles.firstOrNull { it.id == current.id } ?: return@LaunchedEffect
        selection = LiveMapSelection(fresh, live.response.lines[fresh.line] ?: current.line)
    }

    fun select(id: String?) {
        if (id == selection?.id) return
        val vehicle = id?.let { wanted -> live.response.vehicles.firstOrNull { it.id == wanted } }
        val line = vehicle?.let { live.response.lines[it.line] }
        selection = if (vehicle != null && line != null) LiveMapSelection(vehicle, line) else null
        follow = null
        selection?.let { selected ->
            showsInfo = false
            // Montrer le véhicule au premier toucher, sans changer le zoom ni enclencher le suivi.
            camera.centerOnVehicle(selected, live.relief, zoomIn = false)
        }
    }

    var controlsHeight by remember { mutableIntStateOf(0) }
    var cardHeight by remember { mutableIntStateOf(0) }
    BoxWithConstraints(Modifier.fillMaxSize().background(Palette.background)) {
        val density = LocalDensity.current
        val cardBottom = bottomInset + 10.dp
        val viewport = with(density) {
            LiveMapViewport.measure(
                height = constraints.maxHeight,
                controls = controlsHeight,
                footer = ((if (selection == null) bottomInset else cardBottom) + 4.dp).roundToPx(),
                card = cardHeight.takeIf { selection != null },
                attributionHeight = 24.dp.roundToPx(),
                minMapHeight = 148.dp.roundToPx(),
            )
        }
        if (hasMap) {
            LiveMapbox(
                live = live,
                active = active,
                showsUser = showsUser,
                selectedID = selection?.id,
                follow = follow,
                userPosition = if (follow == LiveMapFollow.User) model.location.coordinate else null,
                initialCenter = marker ?: model.location.coordinate?.takeIf { com.anthoff.ligne.core.PlaceSearch.isInIleDeFrance(it) },
                camera = camera,
                viewport = viewport,
                onSelect = { select(it) },
                onUserMoved = { follow = null; marker = null },
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            // Sans jeton Mapbox dans cette version (compilation locale) : pas de fond de carte.
            Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                EmptyState(title = t("Carte"), message = statusText(model, live))
            }
        }

        if (marker != null && follow == null && selection == null) Icon(Icons.Rounded.MyLocation,
            t("Lieu sélectionné"), tint = Palette.position, modifier = Modifier.align(Alignment.Center).size(34.dp))
        // L'heure et la batterie restent lisibles sur la carte de jour, claire.
        Box(
            Modifier.fillMaxWidth().height(56.dp)
                .background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.45f), Color.Transparent))),
        )

        Column(
            Modifier.onSizeChanged { controlsHeight = it.height }
                .heightIn(max = if (selection == null) maxHeight else (maxHeight - cardBottom).coerceAtLeast(0.dp) * 0.55f)
                .statusBarsPadding().verticalScroll(rememberScrollState()).padding(top = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LiveMapFilter.entries.forEach { filter ->
                    FilterChip(filter, on = filter.key in live.selected) { live.toggle(filter) }
                }
            }
            StatusPill(model, live, showsInfo, Modifier.padding(horizontal = 16.dp)) {
                if (live.status is LiveMapStatus.Failed) live.retry() else showsInfo = !showsInfo
            }
            AnimatedVisibility(showsInfo, enter = fadeIn() + slideInVertically(), exit = fadeOut() + slideOutVertically()) {
                Text(
                    t("Positions estimées d'après les horaires en temps réel d'Île-de-France Mobilités, relus chaque minute en journée, et recalées quand un voyageur à bord partage la sienne : les véhicules ne transmettent pas leur position GPS. Touchez un véhicule pour voir ses prochains arrêts."),
                    color = Palette.textSecondary, fontSize = 13.sp,
                    modifier = Modifier.padding(horizontal = 16.dp).fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp)).background(Palette.surface.copy(alpha = 0.96f))
                        .border(1.dp, Palette.stroke, RoundedCornerShape(14.dp))
                        .pressable(scale = 1f) { showsInfo = false }
                        .padding(12.dp),
                )
            }
        }

        Column(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = cardBottom),
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (hasMap && selection == null) MapOptions(model, active, camera) { showsInfo = false }
            if (showsUser && hasMap && selection == null) {
                val following = follow == LiveMapFollow.User
                CircleButton(
                    if (following) Icons.Rounded.NearMe else Icons.Rounded.MyLocation,
                    if (following) t("La carte suit votre position") else t("Suivre ma position"),
                    size = 46.dp, background = Palette.surface.copy(alpha = 0.94f),
                    tint = if (following) Palette.position else Palette.text, border = true,
                ) {
                    follow = LiveMapFollow.User
                    model.location.coordinate?.let { camera.center(it, zoom = if (live.relief) 16.3 else 14.5) }
                }
            }
            AnimatedVisibility(
                selection != null,
                enter = fadeIn() + slideInVertically { it / 2 },
                exit = fadeOut() + slideOutVertically { it / 2 },
            ) {
                selection?.let { selected ->
                    VehicleCard(
                        modifier = Modifier.heightIn(max = with(density) { viewport.maxCardHeight.toDp() })
                            .onSizeChanged { cardHeight = it.height },
                        selection = selected,
                        client = live.client,
                        following = follow == LiveMapFollow.Vehicle(selected.id),
                        onCenter = {
                            follow = LiveMapFollow.Vehicle(selected.id)
                            camera.centerOnVehicle(selected, live.relief)
                        },
                        onStops = { stopsOf = selected },
                        onClose = { select(null) },
                    )
                }
            }
        }
    }

    stopsOf?.let { selected ->
        VehicleStopsSheet(selected, live.client) {
            stopsOf = null
            camera.centerOnVehicle(selected, live.relief)
        }
    }
}

@Composable
private fun FilterChip(filter: LiveMapFilter, on: Boolean, onClick: () -> Unit) {
    Row(
        Modifier
            .shadow(5.dp, CircleShape).clip(CircleShape)
            .background(if (on) Palette.text.copy(alpha = 0.95f) else Palette.surface.copy(alpha = 0.96f))
            .border(1.dp, if (on) Color.Transparent else Palette.stroke, CircleShape)
            .pressable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        val color = if (on) Palette.background else Palette.textSecondary
        Icon(filter.icon, contentDescription = null, tint = color, modifier = Modifier.size(15.dp))
        Text(filter.title, color = color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun StatusPill(model: AppModel, live: LiveMapStore, showsInfo: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val status = live.status
    Row(
        modifier
            .clip(CircleShape)
            .background(Palette.surface.copy(alpha = 0.96f))
            .border(1.dp, Palette.stroke, CircleShape)
            .pressable(scale = 0.98f, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val warning = status is LiveMapStatus.Failed || status is LiveMapStatus.Unavailable ||
            (status is LiveMapStatus.Live && live.response.lateMinutes != null)
        when {
            status is LiveMapStatus.Loading -> Spinner(size = 12.dp, color = Palette.muted)
            warning -> Icon(Icons.Rounded.WarningAmber, contentDescription = null, tint = Palette.warning, modifier = Modifier.size(13.dp))
            else -> LiveDot(size = 7.dp)
        }
        Text(
            statusText(model, live), color = Palette.textSecondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 2, modifier = Modifier.weight(1f, fill = false),
        )
        Icon(
            when {
                status is LiveMapStatus.Failed -> Icons.Rounded.Refresh
                showsInfo -> Icons.Rounded.ExpandLess
                else -> Icons.Rounded.Info
            },
            contentDescription = if (status is LiveMapStatus.Failed) t("Réessayer") else t("Explication des positions"),
            tint = Palette.faint, modifier = Modifier.size(14.dp),
        )
    }
}

/** Ce que dit la carte : chargement, panne, ou le nombre de véhicules en circulation dans la zone. */
private fun statusText(model: AppModel, live: LiveMapStore): String = when (val status = live.status) {
    LiveMapStatus.Unavailable ->
        if (model.isDemo) t("Carte en temps réel indisponible en mode démo") else t("Carte en temps réel bientôt disponible")
    is LiveMapStatus.Failed -> status.message
    LiveMapStatus.Loading -> t("Chargement des véhicules…")
    LiveMapStatus.Idle -> when {
        live.selected.isEmpty() -> t("Choisissez au moins un mode de transport")
        live.busesNeedZoom -> t("Zoomez pour voir les bus")
        else -> t("Positions estimées en direct")
    }
    is LiveMapStatus.Live -> {
        val count = status.count
        val late = live.response.lateMinutes
        when {
            late != null ->
                if (count == 0) t("Temps réel momentanément indisponible") else t("%lld en circulation · données d'il y a %lld min", count, late)
            live.busesNeedZoom ->
                if (count == 0) t("Zoomez pour voir les bus") else t("%lld en circulation · zoomez pour voir les bus", count)
            status.truncated -> t("%lld en circulation · zoomez pour tout voir", count)
            count == 0 -> t("Aucun véhicule en circulation ici pour l'instant")
            else -> {
                val real = live.response.vehicles.count { it.observed != null }
                if (real > 0) {
                    val plural = if (real > 1) "s" else ""
                    t("%lld en circulation · %lld position%@ réelle%@", count, real, plural, plural)
                } else {
                    t("%lld en circulation · positions estimées", count)
                }
            }
        }
    }
}
