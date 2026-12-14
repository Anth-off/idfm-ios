package com.anthoff.ligne.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

/** Un message bref en bas de l'écran, avec parfois une action (« Annuler », « Reprendre ») pendant quelques secondes. */
object Toasts {
    data class Toast(val id: Long, val text: String, val action: String?, val onAction: (() -> Unit)?)

    var current by mutableStateOf<Toast?>(null)
        private set

    fun show(text: String, action: String? = null, onAction: (() -> Unit)? = null) {
        current = Toast(System.nanoTime(), text, action, onAction)
    }

    fun dismiss(id: Long) {
        if (current?.id == id) current = null
    }
}

@Composable
fun ToastHost(modifier: Modifier = Modifier) {
    val toast = Toasts.current
    LaunchedEffect(toast?.id) {
        val shown = toast ?: return@LaunchedEffect
        delay(if (shown.action != null) 5000 else 3000)
        Toasts.dismiss(shown.id)
    }
    AnimatedVisibility(
        visible = toast != null,
        enter = fadeIn() + slideInVertically { it / 2 },
        exit = fadeOut() + slideOutVertically { it / 2 },
        modifier = modifier,
    ) {
        val shown = toast ?: return@AnimatedVisibility
        Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .background(Palette.surfaceRaised, RoundedCornerShape(16.dp))
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(shown.text, color = Palette.text, fontSize = 14.sp, modifier = Modifier.weight(1f))
                val action = shown.action
                if (action != null) {
                    Text(
                        action,
                        color = Palette.live,
                        fontWeight = FontWeight.Bold,
                        fontSize = 14.sp,
                        modifier = Modifier
                            .padding(start = 12.dp)
                            .pressable {
                                Toasts.dismiss(shown.id)
                                shown.onAction?.invoke()
                            },
                    )
                }
            }
        }
    }
}
