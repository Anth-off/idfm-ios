package com.anthoff.ligne.core

import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sqrt

// Aider les voyageurs au-delà de l'itinéraire : alerter en cas de danger à bord, rentrer le soir, justifier un retard.

/**
 * Le 3117 : appel gratuit, 24 h/24, pour signaler une agression, un harcèlement ou tout danger, sur tout le réseau
 * francilien ; le SMS au 31177 quand on ne peut pas parler. Ils ne remplacent pas le 17, le 15, le 18 ou le 112.
 */
object SafetyAlert {
    const val callNumber = "3117"
    const val smsNumber = "31177"

    /** « RER B direction Aéroport CDG, train PAKO12, entre Châtelet et Gare du Nord. Situation : » */
    fun message(leg: Leg?, nextStop: StopTime?): String {
        val line = leg?.line ?: return "Situation : "
        val parts = mutableListOf(line.displayName)
        val direction = line.shortDirection
        if (direction.isNotEmpty()) parts[0] = parts[0] + " direction $direction"
        val trip = leg.tripName
        if (!trip.isNullOrEmpty()) parts.add("train $trip")
        if (nextStop != null) {
            val index = leg.stops.indexOfFirst { it.id == nextStop.id }
            if (index > 0) {
                parts.add("entre ${LigneFormat.shortName(leg.stops[index - 1].name)} et ${LigneFormat.shortName(nextStop.name)}")
            } else {
                parts.add("avant ${LigneFormat.shortName(nextStop.name)}")
            }
        }
        return parts.joinToString(", ") + ". Situation : "
    }

    /** Le corps du SMS encodé pour une adresse (« sms:31177?body=… » sur Android). */
    fun smsURI(message: String): String = "sms:$smsNumber?body=${percentEncoded(message, "!$'()*,-./:;@_~")}"

    fun phoneURI(number: String): String = "tel:$number"
}

/** Encode en %XX (UTF-8) tout ce qui n'est ni lettre ou chiffre ASCII, ni dans `allowed`. */
fun percentEncoded(text: String, allowed: String): String {
    val out = StringBuilder()
    for (byte in text.toByteArray(Charsets.UTF_8)) {
        val c = byte.toInt() and 0xFF
        val ch = c.toChar()
        if (c < 0x80 && (ch.isLetterOrDigit() || allowed.indexOf(ch) >= 0)) out.append(ch)
        else out.append('%').append("0123456789ABCDEF"[c shr 4]).append("0123456789ABCDEF"[c and 15])
    }
    return out.toString()
}

// Le soir

val LastDeparture.reminderPrefix: String get() = "ligne.lasttrain."

/** « Je rentre ce soir » : des rappels à heure fixe avant le dernier départ (jamais de localisation). */
fun LastDeparture.reminders(journey: Journey, now: Date, leads: List<TimeInterval> = listOf(1800.0, 600.0)): List<PlannedAlert> {
    val first = journey.transitLegs.firstOrNull() ?: return emptyList()
    val line = first.line ?: return emptyList()
    val from = LigneFormat.shortName(first.boardingStop?.name ?: journey.origin?.name ?: "")
    return leads.mapNotNull { lead ->
        val date = journey.departure - lead
        if (date <= now + 30.0) return@mapNotNull null
        val minutes = (lead / 60).roundToIntSwift()
        PlannedAlert(
            id = "$reminderPrefix$minutes",
            date = date,
            title = tr("Dernier départ pour rentrer dans %@ min", minutes),
            body = tr(
                "%@ à %@ depuis %@, arrivée %@. Après, plus rien jusqu'au matin.",
                line.displayName, LigneFormat.time(first.departure), from, LigneFormat.time(journey.arrival),
            ),
        )
    }
}

/** Le bus le soir : depuis 22 h, on peut demander au conducteur de descendre entre deux arrêts, partout en Île-de-France. */
object NightBus {
    val advice: String
        get() = tr("Après 22 h, vous pouvez demander au conducteur de vous laisser entre deux arrêts, sur le trajet de la ligne : prévenez-le au moins un arrêt avant. Il choisit l'endroit le plus sûr.")

    /** Une section en bus entre 22 h et 6 h (heure de Paris). */
    fun offersStopOnRequest(leg: Leg, zone: ZoneId = PARIS): Boolean {
        if (leg.kind != Leg.Kind.transit || leg.line?.mode != TransitMode.bus) return false
        val hour = ZonedDateTime.ofInstant(leg.departure.instant, zone).hour
        return hour >= 22 || hour < 6
    }
}

// Justificatif de retard

/** Le justificatif de retard : chaque transporteur a son formulaire officiel ; l'app donne le bon lien et les renseignements. */
object DelayCertificate {
    enum class Operator {
        ratp, sncf, other;

        val title: String
            get() = when (this) {
                ratp -> "RATP"
                sncf -> "SNCF"
                other -> "Île-de-France Mobilités"
            }

