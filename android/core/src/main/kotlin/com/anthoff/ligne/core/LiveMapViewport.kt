package com.anthoff.ligne.core

/** Espace de la carte en direct, en pixels. La fiche peut grandir en recevant les prochains arrêts. */
data class LiveMapViewport(
    val top: Int,
    val bottom: Int,
    val attributionBottom: Int,
    val maxCardHeight: Int,
) {
    companion object {
        /** Sans sélection, la caméra reprend tout l'écran. Les mentions restent au-dessus des onglets. */
        fun measure(
            height: Int, controls: Int, footer: Int, card: Int?, attributionHeight: Int, minMapHeight: Int,
        ): LiveMapViewport {
            val base = footer.coerceIn(0, (height - 1).coerceAtLeast(0))
            if (card == null) return LiveMapViewport(0, 0, base, 0)

            // Pendant une rotation, les anciennes mesures peuvent dépasser la nouvelle hauteur.
            val top = controls.coerceIn(0, (height - base - 1).coerceAtLeast(0))
            val available = height - top - base
            // Sur un petit écran, partager la place restante avec la fiche défilante.
            val limit = available - minOf(minMapHeight, (available + 1) / 2)
            val visibleCard = card.coerceIn(0, limit)
            val margin = base + visibleCard
            val legend = minOf(attributionHeight, (available - visibleCard) / 2)
            return LiveMapViewport(top, margin + legend, margin, limit)
        }
    }
}
