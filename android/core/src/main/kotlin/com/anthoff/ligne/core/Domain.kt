package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/** Point géographique, indépendant d'Android pour rester testable partout. */
@Serializable
data class Coordinate(val latitude: Double, val longitude: Double) {
    /** Format attendu par Navitia : "lon;lat". */
    val navitiaValue: String get() = posix("%.6f;%.6f", longitude, latitude)

    /** Cap en degrés (0 = nord, 90 = est) pour aller vers `other`. */
    fun bearing(to: Coordinate): Double {
        val lat1 = latitude * Math.PI / 180
        val lat2 = to.latitude * Math.PI / 180
        val dLon = (to.longitude - longitude) * Math.PI / 180
        val y = sin(dLon) * cos(lat2)
        val x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        val degrees = atan2(y, x) * 180 / Math.PI
        return (degrees + 360) % 360
    }

    /** Distance en mètres (formule de haversine). */
    fun distance(to: Coordinate): Double {
        val r = 6_371_000.0
        val dLat = (to.latitude - latitude) * Math.PI / 180
        val dLon = (to.longitude - longitude) * Math.PI / 180
        val a = sin(dLat / 2) * sin(dLat / 2) +
            cos(latitude * Math.PI / 180) * cos(to.latitude * Math.PI / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

@Serializable
data class Place(
    val id: String,
    val name: String,
    val label: String = name,
    val kind: Kind,
    val coordinate: Coordinate?,
    /** Catégorie d'un lieu trouvé hors PRIM (commerce, restaurant…), pour son icône. */
    val category: String? = null,
) {
    @Serializable
    enum class Kind { stopArea, stopPoint, address, poi, city, currentLocation, other }

    val isFromMaps: Boolean get() = id.startsWith(MAPS_PREFIX)

    /** Valeur à envoyer dans `from` / `to` d'une recherche d'itinéraire. */
    val navitiaValue: String
        get() {
            val isNavitiaID = id.startsWith("stop_area:") || id.startsWith("stop_point:") || id.startsWith("poi:")
            if (isNavitiaID) return id
            return coordinate?.navitiaValue ?: id
        }

    companion object {
        /** Préfixe des lieux trouvés hors PRIM (commerces, restaurants…), envoyés à PRIM par leurs coordonnées. */
        const val MAPS_PREFIX = "apple:"

        fun currentLocation(coordinate: Coordinate) =
            Place(id = coordinate.navitiaValue, name = tr("Ma position"), kind = Kind.currentLocation, coordinate = coordinate)
    }
}

@Serializable
enum class TransitMode {
    metro, rer, train, tram, bus, cable, other;

    /** Le métro s'affiche dans un rond, le RER et le train dans un carré arrondi. */
    val isUnderground: Boolean get() = this == metro || this == rer

    /**
     * Métro, tram, navettes (CDGVAL, Orlyval), téléphérique : une rame toutes les quelques minutes. On monte dans celle
     * qui vient, pas forcément celle de l'itinéraire ; RER, train et bus, eux, se prennent à l'heure dite.
     */
    val isFrequent: Boolean
        get() = when (this) {
            metro, tram, cable, other -> true
            rer, train, bus -> false
        }

    /** Longueur typique d'un quai (en mètres) : PRIM ne donne qu'un point par quai, souvent au milieu. */
    val platformLength: Double
        get() = when (this) {
            rer, train -> 225.0
            metro -> 90.0
            tram -> 45.0
            cable -> 20.0
            bus, other -> 12.0
        }

    /** Distance au point du quai en deçà de laquelle on est « sur le quai » (moitié du quai + marge GPS). */
    val atStopTolerance: Double get() = platformLength / 2 + 25

    /** Bus et tram roulent dans la rue : feux, bouchons, gare routière au pas. */
    val sharesTheRoad: Boolean get() = this == bus || this == tram

    /** Distance à l'arrêt suivant où l'on dit « arrive à », au pas ou à l'arrêt (plus loin à grande vitesse). */
    val approachRadius: Double get() = if (sharesTheRoad) 120.0 else 300.0

    /** À côté du point de la gare, le GPS ne sait pas à quel étage on est : « à la gare », pas « sur le quai ». */
    val arrivedLabel: String
        get() = when (this) {
            bus, tram -> tr("Vous êtes à l'arrêt")
            rer, train -> tr("Vous êtes à la gare")
            else -> tr("Vous êtes à la station")
        }

    /** Un bus s'attend à un « arrêt », le reste sur un « quai ». */
    val stopNoun: String get() = if (this == bus) tr("Arrêt") else tr("Quai")

    /** « Arrêt C4 » avec le repère de l'arrêt dans une gare routière, sinon « Arrêt » ou « Quai ». */
    fun stopLabel(code: String?): String {
        if (code.isNullOrEmpty()) return stopNoun
        return "$stopNoun $code"
    }

    /**
     * « À quai » en milieu de phrase (« à quai à Châtelet ») : seule l'initiale passe en minuscule, pour garder la
     * majuscule des noms allemands (« am Bahnsteig »).
     */
    val dockedLabelInSentence: String
        get() {
            val label = dockedLabel
            return label.take(1).lowercase() + label.drop(1)
        }

    /** « À quai », « À l'arrêt », « En station ». */
    val dockedLabel: String
        get() = when (this) {
            bus -> tr("À l'arrêt")
            cable -> tr("En station")
            else -> tr("À quai")
        }

    companion object {
        fun of(commercialMode: String?, physicalMode: String? = null): TransitMode {
            val value = (commercialMode ?: physicalMode ?: "").folded()
            return when {
                value.contains("metro") -> metro
                value.contains("rer") -> rer
                value.contains("tram") -> tram
                value.contains("bus") || value.contains("noctilien") || value.contains("navette") -> bus
                value.contains("train") || value.contains("transilien") || value == "ter" -> train
                value.contains("cable") || value.contains("funiculaire") -> cable
                else -> other
            }
        }
    }
}

@Serializable
data class LineInfo(
    val id: String?,
    val code: String,
    val mode: TransitMode,
    val modeName: String,
    val colorHex: String,
    val textColorHex: String,
    val direction: String,
    val headsign: String? = null,
    val network: String? = null,
) {
    /** "Métro 9", "RER A", "Bus 20". */
    val displayName: String
        get() = when (mode) {
            TransitMode.metro -> tr("Métro %@", code)
            TransitMode.rer -> tr("RER %@", code)
            TransitMode.tram -> if (code.uppercase().startsWith("T")) tr("Tram %@", code) else tr("Tram T%@", code)
            TransitMode.bus ->
                if (modeName.contains("noctilien", ignoreCase = true)) tr("Noctilien %@", code) else tr("Bus %@", code)
            else -> {
                // Navettes (CDGVAL, Orlyval…) : le code se suffit, le nom du mode le répète souvent.
                val codeWords = code.words().toSet()
                if (codeWords.isNotEmpty() && modeName.words().toSet().containsAll(codeWords)) code
                else "$modeName $code".trim()
            }
        }

    /** Direction sans la commune entre parenthèses : "Pont de Sèvres". */
    val shortDirection: String
        get() {
            val index = direction.indexOf(" (")
            return if (index < 0) direction else direction.substring(0, index)
        }
}

/** Une entrée ou une sortie de gare : « Grande Arche », sortie 1, à 69 m du quai. */
@Serializable
data class StationAccess(
    val name: String,
    /** Le numéro affiché dans la gare (« 1 »), s'il existe. */
    val code: String?,
    val coordinate: Coordinate?,
    /** Longueur du cheminement entre le quai et cet accès (m). */
    val length: Double?,
) {
    /** « sortie 1 « Grande Arche » », « sortie « Grande Arche » ». */
    fun label(noun: String): String {
        val number = code?.let { if (it.isEmpty()) null else " $it" } ?: ""
        return "$noun$number « $name »"
    }
}

@Serializable
data class StopTime(
    val id: String,
    val name: String,
    val coordinate: Coordinate?,
    val arrival: Date,
    val departure: Date,
    val baseDeparture: Date? = null,
    val baseArrival: Date? = null,
) {
    /** Décale les heures prévues sans toucher aux horaires théoriques (retard en temps réel). */
    fun retimed(by: TimeInterval) = copy(arrival = arrival + by, departure = departure + by)

    /** Retard en secondes par rapport à l'horaire prévu. */
    val delay: TimeInterval get() = baseDeparture?.let { departure.timeIntervalSince(it) } ?: 0.0
}

@Serializable
data class Leg(
    val id: String,
    val kind: Kind,
    val departure: Date,
    val arrival: Date,
    val from: Place?,
    val to: Place?,
    val line: LineInfo? = null,
    val stops: List<StopTime> = emptyList(),
    val path: List<Coordinate> = emptyList(),
    val instructions: List<String> = emptyList(),
    val isRealtime: Boolean = false,
    /** Identifiant Navitia de la rame (« vehicle_journey:… »), pour la retrouver sans erreur parmi les passages. */
    val vehicleJourneyID: String? = null,
    /** Numéro du train (RER, Transilien), quand Navitia le donne. */
    val tripName: String? = null,
    /** Heures corrigées d'après le GPS d'un voyageur à bord de ce véhicule (heure de sa position), sinon nil. */
    val observedAt: Date? = null,
    /** Affluence à bord signalée par un voyageur (moins d'un quart d'heure), sinon nil. */
    val crowding: CrowdLevel? = null,
    /** Marche : l'entrée (avant une ligne) ou la sortie (après) de gare par où passe l'itinéraire. */
    val access: StationAccess? = null,
    /** Ponctualité habituelle de cette ligne à l'arrêt de montée, à cette heure (mesurée par le serveur), sinon nil. */
    val reliability: Reliability? = null,
) {
    @Serializable
    enum class Kind { walk, transit, transfer, wait }

    val duration: TimeInterval get() = arrival.timeIntervalSince(departure)

    /** Point de montée : le premier arrêt de la section en transport. */
    val boardingStop: StopTime? get() = stops.firstOrNull()
    val alightingStop: StopTime? get() = stops.lastOrNull()

    fun shifted(by: TimeInterval): Leg = copy(
        departure = departure + by,
        arrival = arrival + by,
        stops = stops.map { s ->
            s.copy(
                arrival = s.arrival + by,
                departure = s.departure + by,
                baseDeparture = s.baseDeparture?.let { it + by },
                baseArrival = s.baseArrival?.let { it + by },
            )
        },
    )

    /** Retard en temps réel : décale la section à partir de l'arrêt `fromStop`, horaires théoriques inchangés. */
    fun retimed(by: TimeInterval, fromStop: Int = 0): Leg = copy(
        departure = if (fromStop == 0) departure + by else departure,
        arrival = arrival + by,
        stops = stops.mapIndexed { index, stop -> if (index >= fromStop) stop.retimed(by) else stop },
    )
}

@Serializable
data class Journey(
    val id: String,
    val departure: Date,
    val arrival: Date,
    val transfers: Int,
    val walkingDuration: TimeInterval,
    val fareCents: Int?,
    val status: String?,
    val legs: List<Leg>,
) {
    val duration: TimeInterval get() = arrival.timeIntervalSince(departure)
    val transitLegs: List<Leg> get() = legs.filter { it.kind == Leg.Kind.transit }
    val lines: List<LineInfo> get() = transitLegs.mapNotNull { it.line }

    /** Sections visibles : on retire les marches de zéro seconde. */
    val meaningfulLegs: List<Leg> get() = legs.filter { it.kind == Leg.Kind.transit || it.duration >= 30 }

    /** Un trajet entièrement à pied n'est proposé que s'il reste raisonnable (40 min max). */
    val isWorthShowing: Boolean
        get() {
            if (transitLegs.isNotEmpty()) return true
            return duration > 0 && duration <= 40 * 60
        }

    val origin: Place? get() = legs.firstOrNull()?.from
    val destination: Place? get() = legs.lastOrNull()?.to

    /** Décale tout le trajet (utilisé par le mode démo). */
    fun shifted(by: TimeInterval) =
        copy(departure = departure + by, arrival = arrival + by, legs = legs.map { it.shifted(by) })
}

@Serializable
enum class TrafficLevel(val raw: Int) {
    normal(0), disrupted(1), blocked(2);
}

@Serializable
data class LineStatus(val line: LineInfo, val level: TrafficLevel, val messages: List<String>) {
    val id: String get() = line.id ?: "${line.mode.name}-${line.code}"
}

@Serializable
data class Departure(
    val time: Date,
    val baseTime: Date?,
    val direction: String,
    val line: LineInfo,
    val stopPointID: String?,
    val isRealtime: Boolean,
    /** Voie ou quai annoncé en temps réel (surtout pour les trains SNCF et RER). */
    val platform: String? = null,
    /** Code de mission du RER ou du train (ex. « ZEMA »). */
    val mission: String? = null,
    /** La rame (identifiant Navitia), pour la reconnaître à coup sûr. */
    val vehicleJourneyID: String? = null,
    /** Numéro du train, quand il est connu. */
    val tripName: String? = null,
    /** Heure corrigée d'après le GPS d'un voyageur à bord de ce véhicule (heure de sa position), sinon nil. */
    val observedAt: Date? = null,
    /** Affluence à bord signalée par un voyageur (moins d'un quart d'heure), sinon nil. */
    val crowding: CrowdLevel? = null,
) {
    val id: String get() = "${stopPointID ?: ""}-$direction-${time.seconds}"
}