        /** Le formulaire en ligne. */
        val url: String
            get() = when (this) {
                ratp -> "https://www.ratp.fr/attestation-de-retard"
                sncf -> "https://www.sncf-connect.com/aide/le-bulletin-de-retard"
                other -> "https://www.iledefrance-mobilites.fr/aide-et-contacts"
            }
    }

    /** Le transporteur d'une ligne, pour son justificatif. */
    fun operatorOf(line: LineInfo): Operator {
        val code = line.code.uppercase()
        val network = (line.network ?: "").uppercase()
        return when (line.mode) {
            TransitMode.metro -> Operator.ratp
            TransitMode.rer -> if (code == "A" || code == "B") Operator.ratp else Operator.sncf
            TransitMode.train -> Operator.sncf
            TransitMode.tram -> {
                val number = if (code.startsWith("T")) code.drop(1) else code
                when (number) {
                    in listOf("4", "11", "12", "13") -> Operator.sncf
                    in listOf("9", "10") -> Operator.other
                    else -> Operator.ratp
                }
            }
            TransitMode.bus -> if (network.contains("RATP")) Operator.ratp else Operator.other
            TransitMode.cable, TransitMode.other ->
                if (network.contains("RATP")) Operator.ratp else if (network.contains("SNCF")) Operator.sncf else Operator.other
        }
    }

    private val dayFormatter: DateTimeFormatter = DateTimeFormatter.ofPattern("dd/MM/yyyy", FRENCH)

    /** Les renseignements à reporter dans le formulaire. */
    fun summary(trip: TripRecord, zone: ZoneId = PARIS): String {
        val day = dayFormatter.format(ZonedDateTime.ofInstant(trip.start.instant, zone))
        var text = "Trajet du $day : ${trip.lines.joinToString(", puis ") { it.displayName }}"
        text += ", de ${trip.origin} (départ ${LigneFormat.time(trip.start)}) à ${trip.destination}"
        val planned = trip.plannedArrival
        if (planned != null) {
            text += " (arrivée prévue ${LigneFormat.time(planned)}, réelle ${LigneFormat.time(trip.end)}"
            val delay = trip.arrivalDelay
            if (delay != null && delay >= 60) text += " : ${(delay / 60).roundToIntSwift()} min de retard"
            text += ")"
        } else {
            text += " (arrivée ${LigneFormat.time(trip.end)})"
        }
        return "$text."
    }
}

// Sorties de gare

/** L'entrée et la sortie de gare par où passe l'itinéraire, et la voiture où monter pour sortir au plus près. */
object StationExits {
    /** La sortie à prendre en descendant de la section `index` (la marche qui suit, avant la ligne suivante). */
    fun exit(after: Int, journey: Journey): StationAccess? {
        if (after !in journey.legs.indices || after + 1 >= journey.legs.size) return null
        for (leg in journey.legs.subList(after + 1, journey.legs.size)) {
            if (leg.kind == Leg.Kind.transit) return null
            if (leg.kind == Leg.Kind.walk && leg.access != null) return leg.access
        }
        return null
    }

    /** L'entrée à prendre pour monter dans la section `index` (la marche d'avant, depuis la ligne précédente). */
    fun entrance(before: Int, journey: Journey): StationAccess? {
        if (before !in journey.legs.indices || before <= 0) return null
        for (leg in journey.legs.subList(0, before).asReversed()) {
            if (leg.kind == Leg.Kind.transit) return null
            if (leg.kind == Leg.Kind.walk && leg.access != null) return leg.access
        }
        return null
    }

    /**
     * Où monter dans la rame pour sortir au plus près : l'accès est-il vers l'avant du train (dans le sens de marche),
     * vers l'arrière, ou à hauteur du milieu du quai ? Nil quand on ne peut pas le dire.
     */
    fun boardingPosition(leg: Leg, toward: StationAccess): BoardingPosition? {
        val stop = leg.alightingStop?.coordinate ?: return null
        val target = toward.coordinate ?: return null
        val mode = leg.line?.mode ?: return null
        if (mode == TransitMode.bus || leg.path.size < 2 || stop.distance(target) > 500) return null
        val (from, to) = PolylineMath.direction(stop, leg.path) ?: return null
        // En mètres autour de l'arrêt.
        val kx = 111_320 * cos(stop.latitude * Math.PI / 180)
        val ky = 110_540.0
        val dx = (to.longitude - from.longitude) * kx
        val dy = (to.latitude - from.latitude) * ky
        val norm = sqrt(dx * dx + dy * dy)
        if (norm <= 1) return null
        val along = ((target.longitude - stop.longitude) * kx * dx + (target.latitude - stop.latitude) * ky * dy) / norm
        val half = mode.platformLength / 2
        if (abs(along) < half / 3) return BoardingPosition.milieu
        return if (along > 0) BoardingPosition.tete else BoardingPosition.queue
    }
}
