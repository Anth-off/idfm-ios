@file:OptIn(ExperimentalMaterial3Api::class)

package com.anthoff.ligne.home

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.ui.ChipButton
import com.anthoff.ligne.ui.Fonts
import com.anthoff.ligne.ui.Palette
import com.anthoff.ligne.ui.PrimaryButton
import com.anthoff.ligne.ui.SegmentedChoice
import com.anthoff.ligne.ui.Texts
import com.anthoff.ligne.ui.t
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

private val paris: ZoneId = ZoneId.of("Europe/Paris")

/** « Quand partez-vous ? » : partir ou arriver, le jour (aujourd'hui et la semaine), l'heure ; ou maintenant. */
@Composable
fun TimeSheet(model: AppModel, onClose: () -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val start = model.date?.instant?.atZone(paris) ?: ZonedDateTime.now(paris)
    var mode by remember { mutableStateOf(model.timeMode) }
    val context = LocalContext.current
    var date by remember { mutableStateOf(start.toLocalDate()) }
    var time by remember { mutableStateOf(start.toLocalTime().withSecond(0).withNano(0)) }

    ModalBottomSheet(onDismissRequest = onClose, sheetState = state, containerColor = Palette.surface) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .verticalScroll(rememberScrollState()).navigationBarsPadding()
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(t("Quand partez-vous ?"), style = Fonts.display(30.sp), modifier = Modifier.fillMaxWidth())
            SegmentedChoice(
                options = listOf(JourneyRequest.TimeMode.departure to t("Partir à"), JourneyRequest.TimeMode.arrival to t("Arriver à")),
                selected = mode, pill = true,
                onSelect = { mode = it },
            )
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(t("Heure"), color = Palette.text, fontSize = 16.sp)
                ChipButton(date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(Texts.locale))) {
                    val today = LocalDate.now(paris)
                    val picker = DatePickerDialog(context, { _, y, m, d -> date = LocalDate.of(y, m + 1, d) },
                        date.year, date.monthValue - 1, date.dayOfMonth)
                    picker.datePicker.minDate = today.atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
                    picker.show()
                }
                ChipButton(time.format(DateTimeFormatter.ofPattern("HH:mm"))) {
                    TimePickerDialog(context, { _, h, m -> time = LocalTime.of(h, m) }, time.hour, time.minute, true).show()
                }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                ChipButton(t("Maintenant")) {
                    model.date = null
                    model.timeMode = JourneyRequest.TimeMode.departure
                    onClose()
                }
                PrimaryButton(t("Valider"), Modifier.weight(1f)) {
                    model.date = Date.of(ZonedDateTime.of(date, time, paris).toInstant())
                    model.timeMode = mode
                    onClose()
                }
            }
        }
    }
}
