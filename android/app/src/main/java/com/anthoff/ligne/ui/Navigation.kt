package com.anthoff.ligne.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Réserver la hauteur réelle du panneau flottant à la fin de chaque liste. */
val LocalBottomBar = androidx.compose.runtime.compositionLocalOf { 0.dp }

@Composable
fun LargeTitle(title: String, modifier: Modifier = Modifier) {
    Text(title, modifier.semantics { heading() }, color = Palette.text, fontSize = 34.sp,
        lineHeight = 40.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.65).sp)
}

@Composable
fun GroupTitle(title: String) {
    Text(title, Modifier.padding(start = 16.dp, bottom = 8.dp).semantics { heading() },
        color = Palette.muted, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
}

/** En-tête compact des pages secondaires, titre centré indépendamment du bouton. */
@Composable
fun PageTitle(title: String, close: () -> Unit, back: Boolean = false) {
    Box(Modifier.fillMaxWidth().padding(vertical = 10.dp), contentAlignment = Alignment.Center) {
        Text(title, color = Palette.text, fontSize = 17.sp, textAlign = TextAlign.Center, fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(horizontal = 46.dp).semantics { heading() })
        CircleButton(if (back) Icons.Rounded.ChevronLeft else Icons.Rounded.Close,
            t(if (back) "Retour" else "Fermer"), modifier = Modifier.align(Alignment.CenterStart),
            border = true, background = Palette.surfaceRaised, onClick = close)
    }
}

@Composable
fun NavigationRow(title: String, hint: String, icon: ImageVector, tint: Color,
                  modifier: Modifier = Modifier, angled: Boolean = false, action: () -> Unit) {
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Palette.surface)
        .pressable(0.98f, onClick = action).padding(17.dp, 15.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(36.dp).background(tint, RoundedCornerShape(11.dp)), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = if (angled) Color.White else Palette.background,
                modifier = Modifier.size(22.dp).rotate(if (angled) -18f else 0f))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = Palette.text, fontWeight = FontWeight.Bold, fontSize = 16.sp)
            Text(hint, fontSize = 13.sp, color = Palette.muted)
        }
        Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(18.dp))
    }
}

@Composable
fun SearchBar(query: String, change: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier,
              loading: Boolean = false, submit: (() -> Unit)? = null) {
    BasicTextField(
        value = query, onValueChange = change, singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { if (submit != null) submit() else defaultKeyboardAction(ImeAction.Done) }),
        textStyle = TextStyle(color = Palette.text, fontSize = 16.sp),
        cursorBrush = SolidColor(Palette.accent),
        modifier = modifier.fillMaxWidth().clip(CircleShape).background(Color(0xFF26292F)),
    ) { input ->
        Row(Modifier.heightIn(min = 44.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Rounded.Search, null, tint = Palette.text, modifier = Modifier.size(21.dp))
            Box(Modifier.weight(1f).padding(vertical = 6.dp)) {
                if (query.isEmpty()) Text(placeholder, color = Palette.muted, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                input()
            }
            if (loading) Spinner(18.dp, Palette.muted)
            else if (query.isNotEmpty()) Icon(Icons.Rounded.Cancel, t("Effacer"), tint = Palette.muted,
                modifier = Modifier.size(23.dp).pressable { change("") })
        }
    }
}
