package com.anthoff.ligne.pass

import android.content.Context
import androidx.compose.ui.graphics.Color
import com.anthoff.ligne.data.Store
import com.anthoff.ligne.ui.Palette

val accents = listOf(0xFF3DDC97, 0xFF6CA8FF, 0xFFB79CFF, 0xFFFF8B7A, 0xFFFFD15C, 0xFFFF94D5).map { Color(it) }
val colorNames = listOf("Bleu", "Menthe", "Violet", "Corail", "Soleil", "Rose")
val families = listOf("Mascotte", "Rame", "Ticket", "Bus", "Métro")

fun loadAccent(context: Context) {
    val index = Store(context).string("pass.couleur")?.toIntOrNull() ?: 0
    Palette.live = accents.getOrNull(index) ?: accents.first()
}
