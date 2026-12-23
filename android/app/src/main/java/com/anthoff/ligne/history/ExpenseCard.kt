package com.anthoff.ligne.history

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*

@Composable
internal fun ExpenseCard(model: AppModel, summary: MonthlyExpenses, edit: () -> Unit) {
    val pass = model.preferences.pass
    val perTrip = summary.costPerTrip?.takeIf { pass.isFlatRate }
    Card(Modifier.fillMaxWidth().padding(16.dp, 6.dp).pressable(onClick = edit), padding = 18.dp) {
        Text(if (summary.trips == 0) t("Aucun trajet") else euros(perTrip ?: summary.spent),
            style = Fonts.display(if (summary.trips == 0) 34.sp else 44.sp))
        Spacer(Modifier.height(6.dp))
        val fares = "${summary.trips} " + t(if (summary.trips == 1) "trajet" else "trajets")
        val prefix = if (perTrip == null) pass.title else "/ " + t("trajet") + " · " + pass.title + " " + euros(summary.spent)
        SmallText(if (summary.trips == 0) pass.title else "$prefix · $fares")
        if (summary.trips > 0) {
            Spacer(Modifier.height(6.dp))
            Text("${summary.railTrips} " + t("en train ou métro") + " · ${summary.busTrips} " + t("en bus ou tram"),
                color = Palette.muted, fontSize = 13.sp)
        }
    }
}

@Composable
internal fun TicketOptions(model: AppModel, validate: () -> Unit, close: () -> Unit) {
    val prefs = model.preferences
    DetailPage(t("Mon titre de transport"), close) {
        SettingsGroup {
            TransportPass.entries.forEachIndexed { index, choice ->
                if (index > 0) Divider(Modifier.padding(start = 16.dp))
                SettingRow(choice.title, onClick = { prefs.set("pass", choice.name) }) {
                    if (choice == prefs.pass) androidx.compose.material3.Icon(
                        androidx.compose.material.icons.Icons.Rounded.Check, null, tint = Palette.live)
                }
            }
        }
        SettingsGroup { SettingRow(t("Tarif réduit")) { Switch(prefs.reduced, { prefs.set("reduced", it) }) } }
        PrimaryButton(t("Validation Navigo"), onClick = validate)
        SmallText(t("Estimation selon les trajets enregistrés et le titre sélectionné."))
    }
}

@Composable
internal fun FareComparison(pass: TransportPass, summary: MonthlyExpenses) {
    Column(Modifier.padding(top = 12.dp)) {
        GroupTitle(t("Avec un autre titre"))
        Card(Modifier.fillMaxWidth(), padding = 18.dp) {
            TransportPass.entries.forEach { choice ->
                Row(Modifier.fillMaxWidth().padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val weight = if (pass == choice) FontWeight.Bold else FontWeight.Normal
                    Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                        Text(choice.title, modifier = Modifier.weight(1f, fill = false), color = Palette.text,
                            fontSize = 15.sp, fontWeight = weight)
                        if (choice == summary.cheapest) {
                            Text(t("le moins cher"), color = Palette.background, fontWeight = FontWeight.Bold, fontSize = 10.sp,
                                modifier = Modifier.padding(start = 6.dp).background(Palette.live, CircleShape).padding(7.dp, 3.dp))
                        }
                    }
                    Text(euros(summary.byPass[choice] ?: 0.0), color = Palette.text, fontSize = 15.sp, fontWeight = weight)
                }
            }
            PassAdvice.saving(summary, pass)?.let { (other, saving) ->
                Text(t("Économie possible avec %@ : %@", other.title, euros(saving)), color = Palette.warning,
                    fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            }
        }
    }
}
