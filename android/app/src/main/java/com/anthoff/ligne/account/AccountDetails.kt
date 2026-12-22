package com.anthoff.ligne.account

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

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import kotlinx.serialization.json.*

@Composable
internal fun AccountDetails(model: AppModel) {
    val account = model.account
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) {
        if (it != null) account.export(it)
    }
    var confirm by remember { mutableStateOf(false) }
    account.synced?.let { SmallText(t("Dernière synchronisation") + " · " + LigneFormat.time(it)) }
    account.habits?.let { json ->
        fun JsonObject.value(key: String) = (get(key) as? JsonPrimitive)?.contentOrNull.orEmpty()
        fun list(key: String) = (json[key] as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
        Card(Modifier.fillMaxWidth()) {
            Eyebrow(t("Mes habitudes"))
            Text(json.value("tripCount") + " " + t("trajets") + " · " + json.value("validationCount") + " validations",
                fontSize = 17.sp, color = Palette.text, fontWeight = FontWeight.Bold)
            list("routes").take(5).forEach { route ->
                Spacer(Modifier.height(10.dp))
                Text(route.value("origin") + " → " + route.value("destination"), color = Palette.text)
                SmallText(listOf(route.value("count") + " ×", route.value("usualDeparture"),
                    route.value("averageMinutes").takeIf { it.isNotBlank() }?.plus(" min").orEmpty())
                    .filter(String::isNotBlank).joinToString(" · "))
            }
            ScrollingChips {
                list("lines").take(8).forEach { row ->
                    val line = row["line"] as? JsonObject ?: return@forEach
                    SmallText(line.value("code") + " × " + row.value("count"))
                }
            }
            val months = list("months").takeLast(6)
            val max = months.maxOfOrNull { it.value("trips").toIntOrNull() ?: 0 }?.coerceAtLeast(1) ?: 1
            months.forEach { month ->
                val n = month.value("trips").toIntOrNull() ?: 0
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SmallText(month.value("month"))
                    Box(Modifier.weight(1f).height(7.dp).clip(RoundedCornerShape(8.dp)).background(Palette.track)) {
                        Box(Modifier.fillMaxHeight().fillMaxWidth(n.toFloat() / max).background(Palette.live))
                    }
                    SmallText(n.toString())
                }
            }
            val stations = list("stations").take(4)
            if (stations.isNotEmpty()) SmallText(stations.joinToString(" · ") { it.value("name") + " × " + it.value("count") })
        }
    }
    ChipButton(t("Exporter mes données"), icon = Icons.Rounded.Download, isOn = false) {
        if (!account.busy) export.launch("mon-reseau-idf.json")
    }
    TextButton(onClick = { confirm = true }, enabled = !account.busy && model.guidance == null) {
        Text(t("Supprimer mon compte"), color = Palette.warning)
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text(t("Supprimer mon compte ?")) },
        text = { Text(t("Cette action définitive supprime le compte partagé, son historique et ses enregistrements sur le serveur pour tous tes appareils. Pour retirer seulement ce téléphone, déconnecte-toi.")) },
        dismissButton = { TextButton({ confirm = false }) { Text(t("Annuler")) } },
        confirmButton = { TextButton({ confirm = false; account.deleteAccount() }) { Text(t("Supprimer définitivement"), color = Palette.warning) } })
}

@Composable
fun AccountAlerts(model: AppModel) {
    val account = model.account
    if (account.alerts.isEmpty()) return
    Card(Modifier.fillMaxWidth()) {
        Eyebrow(t("Mes alertes"))
        account.alerts.take(5).forEach {
            Text(it.title, color = Palette.text, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 8.dp))
            SmallText(it.body)
        }
        ChipButton(t("Tout marquer comme lu"), isOn = false) { account.markSeen() }
    }
}
