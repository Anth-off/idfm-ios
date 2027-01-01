package com.anthoff.ligne.core

import java.time.ZonedDateTime
import kotlin.math.abs

/**
 * Phrases des annonces vocales du guidage, écrites pour être dites (« 13 h 11 », « le RER B »), courtes comme celles
 * d'un GPS : une consigne, puis l'info utile.
 */
object VoiceScript {
    /** « 13 h 11 », « 9 h 05 », « 9 heures » ; dans les autres langues « 13:11 », que leurs voix lisent comme une heure. */
    fun time(date: Date): String {
        val c = ZonedDateTime.ofInstant(date.instant, NavitiaDate.timeZone)
        val h = c.hour
        val m = c.minute
        if (L10n.language != "fr") return posix("%d:%02d", h, m)
        return if (m == 0) "$h heures" else posix("%d h %02d", h, m)
    }

    /** « 1 minute », « 5 minutes », « moins d'une minute ». */
    fun minutes(seconds: TimeInterval): String {
        val n = LigneFormat.minutes(seconds)
        if (seconds < 45 || n < 1) return tr("moins d'une minute")
        return if (n == 1) tr("1 minute") else tr("%@ minutes", n)
    }

    /** « 1 arrêt », « 3 arrêts ». */
    fun stops(n: Int): String = if (n <= 1) tr("1 arrêt") else tr("%@ arrêts", n)

    /** « le RER B », « le métro 9 », « le bus 20 », « le tram T3a », « le Transilien L ». */
    fun line(line: LineInfo): String = when (line.mode) {
        TransitMode.metro -> tr("le métro %@", line.code)
        TransitMode.rer -> tr("le RER %@", line.code)
        TransitMode.tram -> tr("le tram %@", if (line.code.uppercase().startsWith("T")) line.code else "T" + line.code)
        TransitMode.bus -> if (line.modeName.contains("noctilien", ignoreCase = true)) tr("le Noctilien %@", line.code) else tr("le bus %@", line.code)
        else -> tr("le %@", line.displayName)
    }

    internal fun place(name: String): String = LigneFormat.shortName(name)

    internal fun capitalized(text: String): String = text.take(1).uppercase() + text.drop(1)

    /** Où monter : « voie 2 » si elle est connue, sinon la direction. */
    internal fun boarding(leg: Leg, info: BoardingInfo?): String {
        val line = leg.line ?: return ""
        var text = tr("%@ direction %@", this.line(line), place(line.shortDirection))
        info?.platform?.let { text += tr(", voie %@", it) }
        return text
    }

    /** Au lancement du guidage. */
    fun start(journey: Journey, now: Date): String {
        val destination = journey.destination?.let { place(it.name) } ?: tr("votre destination")
        var text = trSpoken("C'est parti pour %@. Arrivée prévue à %@.", destination, time(journey.arrival))
        val first = journey.transitLegs.firstOrNull()
        val line = first?.line
        val stop = first?.boardingStop
        if (first != null && line != null && stop != null) {
            text += trSpoken(" Prenez %@ à %@, départ à %@.", this.line(line), place(stop.name), time(first.departure))
        }
        return text
    }

    /** À chaque nouvelle étape du trajet. */
    fun step(progress: TripProgress, journey: Journey, info: BoardingInfo?, now: Date): String? {
        val p = progress
        return when (p.phase) {
            TripProgress.Phase.riding -> {
                val leg = p.leg ?: return null
                val line = leg.line ?: return null
                val alight = leg.alightingStop ?: return null
                val remaining = p.stopsRemaining ?: 0
                trSpoken("Vous êtes dans %@. Descendez à %@, dans %@.", this.line(line), place(alight.name), stops(remaining))
            }
            TripProgress.Phase.walking -> {
                val leg = p.leg ?: return null
                val next = p.nextTransitLeg
                val stop = next?.boardingStop
                if (next != null && stop != null) {
                    trSpoken("Marchez jusqu'à %@, %@. Puis %@.", place(stop.name), minutes(leg.arrival.timeIntervalSince(now)), boarding(next, info))
                } else {
                    trSpoken("Marchez jusqu'à %@, %@.", place(p.targetName), minutes(leg.arrival.timeIntervalSince(now)))
                }
            }
            TripProgress.Phase.transfer -> {
                val next = p.nextTransitLeg ?: return null
                trSpoken("Correspondance : prenez %@, départ à %@.", boarding(next, info), time(next.departure))
            }
            TripProgress.Phase.waiting -> {
                if (p.awaitingBoarding) return null
                val next = p.nextTransitLeg ?: return null
                val line = next.line ?: return null
                val wait = next.departure.timeIntervalSince(now)
                trSpoken(
                    "Prochain départ : %@ direction %@, dans %@%@.", this.line(line), place(line.shortDirection), minutes(wait),
                    info?.platform?.let { tr(", voie %@", it) } ?: "",
                )
            }
            TripProgress.Phase.notStarted -> null
            TripProgress.Phase.arrived -> arrived(journey)
        }
    }

    /** La rame s'arrête à une station. */
    fun docked(stop: StopTime, remaining: Int, isAlighting: Boolean): String? {
        if (isAlighting) return trSpoken("%@. Descendez ici.", place(stop.name))
        if (remaining > 3) return null
        return if (remaining == 1) trSpoken("%@. Vous descendez au prochain arrêt.", place(stop.name))
        else trSpoken("%@. Encore %@.", place(stop.name), stops(remaining))
    }

    /** La rame repart vers l'arrêt où l'on descend. */
    fun nextIsAlighting(stop: StopTime): String = trSpoken("Prochain arrêt : %@. Préparez-vous à descendre.", place(stop.name))

    /** Sur le quai, le bon : la rame à prendre. */
    fun onPlatform(leg: Leg, info: BoardingInfo?, now: Date): String? {
        val line = leg.line ?: return null
        return trSpoken(
            "%@. %@ direction %@ part dans %@.", line.mode.arrivedLabel, capitalized(this.line(line)), place(line.shortDirection),
            minutes(leg.departure.timeIntervalSince(now)),
        )
    }

    /** La rame à prendre entre en station. */
    fun trainArriving(leg: Leg): String? {
        val line = leg.line ?: return null
        return trSpoken("%@ arrive. Montez.", capitalized(this.line(line)))
    }

    /** L'heure d'arrivée a bougé. */
    fun arrivalChanged(journey: Journey, by: TimeInterval): String {
        val amount = minutes(abs(by))
        return if (by > 0) trSpoken("Retard de %@. Arrivée prévue à %@.", amount, time(journey.arrival))
        else trSpoken("Vous avez %@ d'avance. Arrivée prévue à %@.", amount, time(journey.arrival))
    }

    fun arrived(journey: Journey): String {
        val destination = journey.destination ?: return trSpoken("Vous êtes arrivé. Bonne journée !")
        return trSpoken("Vous êtes arrivé à %@. Bonne journée !", place(destination.name))
    }

    /** Un message (info trafic, recalcul) dit sans ce qui ne se prononce pas bien. */
    fun spoken(text: String): String = text.replace("·", ",").replace("→", "vers").replace(" : ", ". ")
}
