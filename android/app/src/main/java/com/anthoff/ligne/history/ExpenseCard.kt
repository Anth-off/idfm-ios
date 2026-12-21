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
    val store = model.store
    var pass by remember { mutableStateOf(TransportPass.entries.firstOrNull {
        it.name == store.string("tarif.pass")?.trim('"') } ?: TransportPass.tickets) }
    var reduced by remember { mutableStateOf(store.string("tarif.reduced") == "true") }
    val summary = remember(trips, pass, reduced) { Expenses.month(Date.now(), trips, pass, reduced) }
    fun euros(amount: Double) = String.format(Locale.FRANCE, "%.2f €", amount)
    Card(Modifier.fillMaxWidth()) {
        Eyebrow(t("Budget estimé du mois"))
        Text(euros(summary.spent), style = Fonts.display(32.sp), color = Palette.text)
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TransportPass.entries.forEach { choice ->
                ChipButton(choice.title, isOn = choice == pass) {
                    pass = choice
                    store.setString("tarif.pass", choice.name)
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(t("Tarif réduit"), color = Palette.text, modifier = Modifier.weight(1f))
            Switch(reduced, { reduced = it; store.setString("tarif.reduced", it.toString()) })
        }
        PassAdvice.saving(summary, pass)?.let { (other, saving) ->
            Text(t("Économie possible avec %@ : %@", other.title, euros(saving)), color = Palette.live)
        }
        Text(t("Estimation selon les trajets enregistrés et le titre sélectionné."), color = Palette.muted, fontSize = 12.sp)
    }
}
