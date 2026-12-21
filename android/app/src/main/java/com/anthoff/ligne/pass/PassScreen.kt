package com.anthoff.ligne.pass

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.BuildConfig
import com.anthoff.ligne.core.*
import com.anthoff.ligne.data.Store
import com.anthoff.ligne.ui.*
import java.time.format.DateTimeFormatter
import java.util.Locale

val AppModel.hasPass: Boolean get() = BuildConfig.PASS_PREVIEW || account.status?.active == true

@Composable
fun PassEntry(model: AppModel) {
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp))
        .background(Brush.linearGradient(listOf(Color(0xFF184ADC), Color(0xFF17317B))))
        .clickable { model.showPass = true }.padding(18.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Icon(Icons.Rounded.ConfirmationNumber, null, tint = Color.White, modifier = Modifier.size(32.dp))
        Column(Modifier.weight(1f)) {
            Text("Pass Réseau", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 20.sp)
            Text(t("Bilans, comparaisons et style"), fontSize = 13.sp, color = Color(0xFFCEE0FF))
        }
        Icon(Icons.Rounded.ChevronRight, null, tint = Color.White)
    }
}

@Composable
fun PassScreen(model: AppModel) {
    BackHandler { model.showPass = false }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    Surface(Modifier.fillMaxSize(), color = Palette.background) {
        Column(Modifier.fillMaxSize().safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().padding(18.dp, 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Pass Réseau", color = Palette.text, style = Fonts.display(32.sp), modifier = Modifier.weight(1f))
                CircleButton(Icons.Rounded.Close, t("Fermer")) { model.showPass = false }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("Bilan", "Style", "Accès").forEachIndexed { index, text ->
                    ChipButton(t(text), isOn = tab == index) { tab = index }
                }
            }
            key(tab) {
                Column(Modifier.verticalScroll(rememberScrollState()).padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    when {
                        !model.hasPass || tab == 2 -> {
                            Card(Modifier.fillMaxWidth(), color = Color(0xFF16388A)) {
                                Icon(Icons.Rounded.ConfirmationNumber, null, tint = Color.White)
                                Spacer(Modifier.height(12.dp))
                                Text(if (BuildConfig.PASS_PREVIEW) t("Pass de test actif") else if (model.hasPass) t("Pass offert") else t("Accès au Pass"),
                                    color = Color.White, style = Fonts.display(30.sp))
                                Text(if (BuildConfig.PASS_PREVIEW) t("Tous les avantages sur cet appareil, sans achat ni renouvellement.")
                                    else t("Retrouvez votre accès offert en jumelant votre compte."),
                                    color = Color(0xFFD8E7FF), fontSize = 15.sp)
                            }
                            PrimaryButton(t("Mon profil"), icon = Icons.Rounded.Person) {
                                model.showPass = false
                                model.showProfile = true
                            }
                        }
                        tab == 0 -> Report(model)
                        else -> Style(model)
                    }
                    Spacer(Modifier.height(12.dp))
                }
            }
        }
    }
}

private fun decimal(value: Double) = String.format(Locale.FRANCE, "%.1f", value)
private fun duration(minutes: Int) = if (minutes < 60) "$minutes min" else "${minutes / 60} h " + (minutes % 60).toString().padStart(2, '0')

