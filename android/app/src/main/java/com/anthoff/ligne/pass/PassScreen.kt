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
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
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
import androidx.compose.ui.semantics.selected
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

@Composable
private fun Style(model: AppModel) {
    val context = LocalContext.current
    var chosen by remember { mutableStateOf(context.currentIcon()) }
    var failed by remember { mutableStateOf(false) }
    fun select(icon: Launcher) {
        failed = runCatching { context.chooseIcon(icon); chosen = icon }.isFailure
    }
    Card(Modifier.fillMaxWidth()) {
        SectionTitle(t("Couleur des onglets et du Pass"))
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            // Le bleu est proposé en premier, sans déplacer les indices enregistrés sur le téléphone.
            listOf(1, 0, 2, 3, 4, 5).forEachIndexed { order, index ->
                val color = accents[index]
                val label = t(colorNames[order])
                val active = Palette.accent == color
                Box(Modifier.weight(1f).height(44.dp).clip(CircleShape).clickable {
                    Palette.accent = color
                    Store(context).setString("pass.couleur", index.toString())
                }.semantics { contentDescription = label; selected = active }, contentAlignment = Alignment.Center) {
                    Box(Modifier.size(34.dp).background(color, CircleShape))
                    if (active) Icon(Icons.Rounded.Check, null, tint = Palette.background)
                }
            }
        }
    }
    Card(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Rounded.SentimentSatisfied, null, tint = Palette.text)
            val title = t("Français fun")
            SectionTitle(title, Modifier.weight(1f))
            Switch(L10n.isFun, { enable ->
                Texts.choose(context, if (enable) L10n.funIdentifier else "fr")
                model.voice.refresh()
                com.anthoff.ligne.guidance.GuidanceNotifications.createChannels(context)
            }, colors = SwitchDefaults.colors(checkedTrackColor = passInk, checkedThumbColor = Color.White,
                uncheckedTrackColor = Palette.chip, uncheckedThumbColor = Color.White, uncheckedBorderColor = Palette.stroke),
                modifier = Modifier.semantics { contentDescription = title })
        }
        SmallText(t("Tutoiement, vannes et annonces vocales qui chambrent."))
    }
    Card(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Icon(Icons.Rounded.Apps, null, tint = Palette.text)
            SectionTitle(t("Icône de l’app"))
        }
        fun label(family: Int, tint: Int) = t(families[family]) + " · " + t(colorNames[tint])
        val selectedIndex = launchers.indexOf(chosen) - 1
        val colors = colorNames.size
        SmallText(if (selectedIndex < 0) t("Icône d’origine") else label(selectedIndex / colors, selectedIndex % colors),
            Modifier.padding(vertical = 10.dp))
        if (failed) Text(t("Ce lanceur n’a pas accepté le changement."), color = Palette.warning)
        // Sur l’iPhone, une rangée réunit les cinq motifs d’une même couleur.
        repeat(colors) { tint ->
            Row(Modifier.fillMaxWidth().padding(bottom = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                repeat(families.size) { family ->
                    val icon = launchers[1 + family * colors + tint]
                    val active = chosen == icon
                    Box(Modifier.weight(1f).aspectRatio(1f).semantics { selected = active }) {
                        Image(painterResource(icon.image), label(family, tint), Modifier.matchParentSize()
                            .clip(RoundedCornerShape(13.dp)).clickable { select(icon) })
                        if (active) Icon(Icons.Rounded.CheckCircle, null, tint = Color(0xFF0739AA),
                            modifier = Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp).size(20.dp)
                                .background(Color.White, CircleShape))
                    }
                }
            }
        }
        if (selectedIndex >= 0) ChipButton(t("Revenir à l’icône d’origine")) { select(launchers.first()) }
    }
}
