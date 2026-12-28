package com.anthoff.ligne.journeys

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.ListAlt
import androidx.compose.material.icons.automirrored.rounded.AltRoute
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.animation.core.animateFloatAsState
import com.anthoff.ligne.home.TimeSheet
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.JourneySort
import com.anthoff.ligne.LoadState
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.RouteSteps
import com.anthoff.ligne.core.TrafficLevel
import com.anthoff.ligne.core.TransitError
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.CircleButton
import com.anthoff.ligne.ui.EmptyState
import com.anthoff.ligne.ui.Eyebrow
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LegChain
import com.anthoff.ligne.ui.LiveDot
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.PrimaryButton
import com.anthoff.ligne.ui.SegmentBar
import com.anthoff.ligne.ui.SegmentedChoice
import com.anthoff.ligne.ui.SkeletonCard
import com.anthoff.ligne.ui.Spinner
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t
import kotlinx.coroutines.delay

/** Les itinéraires trouvés : tri, plan B si une ligne est perturbée, « Plus tard », rappel et guidage. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun JourneyListScreen(
    model: AppModel,
    onBack: () -> Unit,
    onDetail: (Journey) -> Unit,
    onStartGuidance: (Journey) -> Unit,
) {
    BackHandler(onBack = onBack)
    val now by produceState(Date.now()) {
        while (true) {
            delay(30_000)
            value = Date.now()
        }
    }
    val journeys = model.sortedJourneys
    val selected = model.selectedJourney

    val position = rememberLazyListState()
    var reminder by remember(selected?.id) { mutableStateOf<String?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    LaunchedEffect(model.journeyLoad, refreshing) { if (model.journeyLoad != LoadState.Loading) refreshing = false }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Box(Modifier.padding(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 14.dp)) { Header(model, onBack) }
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = {
            if (model.journeyLoad != LoadState.Loading) {
                refreshing = true
                model.search(keepSelection = true)
            }
        }, modifier = Modifier.fillMaxWidth().weight(1f)) {
            LazyColumn(
                state = position,
                contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                if (model.disruptedLinesInResults.isNotEmpty() || model.avoidedLines.isNotEmpty()) item { PlanB(model) }
                item { SortBar(model) }
                when (val load = model.journeyLoad) {
                    LoadState.Loading -> items(3) { SkeletonCard() }
                    is LoadState.Failed -> item { Failure(model, load.message) }
                    else -> {
                        itemsIndexed(journeys, key = { _, journey -> journey.id }) { index, journey ->
                            JourneyCard(
                                journey = journey,
                                badge = if (index == 0) sortBadge(model.sort) else null,
                                isSelected = journey.id == selected?.id,
                                now = now,
                                onClick = { model.selectedJourneyID = journey.id },
                                onShowDetail = { onDetail(journey) },
                            )
                        }
                        if (journeys.isNotEmpty()) {
                            item {
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    if (model.isLoadingMore) {
                                        Spinner(20.dp, Palette.muted)
                                    } else {
                                        ChipButton(
                                            if (model.timeMode == JourneyRequest.TimeMode.arrival) t("Plus tôt") else t("Plus tard"),
                                            isOn = false,
                                        ) { model.searchMore() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        val chosen = selected
        if (chosen != null && model.journeyLoad == LoadState.Loaded) {
            reminder?.let {
                Text(it, color = Palette.live, fontSize = 13.sp, fontWeight = FontWeight.Medium,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp))
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 12.dp, bottom = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(56.dp).clip(RoundedCornerShape(18.dp)).background(Palette.surfaceRaised)
                    .pressable(haptic = true) { reminder = model.scheduleLeaveReminder(chosen) }, contentAlignment = Alignment.Center) {
                    Icon(if (reminder == null) Icons.Outlined.Notifications else Icons.Rounded.NotificationsActive,
                        t("Me prévenir quand partir"), tint = Palette.text, modifier = Modifier.size(22.dp))
                }
                PrimaryButton(t("Démarrer le guidage"), Modifier.weight(1f), icon = Icons.Rounded.Navigation) {
                    onStartGuidance(chosen)
                }
            }
        }
    }
}

@Composable
private fun Header(model: AppModel, onBack: () -> Unit) {
    var date by remember { mutableStateOf(false) }
    if (date) {
        val original = remember { model.date to model.timeMode }
        TimeSheet(model) {
            date = false
            if (original != (model.date to model.timeMode)) model.search()
        }
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        CircleButton(Icons.Rounded.ChevronLeft, t("Retour"), size = 44.dp, onClick = onBack)
        Column(Modifier.weight(1f).pressable { date = true }) {
            Text(
                "${LigneFormat.shortName(model.resolvedOrigin?.name ?: t("Départ"))} → ${LigneFormat.shortName(model.destination?.name ?: "")}",
                color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            Text(whenLabel(model), color = Palette.muted, fontSize = 13.sp)
        }
    }
}

private fun whenLabel(model: AppModel): String {
    val date = model.date ?: return t("Départ maintenant · %@", LigneFormat.time(Date.now()))
    return if (model.timeMode == JourneyRequest.TimeMode.departure) t("Départ à %@", LigneFormat.time(date))
    else t("Arrivée à %@", LigneFormat.time(date))
}

@Composable
private fun SortBar(model: AppModel) {
    SegmentedChoice(JourneySort.entries.map { it to it.title }, model.sort) {
        model.sort = it
        model.selectedJourneyID = model.sortedJourneys.firstOrNull()?.id
    }
}

private fun sortBadge(sort: JourneySort): String = when (sort) {
    JourneySort.fastest -> t("Recommandé")
    JourneySort.lessWalking -> t("Le moins de marche")
    JourneySort.fewerTransfers -> t("Le plus simple")
}

/** Une ligne des résultats est interrompue ou perturbée : « Plan B : éviter … ». Les lignes évitées, à rétablir. */
@Composable
private fun PlanB(model: AppModel) {
    val disrupted = model.disruptedLinesInResults
    Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.animateContentSize()) {
        for (status in disrupted.take(2)) {
            val blocked = status.level == TrafficLevel.blocked
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(Palette.warningBackground)
                    .padding(14.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                com.anthoff.ligne.ui.LineBadge(status.line, 28.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        if (blocked) t("%@ interrompu", status.line.displayName) else t("%@ perturbé", status.line.displayName),
                        color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold,
                    )
                    status.messages.firstOrNull()?.let {
                        Text(it, color = Palette.warningText, fontSize = 13.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    }
                    ChipButton(t("Plan B : éviter %@", status.line.displayName), icon = Icons.AutoMirrored.Rounded.AltRoute) { model.avoid(status.line) }
                }
            }
        }
        if (model.avoidedLines.isNotEmpty()) {
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(t("Plan B, sans :"), color = Palette.muted, fontSize = 13.sp)
                for (line in model.avoidedLines) {
                    ChipButton(line.code.ifEmpty { line.modeName }, icon = Icons.Rounded.Close) { model.stopAvoiding(line) }
                }
            }
        }
    }
}

