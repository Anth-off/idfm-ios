package com.anthoff.ligne.pass

import android.content.Context
import androidx.compose.ui.graphics.Color
import com.anthoff.ligne.data.Store
import com.anthoff.ligne.ui.Palette

// Conserver les indices de couleur enregistrés par les versions précédentes.
val accents = listOf(0xFF41E5BA, 0xFF5794FF, 0xFFBC98FF, 0xFFFF8B7A, 0xFFFFBD50, 0xFFFF94D5).map { Color(it) }
val passInk: Color get() = when (Palette.accent) {
    accents[0] -> Color(0xFF026452)
    accents[2] -> Color(0xFF6823CC)
    accents[3] -> Color(0xFFAE3840)
    accents[4] -> Color(0xFF9B4600)
    accents[5] -> Color(0xFFA02274)
    else -> Color(0xFF074AE6)
}
val colorNames = listOf("Bleu électrique", "Menthe", "Violet", "Corail", "Soleil", "Rose")
val families = listOf("Mascotte", "Rame", "Ticket", "Bus", "Métro")

fun loadAccent(context: Context) {
    val index = Store(context).string("pass.couleur")?.toIntOrNull() ?: 1
    Palette.accent = accents.getOrNull(index) ?: accents[1]
}
