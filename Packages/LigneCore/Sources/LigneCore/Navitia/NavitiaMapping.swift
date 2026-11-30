import Foundation

/// Dates Navitia : "20261128T085756", toujours à l'heure de Paris.
public enum NavitiaDate {
    public static let timeZone = TimeZone(identifier: "Europe/Paris")!

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f
    }()

    private static let lock = NSLock()

    public static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        lock.lock(); defer { lock.unlock() }
        return formatter.date(from: value)
    }

    public static func format(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return formatter.string(from: date)
    }
}

enum NavitiaMapper {
    static func place(_ p: NPlace) -> Place {
        switch p.embeddedType {
        case "stop_area":
            return Place(id: p.id, name: p.stopArea?.name ?? p.name, label: p.name, kind: .stopArea, coordinate: p.stopArea?.coord?.coordinate)
        case "stop_point":
            return Place(id: p.id, name: p.stopPoint?.name ?? p.name, label: p.name, kind: .stopPoint, coordinate: p.stopPoint?.coord?.coordinate)
        case "address":
            return Place(id: p.id, name: p.name, label: p.address?.label ?? p.name, kind: .address, coordinate: p.address?.coord?.coordinate)
        case "poi":
            return Place(id: p.id, name: p.name, label: p.poi?.label ?? p.name, kind: .poi, coordinate: p.poi?.coord?.coordinate)
        case "administrative_region":
            return Place(id: p.id, name: p.name, label: p.name, kind: .city, coordinate: p.administrativeRegion?.coord?.coordinate)
        default:
            return Place(id: p.id, name: p.name, kind: .other, coordinate: nil)
        }
    }

    static func line(_ d: NDisplayInformations, lineID: String?) -> LineInfo {
        let code = d.code ?? d.label ?? d.name ?? "?"
        let mode = TransitMode(commercialMode: d.commercialMode, physicalMode: d.physicalMode)
        let color = normalizedHex(d.color) ?? "8A93A3"
        return LineInfo(
            id: lineID,
            code: code,
            mode: mode,
            modeName: d.commercialMode ?? d.physicalMode ?? "",
            colorHex: color,
            textColorHex: normalizedHex(d.textColor) ?? ColorMath.readableTextHex(on: color),
            direction: d.direction ?? d.headsign ?? "",
            headsign: d.headsign,
            network: d.network
        )
    }

    static func stop(_ s: NStopDateTime) -> StopTime? {
        guard let arrival = NavitiaDate.parse(s.arrivalDateTime ?? s.departureDateTime),
              let departure = NavitiaDate.parse(s.departureDateTime ?? s.arrivalDateTime) else { return nil }
        return StopTime(
            id: s.stopPoint.id,
            name: s.stopPoint.name,
            coordinate: s.stopPoint.coord?.coordinate,
            arrival: arrival,
            departure: departure,
            baseDeparture: NavitiaDate.parse(s.baseDepartureDateTime),
            baseArrival: NavitiaDate.parse(s.baseArrivalDateTime)
        )
    }

    static func leg(_ s: NSection, index: Int) -> Leg? {
        guard let departure = NavitiaDate.parse(s.departureDateTime),
              let arrival = NavitiaDate.parse(s.arrivalDateTime) else { return nil }
        let kind: Leg.Kind
        switch s.type {
        case "public_transport", "on_demand_transport": kind = .transit
        case "transfer": kind = .transfer
        case "waiting": kind = .wait
        case "street_network", "crow_fly", "park", "leave_parking": kind = .walk
        default: return nil
        }
        let lineID = s.links?.first(where: { $0.type == "line" })?.id
        let rawPath = (s.geojson?.coordinates ?? []).compactMap { pair -> Coordinate? in
            guard pair.count >= 2 else { return nil }
            return Coordinate(latitude: pair[1], longitude: pair[0])
        }
        let stops = (s.stopDateTimes ?? []).compactMap(stop)
        let mode = s.displayInformations.map { TransitMode(commercialMode: $0.commercialMode, physicalMode: $0.physicalMode) }
        let path: [Coordinate]
        if kind == .transit && mode == .bus {
            // Bus : le tracé PRIM suit déjà les rues ; le nettoyage pensé pour les voies ferrées l'abîmerait.
            path = rawPath.count >= 2 ? rawPath : stops.compactMap(\.coordinate)
        } else if kind == .transit {
            path = PathCleaner.clean(path: rawPath, stops: stops.compactMap(\.coordinate))
        } else {
            path = rawPath
        }
        var leg = Leg(
            id: s.id ?? "section-\(index)",
            kind: kind,
            departure: departure,
            arrival: arrival,
            from: s.from.map(place),
            to: s.to.map(place),
            line: kind == .transit ? s.displayInformations.map { line($0, lineID: lineID) } : nil,
            stops: stops,
            path: path,
            instructions: (s.path ?? []).compactMap(\.instruction).filter { !$0.isEmpty },
            isRealtime: s.dataFreshness == "realtime" || s.dataFreshness == "adapted_schedule",
            vehicleJourneyID: kind == .transit ? vehicleJourney(in: s.links) : nil,
            tripName: kind == .transit ? nonEmpty(s.displayInformations?.tripShortName) : nil
        )
        // La marche passe par une entrée ou une sortie de gare précise : PRIM la choisit au plus près.
        if kind == .walk, let via = s.vias?.first, let name = nonEmpty(via.accessPoint?.name ?? via.name) {
            leg.access = StationAccess(name: name, code: nonEmpty(via.accessPoint?.accessPointCode),
                                       coordinate: via.accessPoint?.coord?.coordinate, length: via.length.map(Double.init))
        }
        return leg
    }