@Composable
private fun Failure(model: AppModel, message: String) {
    when (model.journeyError) {
        TransitError.Network -> EmptyState(
            title = t("Pas de réseau"),
            message = t("La recherche repart toute seule dès que le réseau revient."),
        ) { ChipButton(t("Réessayer"), icon = Icons.Rounded.Refresh) { model.search() } }
        TransitError.NoSolution -> EmptyState(
            title = t("Aucun itinéraire à cette heure-ci"),
            message = when {
                model.wheelchair -> t("Sans escaliers, il n'y a pas de chemin possible. Essayez avec, ou à une autre heure.")
                model.avoidedLines.isNotEmpty() -> t("En évitant cette ligne, il n'y a pas de chemin possible. Essayez sans, ou à une autre heure.")
                else -> t("Le service est peut-être fini pour aujourd'hui. Essayez une autre heure, ou un arrêt proche.")
            },
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (model.wheelchair) ChipButton(t("Autoriser les escaliers")) {
                    model.wheelchair = false
                    model.search()
                }
                if (model.avoidedLines.isNotEmpty()) ChipButton(t("Ne plus éviter de ligne")) {
                    model.avoidedLines = emptyList()
                    model.search()
                }
                val scheduled = model.date != null
                ChipButton(t(if (scheduled) "Partir maintenant" else "Partir dans 30 min")) {
                    model.timeMode = JourneyRequest.TimeMode.departure
                    model.date = if (scheduled) null else Date.now() + 1800
                    model.search()
                }
            }
        }
        null -> EmptyState(title = message, message = "") {
            ChipButton(t("Réessayer"), icon = Icons.Rounded.Refresh) { model.search() }
        }
        else -> EmptyState(title = t("Le service ne répond pas"), message = message) {
            ChipButton(t("Réessayer"), icon = Icons.Rounded.Refresh) { model.search() }
        }
    }
}

