package com.anthoff.ligne.core

import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import kotlin.math.pow

/** Dates Navitia : "20261128T085756", toujours à l'heure de Paris. */
object NavitiaDate {
    val timeZone = PARIS
    private val formatter: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss")

    fun parse(value: String?): Date? {
        if (value == null) return null
        return try {
            Date.of(LocalDateTime.parse(value, formatter).atZone(timeZone).toInstant())
        } catch (_: Exception) {
            null
        }
    }

    fun format(date: Date): String = LocalDateTime.ofInstant(date.instant, timeZone).format(formatter)
}

object NavitiaMapper {
    fun place(p: NPlace): Place = when (p.embeddedType) {
        "stop_area" -> Place(p.id, p.stopArea?.name ?: p.name, p.name, Place.Kind.stopArea, p.stopArea?.coord?.coordinate)
        "stop_point" -> Place(p.id, p.stopPoint?.name ?: p.name, p.name, Place.Kind.stopPoint, p.stopPoint?.coord?.coordinate)
        "address" -> Place(p.id, p.name, p.address?.label ?: p.name, Place.Kind.address, p.address?.coord?.coordinate)
        "poi" -> Place(p.id, p.name, p.poi?.label ?: p.name, Place.Kind.poi, p.poi?.coord?.coordinate)
        "administrative_region" -> Place(p.id, p.name, p.name, Place.Kind.city, p.administrativeRegion?.coord?.coordinate)
        else -> Place(p.id, p.name, kind = Place.Kind.other, coordinate = null)
    }

    fun line(d: NDisplayInformations, lineID: String?): LineInfo {
        val code = d.code ?: d.label ?: d.name ?: "?"
        val mode = TransitMode.of(d.commercialMode, d.physicalMode)
        val color = normalizedHex(d.color) ?: "8A93A3"
        return LineInfo(
            id = lineID,
            code = code,
            mode = mode,
            modeName = d.commercialMode ?: d.physicalMode ?: "",
            colorHex = color,
            textColorHex = normalizedHex(d.textColor) ?: ColorMath.readableTextHex(color),
            direction = d.direction ?: d.headsign ?: "",
            headsign = d.headsign,
            network = d.network,
        )
    }

    fun stop(s: NStopDateTime): StopTime? {
        val arrival = NavitiaDate.parse(s.arrivalDateTime ?: s.departureDateTime) ?: return null
        val departure = NavitiaDate.parse(s.departureDateTime ?: s.arrivalDateTime) ?: return null
        return StopTime(
            id = s.stopPoint.id,
            name = s.stopPoint.name,
            coordinate = s.stopPoint.coord?.coordinate,
            arrival = arrival,
            departure = departure,
            baseDeparture = NavitiaDate.parse(s.baseDepartureDateTime),
            baseArrival = NavitiaDate.parse(s.baseArrivalDateTime),
        )
    }

