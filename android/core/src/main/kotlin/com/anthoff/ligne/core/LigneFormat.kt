package com.anthoff.ligne.core

import java.time.format.DateTimeFormatter
import kotlin.math.max

/** Textes affichés à l'écran, en français. */
object LigneFormat {
    private val timeFormatter: DateTimeFormatter = DateTimeFormatter.ofPattern("H:mm", FRENCH).withZone(PARIS)

    /** "8:38" */
    fun time(date: Date): String = timeFormatter.format(date.instant)

    /** Nombre de minutes arrondi au plus proche, jamais négatif. */
    fun minutes(seconds: TimeInterval): Int = max(0, (seconds / 60).roundToIntSwift())

    /** "34 min", "1 h 05". */
    fun duration(seconds: TimeInterval): String {
        val total = minutes(seconds)
        if (total < 60) return tr("%@ min", total)
        return posix("%d h %02d", total / 60, total % 60)
    }

    /** Temps restant avant un départ : "à quai", "1 min", "12 min". */
    fun countdown(to: Date, from: Date): String {
        val seconds = to.timeIntervalSince(from)
        if (seconds < 45) return tr("à quai")
        return tr("%@ min", max(1, minutes(seconds)))
    }

    /** Un temps restant court ou dépassé ne confirme jamais une présence à quai. */
    fun upcomingTime(to: Date, from: Date): String {
        val seconds = to - from
        if (seconds <= 0) return "—"
        if (seconds < 60) return tr("%@ min", "< 1")
        return tr("%@ min", minutes(seconds))
    }

    /** "2,55 €" (« €2.55 » en anglais). */
    fun fare(cents: Int): String {
        if (L10n.language == "en") return posix("€%d.%02d", cents / 100, cents % 100)
        return posix("%d,%02d €", cents / 100, cents % 100)
    }

    /** "1 arrêt", "4 arrêts" */
    fun stops(count: Int): String = if (count <= 1) tr("%@ arrêt", count) else tr("%@ arrêts", count)

    /** "Tout à pied", "1 correspondance", "2 correspondances" */
    fun transfers(count: Int, hasTransit: Boolean): String {
        if (!hasTransit) return tr("Tout à pied")
        return when (count) {
            0 -> tr("Direct")
            1 -> tr("1 correspondance")
            else -> tr("%@ correspondances", count)
        }
    }

    /** Nom d'arrêt sans la commune : "Havre-Caumartin (Paris)" → "Havre-Caumartin". */
    fun shortName(name: String): String {
        val index = name.lastIndexOf(" (")
        if (index < 0 || !name.endsWith(")")) return name
        return name.substring(0, index)
    }

    private val stopCodePattern = Regex("^([A-Z]{1,2}[0-9]{0,2}|[0-9]{1,2}[A-Z]?)$")

    /** Le repère de l'arrêt dans une gare routière, écrit sur son poteau : "Gare Routière (C4)" → "C4". */
    fun stopCode(name: String): String? {
        val index = name.lastIndexOf(" (")
        if (index < 0 || !name.endsWith(")")) return null
        val code = name.substring(index + 2, name.length - 1).trim()
        return if (stopCodePattern.matches(code)) code else null
    }
}

/** Peut-on attraper ce train vu le temps de marche restant ? */
sealed class Catchability {
    object TooTight : Catchability()
    data class Yours(val marginMinutes: Int) : Catchability()
    object Later : Catchability()

    companion object {
        fun classify(departures: List<Departure>, readyAt: Date): List<Catchability> {
            var foundYours = false
            return departures.map { departure ->
                val margin = departure.time.timeIntervalSince(readyAt)
                when {
                    margin < 0 -> TooTight
                    !foundYours -> {
                        foundYours = true
                        Yours(LigneFormat.minutes(margin))
                    }
                    else -> Later
                }
            }
        }
    }
}
