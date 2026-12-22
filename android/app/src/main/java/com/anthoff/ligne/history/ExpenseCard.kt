package com.anthoff.ligne.history

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.*
import com.anthoff.ligne.ui.*
import java.util.Locale

@Composable
fun ExpenseCard(model: AppModel, trips: List<TripRecord>) {
    val prefs = model.preferences
    val pass = prefs.pass
    val reduced = prefs.reduced
    val summary = remember(trips, pass, reduced) { Expenses.month(trips.firstOrNull()?.start ?: Date.now(), trips, pass, reduced) }
    Card(Modifier.fillMaxWidth()) {
        Eyebrow(t("Budget estimé du mois"))
        Text(euros(summary.spent), style = Fonts.display(32.sp), color = Palette.text)
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TransportPass.entries.forEach { choice ->
                ChipButton(choice.title, isOn = choice == pass) {
                    prefs.set("pass", choice.name)
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(t("Tarif réduit"), color = Palette.text, modifier = Modifier.weight(1f))
            Switch(reduced, { prefs.set("reduced", it) })
        }
        var compare by remember { mutableStateOf(false) }
        SmallText("${summary.railTrips} " + t("en train ou métro") + " · ${summary.busTrips} " + t("en bus ou tram"))
        summary.costPerTrip?.let { SmallText(euros(it) + " / " + t("trajet")) }
        ChipButton(t("Comparer les titres"), isOn = compare) { compare = !compare }
        if (compare) summary.byPass.entries.sortedBy { it.value }.forEach { (title, cost) ->
            Row(Modifier.padding(vertical = 5.dp)) {
                SmallText(title.title, Modifier.weight(1f))
                Text(euros(cost), color = if (title == summary.cheapest) Palette.live else Palette.text)
            }
        }
        PassAdvice.saving(summary, pass)?.let { (other, saving) ->
            Text(t("Économie possible avec %@ : %@", other.title, euros(saving)), color = Palette.live)
        }
        Text(t("Estimation selon les trajets enregistrés et le titre sélectionné."), color = Palette.muted, fontSize = 12.sp)
    }
}