    fun leg(s: NSection, index: Int): Leg? {
        val departure = NavitiaDate.parse(s.departureDateTime) ?: return null
        val arrival = NavitiaDate.parse(s.arrivalDateTime) ?: return null
        val kind = when (s.type) {
            "public_transport", "on_demand_transport" -> Leg.Kind.transit
            "transfer" -> Leg.Kind.transfer
            "waiting" -> Leg.Kind.wait
            "street_network", "crow_fly", "park", "leave_parking" -> Leg.Kind.walk
            else -> return null
        }
        val lineID = s.links?.firstOrNull { it.type == "line" }?.id
        val rawPath = (s.geojson?.coordinates ?: emptyList()).mapNotNull { pair ->
            if (pair.size < 2) null else Coordinate(latitude = pair[1], longitude = pair[0])
        }
        val stops = (s.stopDateTimes ?: emptyList()).mapNotNull(::stop)
        val mode = s.displayInformations?.let { TransitMode.of(it.commercialMode, it.physicalMode) }
        val path = if (kind == Leg.Kind.transit && mode == TransitMode.bus) {
            // Bus : le tracé PRIM suit déjà les rues ; le nettoyage pensé pour les voies ferrées l'abîmerait.
            if (rawPath.size >= 2) rawPath else stops.mapNotNull { it.coordinate }
        } else if (kind == Leg.Kind.transit) {
            PathCleaner.clean(rawPath, stops.mapNotNull { it.coordinate })
        } else {
            rawPath
        }
        var leg = Leg(
            id = s.id ?: "section-$index",
            kind = kind,
            departure = departure,
            arrival = arrival,
            from = s.from?.let(::place),
            to = s.to?.let(::place),
            line = if (kind == Leg.Kind.transit) s.displayInformations?.let { line(it, lineID) } else null,
            stops = stops,
            path = path,
            instructions = (s.path ?: emptyList()).mapNotNull { it.instruction }.filter { it.isNotEmpty() },
            isRealtime = s.dataFreshness == "realtime" || s.dataFreshness == "adapted_schedule",
            vehicleJourneyID = if (kind == Leg.Kind.transit) vehicleJourney(s.links) else null,
            tripName = if (kind == Leg.Kind.transit) s.displayInformations?.tripShortName.nonEmpty() else null,
        )
        // La marche passe par une entrée ou une sortie de gare précise : PRIM la choisit au plus près.
        val via = s.vias?.firstOrNull()
        val name = (via?.accessPoint?.name ?: via?.name).nonEmpty()
        if (kind == Leg.Kind.walk && via != null && name != null) {
            leg = leg.copy(
                access = StationAccess(
                    name = name,
                    code = via.accessPoint?.accessPointCode.nonEmpty(),
                    coordinate = via.accessPoint?.coord?.coordinate,
                    length = via.length?.toDouble(),
                ),
            )
        }
        return leg
    }

    fun journey(j: NJourney, index: Int): Journey? {
        val departure = NavitiaDate.parse(j.departureDateTime) ?: return null
        val arrival = NavitiaDate.parse(j.arrivalDateTime) ?: return null
        val legs = j.sections.mapIndexedNotNull { i, s -> leg(s, i) }
        var fare: Int? = null
        val total = j.fare?.total
        val value = total?.value?.toDoubleOrNull()
        if (j.fare?.found == true && total != null && value != null) {
            fare = if (total.currency == "centime") value.roundToIntSwift() else (value * 100).roundToIntSwift()
        }
        return Journey(
            id = "${j.departureDateTime}-${j.arrivalDateTime}-$index",
            departure = departure,
            arrival = arrival,
            transfers = j.nbTransfers ?: maxOf(0, legs.count { it.kind == Leg.Kind.transit } - 1),
            walkingDuration = (j.durations?.walking ?: 0).toDouble(),
            fareCents = fare,
            status = if (j.status?.isEmpty() == true) null else j.status,
            legs = legs,
        )
    }

    fun arrival(a: NArrival): Departure? {
        val time = NavitiaDate.parse(a.stopDateTime.arrivalDateTime ?: a.stopDateTime.departureDateTime) ?: return null
        val info = line(a.displayInformations, a.route?.line?.id)
        return Departure(
            time = time,
            baseTime = NavitiaDate.parse(a.stopDateTime.baseArrivalDateTime ?: a.stopDateTime.baseDepartureDateTime),
            direction = info.shortDirection,
            line = info,
            stopPointID = a.stopPoint?.id,
            isRealtime = a.stopDateTime.dataFreshness == "realtime" || a.stopDateTime.dataFreshness == "adapted_schedule",
            vehicleJourneyID = vehicleJourney(a.links),
            tripName = a.displayInformations.tripShortName.nonEmpty(),
        )
    }

    fun departure(d: NDeparture): Departure? {
        val time = NavitiaDate.parse(d.stopDateTime.departureDateTime) ?: return null
        val info = line(d.displayInformations, d.route?.line?.id)
        return Departure(
            time = time,
            baseTime = NavitiaDate.parse(d.stopDateTime.baseDepartureDateTime),
            direction = info.shortDirection,
            line = info,
            stopPointID = d.stopPoint?.id,
            isRealtime = d.stopDateTime.dataFreshness == "realtime" || d.stopDateTime.dataFreshness == "adapted_schedule",
            vehicleJourneyID = vehicleJourney(d.links),
            tripName = d.displayInformations.tripShortName.nonEmpty(),
        )
    }

