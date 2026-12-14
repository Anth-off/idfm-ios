@file:OptIn(ExperimentalMaterial3Api::class)

package com.anthoff.ligne.home

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TimePickerDefaults
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.AppModel
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.JourneyRequest
import com.anthoff.ligne.ui.ChipButton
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

private val paris: ZoneId = ZoneId.of("Europe/Paris")

/** « Quand partez-vous ? » : partir ou arriver, le jour (aujourd'hui et la semaine), l'heure ; ou maintenant. */
@Composable
fun TimeSheet(model: AppModel, onClose: () -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val start = model.date?.instant?.atZone(paris) ?: ZonedDateTime.now(paris)
    var mode by remember { mutableStateOf(model.timeMode) }
    var dayOffset by remember {
        mutableIntStateOf(java.time.temporal.ChronoUnit.DAYS.between(LocalDate.now(paris), start.toLocalDate()).toInt().coerceIn(0, 6))
    }
    val time = rememberTimePickerState(start.hour, start.minute, is24Hour = true)

    ModalBottomSheet(onDismissRequest = onClose, sheetState = state, containerColor = Palette.surface) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .navigationBarsPadding()
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(t("Quand partez-vous ?"), color = Palette.text, fontSize = 20.sp, fontWeight = FontWeight.Bold, modifier = Modifier.fillMaxWidth())
            SegmentedChoice(
                options = listOf(JourneyRequest.TimeMode.departure to t("Partir à"), JourneyRequest.TimeMode.arrival to t("Arriver à")),
                selected = mode,
                onSelect = { mode = it },
            )
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (offset in 0..6) {
                    val day = LocalDate.now(paris).plusDays(offset.toLong())
                    val label = when (offset) {
                        0 -> t("Aujourd'hui")
                        1 -> t("Demain")
                        else -> DateTimeFormatter.ofPattern("EEE d", Texts.locale).format(day)
                    }
                    ChipButton(label, isOn = dayOffset == offset) { dayOffset = offset }
                }
            }
            TimePicker(
                state = time,
                colors = TimePickerDefaults.colors(
                    clockDialColor = Palette.surfaceRaised,
                    selectorColor = Palette.text,
                    clockDialSelectedContentColor = Palette.background,
                    clockDialUnselectedContentColor = Palette.text,
                    timeSelectorSelectedContainerColor = Palette.surfaceRaised,
                    timeSelectorUnselectedContainerColor = Palette.chip,
                    timeSelectorSelectedContentColor = Palette.text,
                    timeSelectorUnselectedContentColor = Palette.muted,
                ),
            )
            PrimaryButton(t("Valider")) {
                val day = LocalDate.now(paris).plusDays(dayOffset.toLong())
                val chosen = ZonedDateTime.of(day, LocalTime.of(time.hour, time.minute), paris)
                model.date = Date.of(chosen.toInstant())
                model.timeMode = mode
                onClose()
            }
            ChipButton(t("Partir maintenant"), isOn = false) {
                model.date = null
                model.timeMode = JourneyRequest.TimeMode.departure
                onClose()
            }
        }
    }
}
