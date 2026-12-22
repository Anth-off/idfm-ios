package com.anthoff.ligne.home

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.AlertDialog
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import kotlinx.coroutines.launch

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.provider.CalendarContract.Instances
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import com.anthoff.ligne.guidance.Reminders
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

private data class Meeting(val location: String, val date: Date)

private suspend fun nextMeeting(context: Context): Meeting? = withContext(Dispatchers.IO) {
    if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) return@withContext null
    val now = Date.now()
    val uri = Instances.CONTENT_URI.buildUpon()
    ContentUris.appendId(uri, (now + 1200).epochMillis)
    ContentUris.appendId(uri, (now + 36000).epochMillis)
    runCatching {
        context.contentResolver.query(uri.build(), arrayOf(Instances.EVENT_LOCATION, Instances.BEGIN),
            "${Instances.ALL_DAY} = 0 AND ${Instances.BEGIN} >= ? AND ${Instances.VISIBLE} = 1",
            arrayOf((now + 1200).epochMillis.toString()), Instances.BEGIN + " ASC")?.use { cursor ->
            while (cursor.moveToNext()) {
                val name = cursor.getString(0)?.trim()?.takeIf { it.isNotBlank() && !it.contains("://") } ?: continue
                return@use Meeting(name.take(160), Date.ofMillis(cursor.getLong(1)))
            }
            null
        }
    }.getOrNull()
}

@Composable
fun TravelCards(model: AppModel, open: (Journey) -> Unit) {
    val context = LocalContext.current
    var meeting by remember { mutableStateOf<Meeting?>(null) }
    var resumed by remember { mutableIntStateOf(0) }
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) { resumed++; onPauseOrDispose { } }
    val now = remember(resumed) { Date.now() }
    val from = model.resolvedOrigin
    val home = model.home
    val night = now.instant.atZone(PARIS).hour.let { it >= 20 || it < 3 }
    LaunchedEffect(resumed, model.calendarEnabled) {
        meeting = if (model.calendarEnabled && !model.isDemo) nextMeeting(context) else null
    }
    fun schedule(alerts: List<PlannedAlert>) {
        alerts.forEach { Reminders.schedule(context, it) }
        Toasts.show(if (alerts.isEmpty()) t("Départ trop proche pour un rappel.") else t("Rappel à %@", alerts.joinToString(" · ") { LigneFormat.time(it.date) }))
    }
    var pending by remember { mutableStateOf<List<PlannedAlert>>(emptyList()) }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (allowed) schedule(pending) else Toasts.show(t("Autorisez les notifications de Mon Réseau IDF dans les réglages du téléphone."))
        pending = emptyList()
    }
    fun remind(alerts: List<PlannedAlert>) {
        if (Reminders.canNotify(context)) schedule(alerts)
        else if (Build.VERSION.SDK_INT >= 33) {
            pending = alerts
            request.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else Toasts.show(t("Autorisez les notifications de Mon Réseau IDF dans les réglages du téléphone."))
    }
    com.anthoff.ligne.account.AccountAlerts(model)
    if (from != null && !model.isDemo) {
        meeting?.let { event ->
            Upcoming(model, from, null, event, open, ::remind)
        }
        if (home != null && night && (from.coordinate?.let { home.coordinate?.distance(it) } ?: 999.0) > 400) {
            Upcoming(model, from, home, null, open, ::remind)
        }
    }
}

