package com.anthoff.ligne

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.guidance.GuidanceBar
import com.anthoff.ligne.guidance.GuidanceScreen
import com.anthoff.ligne.history.HistoryScreen
import com.anthoff.ligne.home.HomeScreen
import com.anthoff.ligne.home.PlaceSearchScreen
import com.anthoff.ligne.journeys.JourneyDetailScreen
import com.anthoff.ligne.journeys.JourneyListScreen
import com.anthoff.ligne.map.MapScreen
import com.anthoff.ligne.settings.SettingsScreen
import com.anthoff.ligne.settings.Usage
import com.anthoff.ligne.traffic.TrafficScreen
import com.anthoff.ligne.ui.LigneTheme
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.LocalBottomBar
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.ToastHost
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

class MainActivity : ComponentActivity() {
    private val model: AppModel get() = LigneApplication.model

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.action == com.anthoff.ligne.updates.UpdateJob.OPEN) model.updates?.panel = true
        if (intent.action == "com.anthoff.ligne.ALERTES" && model.account.connected) model.showAlerts = true
        else if (intent.action == com.anthoff.ligne.map.VehicleWatch.OPEN) com.anthoff.ligne.map.VehicleWatch.open()
        val bars = SystemBarStyle.dark(Palette.background.toArgb())
        enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
        setContent {
            LigneTheme {
                // Seul un changement de profil réinitialise la navigation et les effets de démarrage.
                key(model) { LigneApp(model) }
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        if (intent.action == com.anthoff.ligne.updates.UpdateJob.OPEN) model.updates?.panel = true
        else if (intent.action == "com.anthoff.ligne.ALERTES" && model.account.connected) model.showAlerts = true
        else if (intent.action == com.anthoff.ligne.map.VehicleWatch.OPEN) com.anthoff.ligne.map.VehicleWatch.open()
        else if (model.guidance != null) model.expandGuidance()
    }

    override fun onStart() {
        super.onStart()
        model.account.refresh()
        model.guidance?.diagnostics?.lifecycle("premier-plan")
        model.archive.retry(model.account)
        model.location.refreshPermission()
        model.resumeIfNeeded()
        model.updates?.opened()
        if (model.guidance == null && model.location.isAuthorized) model.location.start(precise = false)
    }

    override fun onStop() {
        super.onStop()
        // Sans trajet en cours, plus de position en arrière-plan.
        model.guidance?.diagnostics?.lifecycle("arriere-plan")
        model.guidance?.saveActive(true)
        if (model.guidance == null) model.location.stop()
    }
}

/** Les cinq onglets de l'app, comme sur l'iPhone. */
enum class Tab(val key: String, val icon: Int, val iconOn: Int) {
    trajet("Trajet", R.drawable.ic_tab_trajet, R.drawable.ic_tab_trajet_on),
    carte("Carte", R.drawable.ic_tab_carte, R.drawable.ic_tab_carte_on),
    trajets("Mes trajets", R.drawable.ic_tab_trajets, R.drawable.ic_tab_trajets_on),
    trafic("Trafic", R.drawable.ic_tab_trafic, R.drawable.ic_tab_trafic_on),
    reglages("Réglages", R.drawable.ic_tab_reglages, R.drawable.ic_tab_reglages_on),
}

/** L'onglet Trajet : l'accueil, puis les itinéraires, puis le détail de l'un d'eux. */
private sealed class Screen {
    object Home : Screen()
    object Results : Screen()
}

