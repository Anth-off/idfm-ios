package com.anthoff.ligne.ui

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
import kotlinx.coroutines.launch

import android.content.Context
import android.content.Intent
import androidx.core.net.toUri
import androidx.activity.compose.BackHandler
import androidx.compose.material3.Surface
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

/** Fenêtre de détail commune. La barre de fermeture reste visible avec le clavier. */
@Composable
fun DetailPage(title: String, close: () -> Unit, secure: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false,
        securePolicy = if (secure) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit)) {
        Surface(modifier = Modifier.fillMaxSize(), color = Palette.background, contentColor = Palette.text) {
            Column(Modifier.safeDrawingPadding().imePadding().padding(horizontal = 18.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 10.dp)) {
                    Text(title, color = Palette.text, style = Fonts.display(30.sp), modifier = Modifier.weight(1f))
                    CircleButton(Icons.Rounded.Close, t("Fermer"), size = 40.dp) { close() }
                }
                Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(bottom = 30.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp), content = content)
            }
        }
    }
}

@Composable
fun SmallText(text: String, modifier: Modifier = Modifier) {
    Text(text, color = Palette.textSecondary, fontSize = 14.sp, lineHeight = 19.sp, modifier = modifier)
}

@Composable
fun ScrollingChips(content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically, content = content)
}

@Composable
fun SwitchRow(label: String, enabled: Boolean, change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Palette.text, modifier = Modifier.weight(1f).padding(end = 8.dp))
        Switch(checked = enabled, onCheckedChange = change)
    }
}

fun Context.openExternal(intent: Intent) {
    runCatching { startActivity(intent) }.onFailure { Toasts.show(t("Aucune application compatible sur ce téléphone.")) }
}

fun Context.openLink(url: String) {
    val uri = url.toUri()
    if (uri.scheme == "https") openExternal(Intent(Intent.ACTION_VIEW, uri))
}

fun Context.shareText(text: String) {
    openExternal(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
}