/** Un itinéraire : durée, heures, la barre des sections, les lignes, le trajet en clair, le premier départ. */
@Composable
fun JourneyCard(
    journey: Journey,
    badge: String?,
    isSelected: Boolean,
    now: Date,
    onClick: () -> Unit,
    onShowDetail: (() -> Unit)?,
) {
    val scale by animateFloatAsState(if (isSelected) 1f else 0.985f, label = "sélection")
    Column(
        Modifier
            .fillMaxWidth()
            .scale(scale)
            .clip(RoundedCornerShape(24.dp))
            .background(Palette.surface)
            .border(1.5.dp, if (isSelected) Palette.text else Color.Transparent, RoundedCornerShape(24.dp))
            .pressable(0.98f, onClick = onClick)
            .padding(18.dp)
            .animateContentSize(),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (badge != null) Eyebrow(badge, color = Palette.live)
                Text(LigneFormat.duration(journey.duration), style = Fonts.display(if (badge == null) 30.sp else 40.sp), color = Palette.text)
            }
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    "${LigneFormat.time(journey.departure)} → ${LigneFormat.time(journey.arrival)}",
                    color = if (badge == null) Palette.muted else Palette.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                )
                Text(LigneFormat.transfers(journey.transfers, journey.transitLegs.isNotEmpty()), color = Palette.muted, fontSize = 12.sp)
            }
        }
        SegmentBar(journey)
        LegChain(journey)
        Text(RouteSteps.oneLine(journey), color = Palette.textSecondary, fontSize = 13.sp)
        ReliabilityNote(journey)
        val first = journey.transitLegs.firstOrNull()
        val line = first?.line
        if (first != null && line != null) {
            Box(Modifier.fillMaxWidth().height(1.dp).background(Palette.divider))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (first.isRealtime || first.observedAt != null) LiveDot()
                Text(
                    buildAnnotatedString {
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold, color = if (first.isRealtime) Palette.live else Palette.text)) {
                            append(LigneFormat.countdown(first.departure, now))
                        }
                        withStyle(SpanStyle(color = Palette.textSecondary)) {
                            append(t(" · %@, dir. %@", LigneFormat.shortName(first.boardingStop?.name ?: ""), line.shortDirection))
                        }
                    },
                    fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                )
                journey.fareCents?.let { Text(LigneFormat.fare(it), color = Palette.muted, fontSize = 13.sp) }
            }
        }
        if (isSelected && onShowDetail != null) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(Palette.surfaceRaised)
                    .pressable(0.98f, onClick = onShowDetail)
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.AutoMirrored.Rounded.ListAlt, null, tint = Palette.text, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(t("Voir le détail du trajet"), color = Palette.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = Palette.faint, modifier = Modifier.size(18.dp))
            }
        }
    }
}

/** Ponctualité mesurée à cette heure : « Souvent en retard » si une ligne l'est, « Fiable » si toutes le sont. */
@Composable
private fun ReliabilityNote(journey: Journey) {
    val known = journey.transitLegs.mapNotNull { it.reliability }
    val worst = known.maxByOrNull { it.delay }
    if (worst != null && worst.isOftenLate) {
        Text(
            t("Souvent en retard à cette heure · %lld min en moyenne", maxOf(1, Math.round(worst.delay / 60.0).toInt())),
            color = Palette.warning, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
        )
    } else if (known.isNotEmpty() && known.size == journey.transitLegs.size && known.all { it.isDependable }) {
        Text(t("Fiable à cette heure"), color = Palette.live, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}