@Composable
fun LigneApp(model: AppModel) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var tab by rememberSaveable { mutableStateOf(Tab.trajet) }
    var screen by remember { mutableStateOf<Screen>(Screen.Home) }
    var detail by remember { mutableStateOf<Journey?>(null) }
    var picking by remember { mutableStateOf<PlaceField?>(null) }

    val locationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.location.refreshPermission()
        if (model.location.isAuthorized) model.location.start(precise = false) else model.location.isDenied = true
    }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}

    LaunchedEffect(model.introduction) {
        model.account.observe()
        if (model.introduction) return@LaunchedEffect
        model.location.refreshPermission()
        if (model.location.isAuthorized && model.guidance == null) model.location.start(precise = false)
        if (!model.location.isAuthorized && !model.location.isDenied) {
            locationPermission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
        }
    }
    LaunchedEffect(model.resultsRequest) {
        if (model.resultsRequest > 0) {
            tab = Tab.trajet
            screen = Screen.Results
        }
    }

    fun startGuidance(journey: Journey) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        model.startGuidance(journey)
    }

    LaunchedEffect(model.detailRequest) {
        model.detailRequest?.let {
            tab = Tab.trajet
            screen = Screen.Results
            detail = it
            model.detailRequest = null
        }
    }
    LaunchedEffect(model.showMap) {
        if (model.showMap) {
            model.minimizeGuidance()
            tab = Tab.carte
            model.showMap = false
        }
    }
    com.anthoff.ligne.settings.ObserveUsage(model.usage, when {
        model.showProfile -> Usage.Screen.account
        model.showPass -> Usage.Screen.pass
        model.guidance != null && model.isGuidanceExpanded -> Usage.Screen.guidance
        picking != null -> Usage.Screen.search
        tab == Tab.carte -> Usage.Screen.map
        tab == Tab.reglages -> Usage.Screen.settings
        tab == Tab.trafic -> Usage.Screen.traffic
        tab == Tab.trajets -> Usage.Screen.history
        detail != null -> Usage.Screen.route
        screen == Screen.Results -> Usage.Screen.results
        else -> Usage.Screen.home
    })
    MonitorConnectivity(model, tab == Tab.trajet && screen == Screen.Results)
    val session = model.guidance
    LaunchedEffect(model, session, model.isDemo) {
        if (session == null) model.updates?.opened()
    }
    Box(Modifier.fillMaxSize().background(Palette.background)) {
        var bottom by remember { mutableStateOf(80.dp) }
        val density = LocalDensity.current
        val inset = if (tab == Tab.trajet && screen != Screen.Home) bottom else 0.dp
        CompositionLocalProvider(LocalBottomBar provides bottom) {
            Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal))) {
                Box(Modifier.fillMaxSize().padding(bottom = inset)) {
                    when (tab) {
                        Tab.trajet -> AnimatedContent(
                            screen,
                            transitionSpec = {
                                val forward = targetState !is Screen.Home && initialState is Screen.Home
                                if (model.reducedEffects) androidx.compose.animation.EnterTransition.None togetherWith androidx.compose.animation.ExitTransition.None
                                else if (forward) slideInHorizontally { it / 3 } + fadeIn() togetherWith slideOutHorizontally { -it / 3 } + fadeOut()
                                else slideInHorizontally { -it / 3 } + fadeIn() togetherWith slideOutHorizontally { it / 3 } + fadeOut()
                            },
                            label = "trajet",
                        ) { current ->
                            when (current) {
                                Screen.Home -> HomeScreen(
                                    model,
                                    onPick = { picking = it },
                                    onShowResults = { screen = Screen.Results },
                                    onShowTraffic = { tab = Tab.trafic },
                                )
                                Screen.Results -> JourneyListScreen(
                                    model,
                                    onBack = { screen = Screen.Home },
                                    onDetail = { detail = it },
                                    onStartGuidance = ::startGuidance,
                                )
                            }
                        }
                        Tab.carte -> MapScreen(model, bottom)
                        Tab.trajets -> HistoryScreen(model, onRepeat = { name -> model.searchTo(name) })
                        Tab.trafic -> TrafficScreen(model)
                        Tab.reglages -> SettingsScreen(model)
                    }
                    ToastHost(Modifier.align(Alignment.BottomCenter).padding(bottom = bottom - inset))
                }
                if (inset == 0.dp && tab != Tab.carte) {
                    Box(Modifier.fillMaxWidth().height(bottom + 16.dp).align(Alignment.BottomCenter)
                        .background(Brush.verticalGradient(listOf(Color.Transparent, Palette.background.copy(alpha = 0.94f)))))
                }
                Column(Modifier.align(Alignment.BottomCenter).onSizeChanged { bottom = with(density) { it.height.toDp() } }) {
                    if (session != null && !model.isGuidanceExpanded) GuidanceBar(model, session)
                    TabBar(tab, model.worstStatuses.size) { selected ->
                        if (selected == tab && tab == Tab.trajet) screen = Screen.Home
                        tab = selected
                    }
                }
            }
        }
        detail?.let { route ->
            JourneyDetailScreen(model, route, onBack = { detail = null }, onStartGuidance = {
                detail = null
                startGuidance(it)
            })
        }
        picking?.let { field -> PlaceSearchScreen(model, field) { picking = null } }

        AnimatedVisibility(
            visible = session != null && model.isGuidanceExpanded,
            enter = if (model.reducedEffects) androidx.compose.animation.EnterTransition.None else slideInVertically { it } + fadeIn(),
            exit = if (model.reducedEffects) androidx.compose.animation.ExitTransition.None else slideOutVertically { it } + fadeOut(),
        ) {
            model.guidance?.let { GuidanceScreen(model, it) }
        }
        if (model.showAlerts) com.anthoff.ligne.ui.DetailPage(t("Mes alertes"), { model.showAlerts = false }) {
            if (model.account.alerts.isEmpty()) com.anthoff.ligne.ui.SmallText(t(if (model.account.busy) "Chargement…" else "Aucune alerte en attente"))
            else com.anthoff.ligne.account.AccountAlerts(model)
            com.anthoff.ligne.ui.ChipButton(t("Actualiser"), isOn = false) { model.account.refresh() }
        }
        if (model.showPass) com.anthoff.ligne.pass.PassScreen(model)
        if (model.showProfile) com.anthoff.ligne.account.ProfileScreen(model)
        if (model.introduction || model.news) com.anthoff.ligne.settings.Introduction(model)
        com.anthoff.ligne.updates.UpdatePanel(model)
    }
}