@Composable
private fun Upcoming(model: AppModel, from: Place, home: Place?, meeting: Meeting?, open: (Journey) -> Unit,
                     remind: (List<PlannedAlert>) -> Unit) {
    var journey by remember(home, meeting) { mutableStateOf<Journey?>(null) }
    var failed by remember(home, meeting) { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    var reminders by remember { mutableStateOf(model.store.bool("retour.rappels")) }
    LaunchedEffect(home, meeting, from.name, attempt, model.wheelchair) {
        failed = false
        val now = Date.now()
        val found = runCatching {
            val to = home ?: meeting?.let {
                AndroidPlaces.search(model.app, it.location, from.coordinate).firstOrNull()
                    ?: model.service.places(it.location, from.coordinate).firstOrNull()
            } ?: return@runCatching null
            val limit = meeting?.date ?: LastDeparture.nightLimit(now)
            val routes = model.service.journeys(JourneyRequest(from, to, limit, JourneyRequest.TimeMode.arrival, model.wheelchair))
            LastDeparture.latest(routes.filter { it.arrival <= limit && it.transitLegs.isNotEmpty() }, now)?.naming(from, to)
        }.getOrNull()
        kotlinx.coroutines.currentCoroutineContext().ensureActive()
        journey = found
        failed = found == null
        if (home != null && found != null && reminders && Reminders.canNotify(model.app)) {
            Reminders.cancelLastTrain(model.app)
            LastDeparture.reminders(found, now).forEach { Reminders.schedule(model.app, it) }
        }
    }
    Card(Modifier.fillMaxWidth()) {
        Eyebrow(if (meeting != null) t("Prochain rendez-vous") + " · " + LigneFormat.time(meeting.date) else t("Dernier départ pour rentrer"))
        Text(meeting?.location ?: home?.name.orEmpty(), color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold)
        val route = journey
        if (route != null) {
            Text(LigneFormat.time(route.departure) + " → " + LigneFormat.time(route.arrival), color = Palette.live, style = Fonts.display(27.sp))
            LegChain(route)
            ScrollingChips {
                ChipButton(t("Voir le trajet")) { open(route) }
                ChipButton(t(if (meeting == null && reminders) "Annuler les rappels" else "Me rappeler"), isOn = false) {
                    if (meeting != null) {
                        val alarm = PlannedAlert("rdv-" + meeting.date.epochMillis, route.departure - 300,
                            t("Partez dans 5 min"), t("Rendez-vous") + " · " + LigneFormat.time(meeting.date))
                        remind(listOf(alarm).filter { it.date > Date.now() + 30 })
                    } else {
                        Reminders.cancelLastTrain(model.app)
                        reminders = !reminders
                        model.store.setBool("retour.rappels", reminders)
                        if (reminders) remind(LastDeparture.reminders(route, Date.now()))
                    }
                }
            }
        } else if (failed) {
            SmallText(t("Aucun départ disponible pour cette heure."))
            ChipButton(t("Réessayer"), isOn = false) { attempt++ }
        } else Spinner()
    }
}

/** Cache public des stations. Le tri par distance est local, sans envoi du lieu à Vélib'. */
private object BikeStations {
    private const val BASE = "https://velib-metropole-opendata.smovengo.cloud/opendata/Velib_Metropole"
    private val lock = Mutex()
    private var info: String? = null
    private var loaded = Date.distantPast
    private var checked = Date.distantPast
    private var stations: List<Velib.Station> = emptyList()
    private suspend fun file(name: String): String {
        val (status, body) = Net.send(checkNotNull(Net.url(BASE, name)), "GET")
        check(status == 200)
        return body
    }

    suspend fun near(point: Coordinate) = withContext(Dispatchers.IO) {
        lock.withLock {
            val now = Date.now()
            if (info == null || now - loaded > 86400) {
                info = file("station_information.json")
                loaded = now
            }
            if (now - checked > 60) {
                stations = Velib.stations(checkNotNull(info), file("station_status.json"))
                checked = now
            }
            Velib.nearby(stations, point)
        }
    }
}

@Composable
fun NearbyBikes(model: AppModel, point: Coordinate?) {
    if (point == null || model.isDemo) return
    var entries by remember(point) { mutableStateOf<List<Pair<Velib.Station, Double>>>(emptyList()) }
    var failure by remember { mutableStateOf(false) }
    var loaded by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(point, retry) {
        loaded = false
        failure = false
        entries = runCatching { BikeStations.near(point) }.onFailure { failure = true }.getOrDefault(emptyList())
        loaded = true
    }
    Card(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Vélib’ Métropole", fontWeight = FontWeight.Bold, color = Palette.text, modifier = Modifier.weight(1f))
            CircleButton(Icons.Rounded.Refresh, t("Actualiser"), size = 38.dp) { retry++ }
        }
        if (!loaded) Spinner()
        else if (entries.isEmpty()) SmallText(t(if (failure) "Disponibilités indisponibles." else "Aucun vélo disponible à moins de 400 m."))
        for ((station, distance) in entries) {
            Text(station.name + " · " + distance.toInt() + " m", color = Palette.text, modifier = Modifier.padding(top = 8.dp))
            SmallText(t("%@ vélos dont %@ électriques", station.bikes, station.ebikes) + " · " + t("%@ places", station.docks))
            TextButton(onClick = { model.focusMap(station.coordinate) }) { Text(t("Voir sur la carte")) }
        }
    }
}
