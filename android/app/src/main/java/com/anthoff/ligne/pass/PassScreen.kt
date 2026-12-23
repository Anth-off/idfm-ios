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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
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
    NavigationRow("Pass Réseau", t(if (model.hasPass) "Mes bilans et mes couleurs" else "Bilans, comparaisons et style"),
        Icons.Rounded.ConfirmationNumber, passInk, angled = true) { model.showPass = true }
}

@Composable
fun PassScreen(model: AppModel) {
    BackHandler { model.showPass = false }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    val navy = Color(0xFF0B2053)
    Surface(Modifier.fillMaxSize(), color = navy) {
        Column(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(navy, Color(0xFF091328), Palette.background)))
            .safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().background(navy).padding(18.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) {
                CircleButton(Icons.Rounded.Close, t("Fermer"), background = Color.White.copy(alpha = 0.10f)) { model.showPass = false }
                if (BuildConfig.PASS_PREVIEW) Text(t("Pass de test actif"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    color = Palette.warningText, modifier = Modifier.weight(1f), textAlign = TextAlign.End)
            }
            key(tab) {
                Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    PassTicket()
                    if (model.hasPass) {
                        val icons = listOf(Icons.Rounded.BarChart, Icons.Rounded.Palette, Icons.Rounded.Person)
                        SegmentedChoice(listOf("Bilan", "Style", "Accès").mapIndexed { i, label -> i to t(label) }, tab,
                            icons = icons, highlight = passInk) { tab = it }
                    }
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
    val format = DateTimeFormatter.ofPattern("d MMM", Texts.locale)
    Text(t("Bilan de mes trajets"), fontSize = 22.sp, fontWeight = FontWeight.Bold, color = Palette.text)
    SegmentedChoice(listOf(7, 30, 90).map { it to ("$it " + t("jours")) }, days, pill = true) { days = it }
    Card(Modifier.fillMaxWidth(), radius = 20.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(current.count.toString(), style = Fonts.display(36.sp), color = Palette.accent)
            Text(t(if (current.count == 1) "trajet" else "Trajets"), color = Palette.text, fontSize = 17.sp,
                fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            val delta = current.count - previous.count
            Text((if (delta > 0) "+" else "") + delta, color = Palette.accent, fontWeight = FontWeight.Bold,
                modifier = Modifier.background(Palette.accent.copy(alpha = 0.12f), CircleShape).padding(12.dp, 6.dp))
        }
        SmallText(t("Écart avec la période précédente"))
        Spacer(Modifier.height(18.dp))
        SectionTitle(report.firstDay.format(format) + " – " + report.firstDay.plusDays(days - 1L).format(format))
        Row(Modifier.height(92.dp).fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.Bottom) {
            val max = (report.bars.maxOrNull() ?: 0).coerceAtLeast(1)
            report.bars.forEach { n ->
                Box(Modifier.weight(1f).fillMaxHeight((n.toFloat() / max).coerceAtLeast(0.06f))
                    .background(if (n == 0) Palette.track else Palette.accent, RoundedCornerShape(5.dp)))
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(duration(current.minutes), color = Palette.text, fontWeight = FontWeight.Bold)
            Text(decimal(current.carbon.kilometers) + " km", color = Palette.text, fontWeight = FontWeight.Bold)
        }
    }
    if (current.count == 0) Text(t("Vos prochains trajets guidés apparaîtront ici. Vous pouvez aussi jumeler votre iPhone pour retrouver votre historique."),
        color = Palette.textSecondary)
    SectionTitle(t("Comparaison de deux périodes"))
    SmallText(t("Par rapport aux %@ jours précédents", days.toString()))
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
            Text(t("Actuel"), color = Palette.accent, fontSize = 12.sp, modifier = Modifier.weight(1f))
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
        SectionTitle(t("Mes lignes les plus prises"))
        Card(Modifier.fillMaxWidth()) {
            current.lines.take(6).forEach {
                Row(Modifier.fillMaxWidth().padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LineBadge(it.first())
                    Text(it.first().displayName, modifier = Modifier.weight(1f), color = Palette.text)
                    Text("× ${it.size}", color = Palette.accent, fontWeight = FontWeight.Bold)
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
    SectionTitle(t("Couleur de l’application"))
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        accents.forEachIndexed { index, color ->
            val names = listOf("Menthe", "Bleu", "Violet", "Corail", "Soleil", "Rose")
            Box(Modifier.size(40.dp).clip(CircleShape).background(color).clickable {
                Palette.accent = color
                Store(context).setString("pass.couleur", index.toString())
            }.semantics { contentDescription = names[index] }, contentAlignment = Alignment.Center) {
                if (Palette.accent == color) Icon(Icons.Rounded.Check, null, tint = Palette.background)
            }
        }
    }
    ChipButton(t("Français fun"), isOn = L10n.isFun, icon = Icons.Rounded.Celebration) {
        Texts.choose(context, if (L10n.isFun) "fr" else L10n.funIdentifier)
        model.voice.refresh()
        com.anthoff.ligne.guidance.GuidanceNotifications.createChannels(context)
    }
    SectionTitle(t("Icône de l’application"))
    Text(t("Touchez une icône pour l’appliquer sur l’écran d’accueil."), color = Palette.textSecondary)
    if (failed) Text(t("Ce lanceur n’a pas accepté le changement."), color = Palette.warning)
    launchers.drop(1).chunked(6).forEachIndexed { index, group ->
        Text(t(families[index]), color = Palette.text, fontWeight = FontWeight.Bold)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            group.forEachIndexed { tint, icon ->
                val shape = RoundedCornerShape(14.dp)
                Image(painterResource(icon.image), t(families[index]) + " · " + t(colorNames[tint]),
                    Modifier.weight(1f).aspectRatio(1f).border(if (chosen == icon) 3.dp else 0.dp,
                        if (chosen == icon) Color.White else Color.Transparent, shape).padding(3.dp)
                        .clip(RoundedCornerShape(11.dp)).clickable { select(icon) })
            }
        }
    }
    ChipButton(t("Rétablir l’icône d’origine"), isOn = chosen == launchers.first()) { select(launchers.first()) }
}