    fun vehicleJourney(links: List<NLink>?): String? = links?.firstOrNull { it.type == "vehicle_journey" }?.id

    /**
     * État de chaque ligne : seules les perturbations actives au niveau de la ligne comptent (les pannes d'ascenseur
     * par station sont rattachées aux arrêts, pas à la ligne).
     */
    fun statuses(response: NLinesResponse, mode: TransitMode): List<LineStatus> {
        val disruptions = LinkedHashMap<String, NDisruption>()
        for (d in response.disruptions ?: emptyList()) disruptions.putIfAbsent(d.id, d)
        return (response.lines ?: emptyList()).map { raw ->
            val active = (raw.links ?: emptyList())
                .filter { it.type == "disruption" }
                .mapNotNull { link -> link.id?.let { disruptions[it] } }
                .filter { it.status == "active" }
            val worst = active.map { level(it.severity?.effect) }.maxByOrNull { it.raw } ?: TrafficLevel.normal
            val seen = HashSet<String>()
            val messages = active.mapNotNull { title(it) }.filter { seen.add(it) }
            val color = normalizedHex(raw.color) ?: "8A93A3"
            val parsedMode = TransitMode.of(raw.commercialMode?.name)
            val info = LineInfo(
                id = raw.id,
                code = raw.code ?: raw.name ?: "?",
                mode = if (parsedMode == TransitMode.other) mode else parsedMode,
                modeName = raw.commercialMode?.name ?: "",
                colorHex = color,
                textColorHex = normalizedHex(raw.textColor) ?: ColorMath.readableTextHex(color),
                direction = "",
            )
            LineStatus(info, worst, messages)
        }
    }

    fun level(effect: String?): TrafficLevel = when (effect) {
        "NO_SERVICE" -> TrafficLevel.blocked
        null, "UNKNOWN_EFFECT", "OTHER_EFFECT", "ADDITIONAL_SERVICE" -> TrafficLevel.normal
        else -> TrafficLevel.disrupted
    }

    /** Le canal "titre" contient un résumé court ; sinon on prend le premier texte, sans HTML. */
    fun title(disruption: NDisruption): String? {
        val messages = disruption.messages ?: emptyList()
        val chosen = messages.firstOrNull { it.channel?.name?.lowercase() == "titre" }
            ?: messages.firstOrNull { it.channel?.contentType == "text/plain" }
            ?: messages.firstOrNull()
        val text = chosen?.text ?: return null
        val stripped = text.replace(Regex("<[^>]+>"), " ")
            .replace("&nbsp;", " ")
            .replace(Regex("\\s+"), " ")
            .trim()
        return stripped.ifEmpty { null }
    }

    fun normalizedHex(value: String?): String? {
        var hex = value?.trim() ?: return null
        if (hex.isEmpty()) return null
        if (hex.startsWith("#")) hex = hex.substring(1)
        if (hex.length != 6 || !hex.all { it.isDigit() || it.lowercaseChar() in 'a'..'f' }) return null
        return hex.uppercase()
    }
}

object ColorMath {
    data class RGB(val r: Double, val g: Double, val b: Double)

    /** Composantes RVB entre 0 et 1 d'une couleur "RRGGBB". */
    fun rgb(hex: String): RGB {
        val clean = if (hex.startsWith("#")) hex.substring(1) else hex
        val value = if (clean.length == 6) clean.toLongOrNull(16) else null
        if (value == null) return RGB(0.5, 0.5, 0.5)
        return RGB(((value shr 16) and 0xFF) / 255.0, ((value shr 8) and 0xFF) / 255.0, (value and 0xFF) / 255.0)
    }

    fun luminance(hex: String): Double {
        fun channel(c: Double) = if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        val (r, g, b) = rgb(hex)
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    fun readableTextHex(background: String): String = if (luminance(background) > 0.35) "141414" else "FFFFFF"
}
