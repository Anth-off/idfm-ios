package com.anthoff.ligne.ui

import android.graphics.Typeface
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextGeometricTransform
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp

/** Palette de Ligne, la même que sur iPhone (Ligne/Design/Theme.swift). */
object Palette {
    val background = Color(0xFF0E1116)
    val surface = Color(0xFF171B23)
    val surfaceRaised = Color(0xFF1F2430)
    val chip = Color(0xFF232937)
    val divider = Color(0xFF262C37)
    val stroke = Color(0xFF2C3340)
    val track = Color(0xFF2A303C)

    val text = Color(0xFFF2F4F7)
    val textSecondary = Color(0xFFC9D0DA)
    val muted = Color(0xFFA3ACB9)
    val faint = Color(0xFF7C8594)
    val walk = Color(0xFF8A93A3)

    val live = Color(0xFF3DDC97)
    var accent by mutableStateOf(Color(0xFF5794FF))
    val liveBackground = Color(0xFF13261F)
    val yoursBackground = Color(0xFF12281F)
    val warning = Color(0xFFFFB547)
    val warningBackground = Color(0xFF2A2113)
    val warningText = Color(0xFFF5DDB6)
    val warningTitle = Color(0xFFFFE2B0)
    val blocked = Color(0xFFFF6B6B)
    val position = Color(0xFF2F6BFF)
    val violet = Color(0xFFB48CFF)
}

/** « 2F6BFF » ou « #2F6BFF » → couleur ; illisible : gris. */
fun hex(value: String?): Color {
    val clean = value?.trim()?.removePrefix("#") ?: return Palette.walk
    val number = clean.toLongOrNull(16) ?: return Palette.walk
    return when (clean.length) {
        6 -> Color(0xFF000000 or number)
        8 -> Color(number)
        else -> Palette.walk
    }
}

/** Titres façon signalétique : police condensée, très grasse (SF Pro condensé sur iPhone). */
object Fonts {
    val condensed = FontFamily(Typeface.create("sans-serif-condensed", Typeface.BOLD))

    fun display(size: TextUnit) = TextStyle(
        fontFamily = condensed,
        fontWeight = FontWeight.Black,
        fontSize = size,
        lineHeight = size * 1.05f,
        letterSpacing = (-0.6).sp,
        textGeometricTransform = TextGeometricTransform(scaleX = 0.94f),
        color = Palette.text,
    )

    val eyebrow = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.4.sp)
}

@Composable
fun LigneTheme(content: @Composable () -> Unit) {
    // Toujours sombre, comme l'app iPhone.
    val colors = darkColorScheme(
        primary = Palette.text,
        onPrimary = Palette.background,
        secondary = Palette.live,
        onSecondary = Palette.background,
        background = Palette.background,
        onBackground = Palette.text,
        surface = Palette.surface,
        onSurface = Palette.text,
        surfaceVariant = Palette.surfaceRaised,
        onSurfaceVariant = Palette.muted,
        surfaceContainer = Palette.surface,
        surfaceContainerHigh = Palette.surfaceRaised,
        surfaceContainerHighest = Palette.chip,
        surfaceContainerLow = Palette.surface,
        surfaceContainerLowest = Palette.background,
        outline = Palette.stroke,
        outlineVariant = Palette.divider,
        error = Palette.blocked,
    )
    // Éviter la hauteur de ligne Material de 24 sp même pour les légendes de 11 sp.
    val body = TextStyle(fontSize = 16.sp, letterSpacing = 0.sp)
    MaterialTheme(colorScheme = colors, typography = Typography(bodyLarge = body), content = content)
}