@Composable
private fun TabBar(current: Tab, incidents: Int, onSelect: (Tab) -> Unit) {
    val lightMap = current == Tab.carte && com.anthoff.ligne.map.ambiance(LigneApplication.model.liveMap) == com.anthoff.ligne.core.MapAmbiance.day
    val background = if (lightMap) Color(0xEEF9F9F9) else Color(0xEB1B2028)
    val inactive = if (lightMap) Palette.background else Palette.text
    Box(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center) {
        Row(
            Modifier.widthIn(max = 540.dp).fillMaxWidth()
                .shadow(12.dp, CircleShape).clip(CircleShape)
                .background(background).border(1.dp, Color.White.copy(alpha = 0.10f), CircleShape)
                .padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (tab in Tab.entries) {
                val on = tab == current
                val color = if (!on) inactive else if (lightMap) com.anthoff.ligne.pass.passInk else Palette.accent
                Column(
                    Modifier.weight(1f)
                        .background(if (on) inactive.copy(alpha = 0.15f) else Color.Transparent, CircleShape)
                        .pressable(0.94f, haptic = true) { onSelect(tab) }
                        .semantics(mergeDescendants = true) { selected = on; role = Role.Tab }
                        .heightIn(min = 52.dp).padding(vertical = 3.dp),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(painterResource(if (on) tab.iconOn else tab.icon), null, tint = color, modifier = Modifier.size(22.dp))
                        if (tab == Tab.trafic && incidents > 0) {
                            Text(if (incidents > 99) "99+" else incidents.toString(),
                                color = Color.White, fontWeight = FontWeight.Bold, fontSize = 10.sp, textAlign = TextAlign.Center,
                                modifier = Modifier.align(Alignment.TopEnd).offset(11.dp, (-4).dp)
                                    .background(Color(0xFFFF424A), CircleShape).widthIn(min = 17.dp).padding(2.dp))
                        }
                    }
                    Spacer(Modifier.height(3.dp))
                    // Les libellés longs restent lisibles même au bord de la capsule.
                    val label = t(tab.key)
                    BasicText(label, modifier = Modifier.padding(horizontal = 4.dp),
                        style = TextStyle(color = color, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center,
                            fontFamily = if (label.length > 9) Fonts.condensed else null),
                        autoSize = TextAutoSize.StepBased(8.sp, 10.sp, 0.5.sp),
                        maxLines = if (LocalDensity.current.fontScale > 1.15f) 2 else 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}
