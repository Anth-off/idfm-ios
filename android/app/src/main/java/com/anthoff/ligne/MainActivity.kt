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
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.guidance.GuidanceBar
import com.anthoff.ligne.guidance.GuidanceScreen
import com.anthoff.ligne.history.HistoryScreen
import com.anthoff.ligne.home.HomeScreen
import com.anthoff.ligne.home.PlaceSearchScreen
import com.anthoff.ligne.settings.Usage
import com.anthoff.ligne.journeys.JourneyDetailScreen
import com.anthoff.ligne.journeys.JourneyListScreen
import com.anthoff.ligne.map.MapScreen
import com.anthoff.ligne.settings.SettingsScreen
import com.anthoff.ligne.traffic.TrafficScreen
import com.anthoff.ligne.ui.LigneTheme
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.ToastHost
import com.anthoff.ligne.ui.pressable
import com.anthoff.ligne.ui.t

class MainActivity : ComponentActivity() {
    private val model: AppModel get() = LigneApplication.model

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.action == "com.anthoff.ligne.ALERTES" && model.account.connected) model.showAlerts = true
        else if (intent.action == com.anthoff.ligne.map.VehicleWatch.OPEN) com.anthoff.ligne.map.VehicleWatch.open()
        val bars = SystemBarStyle.dark(Palette.background.toArgb())
        enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
        setContent {
            LigneTheme {
                // Une autre langue choisie : toute l'app se redessine dans la nouvelle.
                key(model, Texts.revision) { LigneApp(model) }
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        if (intent.action == "com.anthoff.ligne.ALERTES" && model.account.connected) model.showAlerts = true
        else if (intent.action == com.anthoff.ligne.map.VehicleWatch.OPEN) com.anthoff.ligne.map.VehicleWatch.open()
        else if (model.guidance != null) model.expandGuidance()
    }

    override fun onStart() {
        super.onStart()
        model.account.refresh()
        model.location.refreshPermission()
        model.resumeIfNeeded()
        if (model.guidance == null && model.location.isAuthorized) model.location.start(precise = false)
    }

    override fun onStop() {
        super.onStop()
        // Sans trajet en cours, plus de position en arrière-plan.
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
    data class Detail(val journey: Journey) : Screen()
}

@Composable
fun LigneApp(model: AppModel) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var tab by rememberSaveable { mutableStateOf(Tab.trajet) }
    var screen by remember { mutableStateOf<Screen>(Screen.Home) }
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
        if (!model.location.isAuthorized) {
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
            screen = Screen.Detail(it)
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
        screen is Screen.Detail -> Usage.Screen.route
        screen == Screen.Results -> Usage.Screen.results
        else -> Usage.Screen.home
    })
    MonitorConnectivity(model, tab == Tab.trajet && screen == Screen.Results)
    val session = model.guidance
    Box(Modifier.fillMaxSize().background(Palette.background)) {
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when (tab) {
                    Tab.trajet -> AnimatedContent(
                        screen,
                        transitionSpec = {
                            val forward = targetState !is Screen.Home && (initialState is Screen.Home || targetState is Screen.Detail)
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
                                onDetail = { screen = Screen.Detail(it) },
                                onStartGuidance = ::startGuidance,
                            )
                            is Screen.Detail -> JourneyDetailScreen(
                                model, current.journey,
                                onBack = { screen = Screen.Results },
                                onStartGuidance = ::startGuidance,
                            )
                        }
                    }
                    Tab.carte -> MapScreen(model)
                    Tab.trajets -> HistoryScreen(model, onRepeat = { name -> model.searchTo(name) })
                    Tab.trafic -> TrafficScreen(model)
                    Tab.reglages -> SettingsScreen(model)
                }
                ToastHost(Modifier.align(Alignment.BottomCenter))
            }
            if (session != null && !model.isGuidanceExpanded) GuidanceBar(model, session)
            TabBar(tab) { selected ->
                if (selected == tab && tab == Tab.trajet) screen = Screen.Home
                tab = selected
            }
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
    }
}

@Composable
private fun TabBar(selected: Tab, onSelect: (Tab) -> Unit) {
    Column(Modifier.fillMaxWidth().background(Palette.surface)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Palette.divider))
        Row(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(top = 6.dp, bottom = 4.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
        ) {
            for (tab in Tab.entries) {
                val on = tab == selected
                Column(
                    Modifier
                        .weight(1f)
                        .pressable(0.9f, haptic = true) { onSelect(tab) }
                        .padding(vertical = 4.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Icon(
                        painterResource(if (on) tab.iconOn else tab.icon), t(tab.key),
                        tint = if (on) Palette.live else Palette.faint, modifier = Modifier.size(24.dp),
                    )
                    Spacer(Modifier.height(3.dp))
                    Text(t(tab.key), color = if (on) Palette.live else Palette.faint, fontSize = 10.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
        }
    }
}
