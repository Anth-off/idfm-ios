package com.anthoff.ligne.account

import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.ui.*
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

@Composable
fun ProfileScreen(model: AppModel) {
    val account = model.account
    val window = LocalActivity.current?.window
    DisposableEffect(account) {
        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose {
            window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            account.cancelPair()
        }
    }
    fun close() { model.showProfile = false }
    BackHandler { close() }
    Surface(Modifier.fillMaxSize(), color = Palette.background) {
        Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            PageTitle(t("Profil"), ::close)
            Row(Modifier.fillMaxWidth().background(Palette.surface, androidx.compose.foundation.shape.RoundedCornerShape(22.dp))
                .padding(18.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                val initials = account.name.orEmpty().split(' ').filter { it.isNotBlank() }.take(2)
                    .joinToString("") { it.take(1) }.uppercase(Texts.locale)
                Box(Modifier.size(60.dp).background(Brush.linearGradient(listOf(Palette.position, Palette.violet)), CircleShape),
                    contentAlignment = Alignment.Center) {
                    if (initials.isEmpty()) Icon(Icons.Rounded.Person, null, tint = Color.White, modifier = Modifier.size(31.dp))
                    else Text(initials, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 22.sp)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(account.name ?: t(if (account.connected) "Mon compte" else "Retrouver mon compte"),
                        color = Palette.text, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                    Text(t(if (account.connected) "Lieux, favoris, trajets et habitudes sauvegardés" else "Jumeler avec un iPhone"),
                        fontSize = 13.sp, color = Palette.muted)
                }
            }
            if (!account.connected) {
                Text(t("Sur l’iPhone connecté, ouvrez Profil puis Jumeler un Android. Saisissez les huit chiffres et comparez les deux écrans."),
                    color = Palette.textSecondary)
                val pair = account.pairing
                if (pair == null) {
                    PrimaryButton(t("Afficher mon code"), icon = Icons.Rounded.Phonelink,
                        enabled = !account.busy && !model.isDemo && model.guidance == null) { account.pair() }
                    if (model.isDemo) Text(t("Le jumelage nécessite les services en ligne."), color = Palette.muted)
                    if (model.guidance != null) Text(t("Terminez le guidage avant de changer de compte."), color = Palette.muted)
                } else {
                    Card(Modifier.fillMaxWidth()) {
                        Eyebrow(t("À saisir sur l’iPhone"))
                        Text(pair.code.chunked(4).joinToString(" "), fontSize = 34.sp, color = Palette.text, fontFamily = FontFamily.Monospace)
                        Spacer(Modifier.height(18.dp))
                        Eyebrow(t("Chiffres à comparer"))
                        Text(pair.checkCode, fontSize = 27.sp, color = Palette.live, fontFamily = FontFamily.Monospace)
                        Text(t("Expire dans %@ s", account.remaining.toString()), color = Palette.muted)
                    }
                    Text(t("Gardez cet écran ouvert. Ne communiquez ces codes à personne."), color = Palette.warning)
                    ChipButton(t("Annuler")) { account.cancelPair() }
                }
                Text(t("Vos favoris et trajets locaux restent dans le profil invité. La connexion ouvre les données de l’iPhone dans un profil séparé."),
                    color = Palette.muted)
            } else {
                Text(t("Vos lieux, favoris, trajets et validations Navigo sont synchronisés avec l’iPhone."),
                    color = Palette.textSecondary)
                PrimaryButton(t("Synchroniser maintenant"), icon = Icons.Rounded.Sync, enabled = !account.busy) { account.refresh() }
            }
            if (account.busy && account.pairing == null) Spinner()
            account.message?.let { Text(t(it), color = Palette.textSecondary) }
            account.status?.let { status ->
                Eyebrow(t("Mon code de compte"))
                androidx.compose.foundation.text.selection.SelectionContainer {
                    Text(status.code.chunked(4).joinToString(" "), color = Palette.live, fontFamily = FontFamily.Monospace, fontSize = 20.sp)
                }
                if (status.owner) Gifts(account, status)
            }
            if (account.connected) {
                ChipButton(t("Se déconnecter"), isOn = false) { if (!account.busy) account.logout() }
                if (model.guidance != null) Text(t("Terminez le guidage avant de changer de compte."), color = Palette.muted)
                AccountDetails(model)
            }
        }
    }
}

@Composable
private fun Gifts(account: AndroidAccount, status: PassStatus) {
    var code by remember { mutableStateOf("") }
    var duration by remember { mutableIntStateOf(30) }
    var decision by remember { mutableStateOf<Pair<String, Int?>?>(null) }
    Eyebrow(t("Propriétaire · Offrir le Pass"))
    OutlinedTextField(code, { text -> code = text.uppercase().filter { it in "0123456789ABCDEF" }.take(16) },
        label = { Text(t("Code du compte destinataire")) }, modifier = Modifier.fillMaxWidth(), singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii))
    listOf(listOf(7, 30, 90), listOf(365, 0)).forEach { choices ->
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            choices.forEach { days ->
                ChipButton(if (days == 0) t("À vie") else "$days " + t("jours"), isOn = duration == days) { duration = days }
            }
        }
    }
    PrimaryButton(t("Offrir le Pass"), enabled = code.length == 16 && code != status.code && !account.busy) {
        decision = code to duration
    }
    status.gifts.forEach { gift ->
        Card(Modifier.fillMaxWidth()) {
            Text(gift.code.chunked(4).joinToString(" "), color = Palette.text, fontWeight = FontWeight.Bold)
            Text(gift.expiresAt?.let {
                Instant.ofEpochSecond(it.toLong()).atZone(ZoneId.of("Europe/Paris")).format(DateTimeFormatter.ofPattern("dd/MM/yyyy"))
            } ?: t("À vie"), color = Palette.muted)
            TextButton(onClick = { decision = gift.code to null }, enabled = !account.busy) { Text(t("Révoquer"), color = Palette.blocked) }
        }
    }
    decision?.let { (target, days) ->
        val title = if (days == null) t("Révoquer l’accès") else t("Offrir le Pass")
        AlertDialog(onDismissRequest = { decision = null }, title = { Text(title) },
            text = { Text(target.chunked(4).joinToString(" ") + when (days) {
                null -> ""
                0 -> " · " + t("À vie")
                else -> " · $days " + t("jours")
            }) }, confirmButton = {
                TextButton(onClick = { decision = null; account.gift(target, days) }) { Text(t("Confirmer")) }
            }, dismissButton = { TextButton(onClick = { decision = null }) { Text(t("Annuler")) } })
    }
}
