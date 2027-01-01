package com.anthoff.ligne.core

import com.anthoff.ligne.core.Stillness.Fix

/** Position du voyageur qui attend sa correspondance. Le quai reste une destination,
 * jamais une nouvelle mesure. Les capteurs et la détection de montée gardent les données brutes. */
internal class WaitingPosition(private val fallback: Coordinate?, initial: Fix?) {
    private var anchor: Fix? = initial
    private var seen = initial?.at ?: Date.distantPast
    private var reacquiring = false
    private var movingFrom: Coordinate? = null
    private var movingUntil = Date.distantPast
    private var first: Fix? = null
    private var last: Fix? = null
    private var count = 0

    fun update(p: TripProgress, now: Date, fix: Fix?, speed: Double?, walking: Boolean) {
        val sample = fix?.takeIf { it.accuracy in 0.0..60.0 && now - it.at in 0.0..14.0 }
        // Le guidage tourne chaque seconde, même quand Android ne fournit rien de nouveau.
        if (sample != null && sample.at > seen) {
            if (sample.at - seen > 14) reacquiring = true
            seen = sample.at
            observe(sample, speed, walking)
        }
        val point = anchor
        p.position = point?.coordinate ?: fallback
        p.positionIsEstimated = point == null || sample == null || now - point.at > 14
    }

    private fun observe(fix: Fix, speed: Double?, walking: Boolean) {
        val origin = anchor ?: return accept(fix)
        val distance = origin.coordinate.distance(fix.coordinate)
        val dt = fix.at - origin.at
        // Après une marche reconnue sans podomètre, suivre la progression dans le même sens.
        // Une oscillation en sens inverse ne suffit pas à entretenir le mouvement.
        val continuing = speed == null && fix.at <= movingUntil && movingFrom?.let {
            it.distance(fix.coordinate) > it.distance(origin.coordinate) + distance * 0.6
        } == true
        val moving = walking || (speed ?: 0.0) >= 0.8 || continuing
        val precise = fix.accuracy <= 25
        val improved = fix.accuracy <= origin.accuracy * 0.55 && origin.accuracy >= 15
        val radius = if (moving && precise) 1.5 else fix.accuracy.coerceIn(6.0, 20.0)

        // La marge reste centrée sur la même position. Recentrer à chaque petit écart
        // transformerait une série de mesures bruitées en une marche continue.
        if (distance <= radius && !improved) {
            accept(origin.copy(at = fix.at))
            return
        }
        if (moving && precise && dt <= 6 && distance <= 3.5 * dt + 2.0) {
            advance(origin, fix)
            return
        }
        if (!precise && !improved) {
            clearCandidate()
            return
        }

        // Sans pas ni vitesse, attendre des mesures distinctes et cohérentes. Une position
        // retrouvée après une coupure ou nettement plus précise peut aussi corriger le point.
        val prior = last
        if (prior == null || fix.at - prior.at > 6 ||
            prior.coordinate.distance(fix.coordinate) > 3.5 * (fix.at - prior.at) + 3.0) {
            first = fix
            count = 0
        }
        last = fix
        count++
        val start = first ?: return
        if (count < 3 || fix.at - start.at < 2) return
        val advancing = distance - origin.coordinate.distance(start.coordinate) >= 2.0
        when {
            improved || reacquiring -> accept(fix)
            (moving || speed == null && advancing) && distance <= 3.5 * dt + 3.0 -> advance(origin, fix)
        }
    }

    private fun advance(origin: Fix, fix: Fix) {
        movingFrom = origin.coordinate
        movingUntil = fix.at + 4
        accept(fix)
    }

    private fun accept(fix: Fix) {
        anchor = fix
        reacquiring = false
        clearCandidate()
    }

    private fun clearCandidate() {
        first = null
        last = null
        count = 0
    }
}