@Composable
private fun Report(model: AppModel) {
    var days by rememberSaveable { mutableIntStateOf(30) }
    val trips = model.account.trips
    val report = remember(trips, days) { PassReport.make(trips, Date.now(), days) }
    val current = report.current
    val previous = report.previous
    val format = DateTimeFormatter.ofPattern("d MMM", Locale.FRANCE)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(7, 30, 90).forEach { n -> ChipButton("$n " + t("jours"), isOn = n == days) { days = n } }
    }
    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(26.dp)).background(Brush.linearGradient(
        listOf(if (Palette.live == accents.first()) Color(0xFF215DFF) else
            androidx.compose.ui.graphics.lerp(Palette.live, Color(0xFF071451), 0.47f), Color(0xFF193DB4), Color(0xFF112772))))) {
        Canvas(Modifier.matchParentSize()) {
            val y = size.height - 66.dp.toPx()
            drawCircle(Color.White.copy(alpha = 0.06f), size.width * 0.54f, Offset(size.width, 0f))
            drawCircle(Color.White.copy(alpha = 0.05f), size.width * 0.37f, Offset(size.width, 0f))
            for (i in 1 until 29) drawCircle(Color.White.copy(alpha = 0.44f), 1.1.dp.toPx(), Offset(size.width * i / 29f, y))
            for (x in listOf(0f, size.width)) drawCircle(Palette.background, 9.dp.toPx(), Offset(x, y))
        }
        Column(Modifier.padding(horizontal = 22.dp).padding(top = 20.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(report.firstDay.format(format) + " – " + report.firstDay.plusDays(days - 1L).format(format),
                    color = Color.White, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Icon(Icons.Rounded.ConfirmationNumber, null, tint = Color.White)
            }
            Text("${current.count} " + t(if (current.count == 1) "trajet" else "trajets"), style = Fonts.display(46.sp), color = Color.White)
            Row(Modifier.height(86.dp).fillMaxWidth().padding(vertical = 13.dp), horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.Bottom) {
                val max = (report.bars.maxOrNull() ?: 0).coerceAtLeast(1)
                report.bars.forEach { n ->
                    Box(Modifier.weight(1f).fillMaxHeight((n.toFloat() / max).coerceAtLeast(0.06f))
                        .background(if (n == 0) Color(0x777FB4FF) else Color(0xFFBAEDFF), RoundedCornerShape(5.dp)))
                }
            }
            Row(Modifier.height(66.dp).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween) {
                Text(duration(current.minutes), color = Color.White, fontWeight = FontWeight.Bold)
                Text(decimal(current.carbon.kilometers) + " km", color = Color.White, fontWeight = FontWeight.Bold)
            }
        }
    }
    if (current.count == 0) Text(t("Vos prochains trajets guidés apparaîtront ici. Vous pouvez aussi jumeler votre iPhone pour retrouver votre historique."),
        color = Palette.textSecondary)
    Eyebrow(t("Par rapport aux %@ jours précédents", days.toString()))
    Card(Modifier.fillMaxWidth()) {
        val rows = listOf(
            Triple("Trajets", current.count.toString(), previous.count.toString()),
            Triple("Jours actifs", current.activeDays.toString(), previous.activeDays.toString()),
            Triple("Avec correspondance", current.connections.toString(), previous.connections.toString()),
            Triple("Temps de trajet", duration(current.minutes), duration(previous.minutes)),
            Triple("Distance", decimal(current.carbon.kilometers) + " km", decimal(previous.carbon.kilometers) + " km"),
            Triple("Arrêts parcourus", current.stops.toString(), previous.stops.toString()),
            Triple("CO₂ évité", decimal(current.carbon.avoided) + " kg", decimal(previous.carbon.avoided) + " kg"),
            Triple("À l’heure", current.onTime?.let { "$it %" } ?: "—", previous.onTime?.let { "$it %" } ?: "—"),
        )
        Row(Modifier.fillMaxWidth()) {
            Spacer(Modifier.weight(1.3f))
            Text(t("Avant"), color = Palette.muted, fontSize = 12.sp, modifier = Modifier.weight(1f))
            Text(t("Actuel"), color = Palette.live, fontSize = 12.sp, modifier = Modifier.weight(1f))
        }
        rows.forEach { (label, a, b) ->
            Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(t(label), color = Palette.text, fontSize = 14.sp, modifier = Modifier.weight(1.3f))
                Text(b, color = Palette.muted, fontSize = 14.sp, modifier = Modifier.weight(1f))
                Text(a, color = Palette.text, fontWeight = FontWeight.Bold, fontSize = 14.sp, modifier = Modifier.weight(1f))
            }
        }
        Text(t("Ponctualité calculée sur les arrivées mesurées avec au plus 5 min de retard."), color = Palette.muted, fontSize = 12.sp)
    }
    if (current.lines.isNotEmpty()) {
        Eyebrow(t("Vos lignes"))
        Card(Modifier.fillMaxWidth()) {
            current.lines.take(6).forEach {
                Row(Modifier.fillMaxWidth().padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(it.first())
                    Text(it.first().displayName, modifier = Modifier.weight(1f), color = Palette.text)
                    Text("× ${it.size}", color = Palette.live, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
    current.longest?.let {
        Eyebrow(t("Le plus long trajet"))
        Text(it.origin + " → " + it.destination + " · " + duration(((it.end - it.start) / 60).toInt().coerceAtLeast(0)), color = Palette.text)
    }
}

@Composable
private fun Style(model: AppModel) {
    val context = LocalContext.current
    var chosen by remember { mutableStateOf(context.currentIcon()) }
    var failed by remember { mutableStateOf(false) }
    fun select(icon: Launcher) {
        failed = runCatching { context.chooseIcon(icon); chosen = icon }.isFailure
    }
    Eyebrow(t("Couleur de l’application"))
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        accents.forEachIndexed { index, color ->
            val names = listOf("Menthe", "Bleu", "Violet", "Corail", "Soleil", "Rose")
            Box(Modifier.size(42.dp).clip(CircleShape).background(color).clickable {
                Palette.live = color
                Store(context).setString("pass.couleur", index.toString())
            }.semantics { contentDescription = names[index] }, contentAlignment = Alignment.Center) {
                if (Palette.live == color) Icon(Icons.Rounded.Check, null, tint = Palette.background)
            }
        }
    }
    ChipButton(t("Français fun"), isOn = L10n.isFun, icon = Icons.Rounded.Celebration) {
        Texts.choose(context, if (L10n.isFun) "fr" else L10n.funIdentifier)
        model.voice.refresh()
        com.anthoff.ligne.guidance.GuidanceNotifications.createChannels(context)
    }
    Eyebrow(t("Icône de l’application"))
    Text(t("Touchez une icône pour l’appliquer sur l’écran d’accueil."), color = Palette.textSecondary)
    if (failed) Text(t("Ce lanceur n’a pas accepté le changement."), color = Palette.warning)
    launchers.drop(1).chunked(6).forEachIndexed { index, group ->
        Text(t(families[index]), color = Palette.text, fontWeight = FontWeight.Bold)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            group.forEachIndexed { tint, icon ->
                val shape = RoundedCornerShape(14.dp)
                Image(painterResource(icon.image), t(families[index]) + " · " + t(colorNames[tint]),
                    Modifier.weight(1f).aspectRatio(1f).border(if (chosen == icon) 3.dp else 0.dp,
                        if (chosen == icon) Palette.live else Color.Transparent, shape).padding(3.dp)
                        .clip(RoundedCornerShape(11.dp)).clickable { select(icon) })
            }
        }
    }
    ChipButton(t("Rétablir l’icône d’origine"), isOn = chosen == launchers.first()) { select(launchers.first()) }
}
