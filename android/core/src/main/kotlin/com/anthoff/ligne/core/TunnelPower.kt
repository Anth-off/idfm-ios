package com.anthoff.ligne.core

/** Uniquement en souterrain. On recherche le signal à pleine puissance pendant vingt secondes toutes les deux minutes. */
class TunnelPower {
    private var lost: Date? = null
    private var savingSince: Date? = null

    fun update(now: Date, riding: Boolean, mode: TransitMode?, position: Coordinate?, stopsLeft: Int?, validFix: Boolean): Boolean {
        if (validFix || !riding || !Underground.isLikely(mode, position) || (stopsLeft ?: 2) <= 1) {
            lost = null
            savingSince = null
            return false
        }
        val start = lost ?: now.also { lost = it }
        if (now - start < 90) return false
        val since = savingSince ?: now.also { savingSince = it }
        val duration = now - since
        return duration < 120 || duration % 120 >= 20
    }
}
