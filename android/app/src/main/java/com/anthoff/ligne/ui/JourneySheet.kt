package com.anthoff.ligne.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** La liste reste montée sous la fiche. Le titre reste visible quand on parcourt les arrêts. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun JourneySheet(title: String, onClose: () -> Unit, confirm: String? = null,
                          onConfirm: () -> Unit = onClose, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(
        onDismissRequest = onClose,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = Palette.background,
        shape = RoundedCornerShape(topStart = 30.dp, topEnd = 30.dp),
        dragHandle = null,
    ) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.94f)) {
            Box(Modifier.align(Alignment.CenterHorizontally).padding(top = 7.dp).size(38.dp, 5.dp)
                .background(Palette.faint.copy(alpha = 0.6f), CircleShape))
            Box(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 16.dp), contentAlignment = Alignment.Center) {
                Text(title, fontSize = 17.sp, color = Palette.text, fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = if (confirm != null) 80.dp else 54.dp))
                if (confirm != null) Text(t("Annuler"), color = Palette.muted, fontSize = 14.sp,
                    modifier = Modifier.align(Alignment.CenterStart).pressable(onClick = onClose).padding(vertical = 12.dp))
                Box(Modifier.align(Alignment.CenterEnd).heightIn(min = 46.dp).pressable(onClick = onConfirm),
                    contentAlignment = Alignment.Center) {
                    Text(confirm ?: t("OK"), color = Palette.text, fontSize = if (confirm == null) 16.sp else 14.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.background(Palette.surfaceRaised, CircleShape).padding(10.dp, 8.dp))
                }
            }
            content()
        }
    }
}