    static func journey(_ j: NJourney, index: Int) -> Journey? {
        guard let departure = NavitiaDate.parse(j.departureDateTime),
              let arrival = NavitiaDate.parse(j.arrivalDateTime) else { return nil }
        let legs = j.sections.enumerated().compactMap { leg($0.element, index: $0.offset) }
        var fare: Int?
        if j.fare?.found == true, let total = j.fare?.total, let value = total.value.flatMap(Double.init) {
            fare = total.currency == "centime" ? Int(value.rounded()) : Int((value * 100).rounded())
        }
        return Journey(
            id: "\(j.departureDateTime)-\(j.arrivalDateTime)-\(index)",
            departure: departure,
            arrival: arrival,
            transfers: j.nbTransfers ?? max(0, legs.filter { $0.kind == .transit }.count - 1),
            walkingDuration: TimeInterval(j.durations?.walking ?? 0),
            fareCents: fare,
            status: j.status?.isEmpty == true ? nil : j.status,
            legs: legs
        )
    }

    static func arrival(_ a: NArrival) -> Departure? {
        guard let time = NavitiaDate.parse(a.stopDateTime.arrivalDateTime ?? a.stopDateTime.departureDateTime) else { return nil }
        let info = line(a.displayInformations, lineID: a.route?.line?.id)
        return Departure(
            time: time,
            baseTime: NavitiaDate.parse(a.stopDateTime.baseArrivalDateTime ?? a.stopDateTime.baseDepartureDateTime),
            direction: info.shortDirection,
            line: info,
            stopPointID: a.stopPoint?.id,
            isRealtime: a.stopDateTime.dataFreshness == "realtime" || a.stopDateTime.dataFreshness == "adapted_schedule",
            vehicleJourneyID: vehicleJourney(in: a.links),
            tripName: nonEmpty(a.displayInformations.tripShortName)
        )
    }

    static func departure(_ d: NDeparture) -> Departure? {
        guard let time = NavitiaDate.parse(d.stopDateTime.departureDateTime) else { return nil }
        let info = line(d.displayInformations, lineID: d.route?.line?.id)
        return Departure(
            time: time,
            baseTime: NavitiaDate.parse(d.stopDateTime.baseDepartureDateTime),
            direction: info.shortDirection,
            line: info,
            stopPointID: d.stopPoint?.id,
            isRealtime: d.stopDateTime.dataFreshness == "realtime" || d.stopDateTime.dataFreshness == "adapted_schedule",
            vehicleJourneyID: vehicleJourney(in: d.links),
            tripName: nonEmpty(d.displayInformations.tripShortName)
        )
    }

    static func vehicleJourney(in links: [NLink]?) -> String? {
        links?.first(where: { $0.type == "vehicle_journey" })?.id
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }

    /// État de chaque ligne : seules les perturbations actives au niveau de la ligne comptent
    /// (les pannes d'ascenseur par station sont rattachées aux arrêts, pas à la ligne).
    static func statuses(_ response: NLinesResponse, mode: TransitMode) -> [LineStatus] {
        let disruptions = Dictionary((response.disruptions ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (response.lines ?? []).map { raw in
            let active = (raw.links ?? [])
                .filter { $0.type == "disruption" }
                .compactMap { $0.id.flatMap { disruptions[$0] } }
                .filter { $0.status == "active" }
            let worst = active.map { NavitiaMapper.level(for: $0.severity?.effect) }.max() ?? .normal
            var seen = Set<String>()
            let messages = active.compactMap { NavitiaMapper.title(of: $0) }.filter { seen.insert($0).inserted }
            let color = normalizedHex(raw.color) ?? "8A93A3"
            let parsedMode = TransitMode(commercialMode: raw.commercialMode?.name)
            let info = LineInfo(
                id: raw.id,
                code: raw.code ?? raw.name ?? "?",
                mode: parsedMode == .other ? mode : parsedMode,
                modeName: raw.commercialMode?.name ?? "",
                colorHex: color,
                textColorHex: normalizedHex(raw.textColor) ?? ColorMath.readableTextHex(on: color),
                direction: ""
            )
            return LineStatus(line: info, level: worst, messages: messages)
        }
    }

    static func level(for effect: String?) -> TrafficLevel {
        switch effect {
        case "NO_SERVICE": return .blocked
        case nil, "UNKNOWN_EFFECT", "OTHER_EFFECT", "ADDITIONAL_SERVICE": return .normal
        default: return .disrupted
        }
    }

    /// Le canal "titre" contient un résumé court ; sinon on prend le premier texte, sans HTML.
    static func title(of disruption: NDisruption) -> String? {
        let messages = disruption.messages ?? []
        let chosen = messages.first(where: { $0.channel?.name?.lowercased() == "titre" })
            ?? messages.first(where: { $0.channel?.contentType == "text/plain" })
            ?? messages.first
        guard let text = chosen?.text else { return nil }
        let stripped = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    static func normalizedHex(_ value: String?) -> String? {
        guard var hex = value?.trimmingCharacters(in: .whitespaces), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex.uppercased()
    }
}

public enum ColorMath {
    /// Composantes RVB entre 0 et 1 d'une couleur "RRGGBB".
    public static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard clean.count == 6, let value = UInt32(clean, radix: 16) else { return (0.5, 0.5, 0.5) }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    public static func luminance(_ hex: String) -> Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let (r, g, b) = rgb(hex)
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    public static func readableTextHex(on background: String) -> String {
        luminance(background) > 0.35 ? "141414" : "FFFFFF"
    }
}
