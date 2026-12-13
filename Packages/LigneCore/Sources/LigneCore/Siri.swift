import Foundation

// API « Prochains passages » de PRIM (SIRI Lite, stop-monitoring).
// Elle complète Navitia avec la voie annoncée et le code de mission des trains.
// Format documenté par IDFM : Siri › ServiceDelivery › StopMonitoringDelivery[] › MonitoredStopVisit[].

/// Texte SIRI : `{"value": "…"}`, `[{"value": "…"}]` ou simple chaîne selon les champs.
struct SiriText: Decodable {
    let text: String?

    private struct Wrapped: Decodable { let value: String? }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let wrapped = try? container.decode(Wrapped.self) {
            text = wrapped.value
        } else if let list = try? container.decode([Wrapped].self) {
            text = list.compactMap(\.value).first
        } else if let plain = try? container.decode(String.self) {
            text = plain
        } else {
            text = nil
        }
    }
}

struct SiriCall: Decodable {
    let aimedDepartureTime: String?
    let expectedDepartureTime: String?
    let aimedArrivalTime: String?
    let expectedArrivalTime: String?
    let departurePlatformName: SiriText?
    let arrivalPlatformName: SiriText?
    let destinationDisplay: SiriText?

    enum CodingKeys: String, CodingKey {
        case aimedDepartureTime = "AimedDepartureTime"
        case expectedDepartureTime = "ExpectedDepartureTime"
        case aimedArrivalTime = "AimedArrivalTime"
        case expectedArrivalTime = "ExpectedArrivalTime"
        case departurePlatformName = "DeparturePlatformName"
        case arrivalPlatformName = "ArrivalPlatformName"
        case destinationDisplay = "DestinationDisplay"
    }
}

struct SiriTrainNumbers: Decodable {
    let trainNumberRef: [SiriText]?
    enum CodingKeys: String, CodingKey { case trainNumberRef = "TrainNumberRef" }
}

struct SiriJourney: Decodable {
    let lineRef: SiriText?
    let destinationName: SiriText?
    let directionName: SiriText?
    let journeyNote: SiriText?
    let vehicleJourneyName: SiriText?
    let trainNumbers: SiriTrainNumbers?
    let monitoredCall: SiriCall?

    enum CodingKeys: String, CodingKey {
        case lineRef = "LineRef"
        case destinationName = "DestinationName"
        case directionName = "DirectionName"
        case journeyNote = "JourneyNote"
        case vehicleJourneyName = "VehicleJourneyName"
        case trainNumbers = "TrainNumbers"
        case monitoredCall = "MonitoredCall"
    }

    /// Le numéro de la rame, écrit comme le Calculateur (`trip_short_name`) : « NEGE44 » (RER A),
    /// « 155816-155817 » (RER D), « 142468 » (Transilien). Vérifié sur 53 trains sur 54 en heure de pointe.
    var tripName: String? {
        if let name = vehicleJourneyName?.text?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        let numbers = (trainNumbers?.trainNumberRef ?? []).compactMap(\.text).filter { !$0.isEmpty }
        return numbers.isEmpty ? nil : numbers.joined(separator: "-")
    }
}

struct SiriVisit: Decodable {
    let monitoringRef: SiriText?
    let monitoredVehicleJourney: SiriJourney?
    enum CodingKeys: String, CodingKey {
        case monitoringRef = "MonitoringRef"
        case monitoredVehicleJourney = "MonitoredVehicleJourney"
    }
}

struct SiriDelivery: Decodable {
    let monitoredStopVisit: [SiriVisit]?
    enum CodingKeys: String, CodingKey { case monitoredStopVisit = "MonitoredStopVisit" }
}

struct SiriServiceDelivery: Decodable {
    let stopMonitoringDelivery: [SiriDelivery]?
    enum CodingKeys: String, CodingKey { case stopMonitoringDelivery = "StopMonitoringDelivery" }
}

struct SiriBody: Decodable {
    let serviceDelivery: SiriServiceDelivery?
    enum CodingKeys: String, CodingKey { case serviceDelivery = "ServiceDelivery" }
}

struct SiriEnvelope: Decodable {
    let siri: SiriBody?
    enum CodingKeys: String, CodingKey { case siri = "Siri" }
}

public enum Siri {
    /// "stop_point:IDFM:473924" → "STIF:StopPoint:Q:473924:" (quai) ; les gares RER et trains, que le Calculateur
    /// désigne par leur zone d'arrêt : "stop_point:IDFM:monomodalStopPlace:45739" → "STIF:StopArea:SP:45739:".
    public static func monitoringRef(for stopPointID: String) -> String? {
        let parts = stopPointID.split(separator: ":")
        guard parts.count >= 3, parts[0] == "stop_point", parts[1] == "IDFM",
              let number = parts.last, !number.isEmpty, number.allSatisfy(\.isNumber) else { return nil }
        if parts.count == 3 { return "STIF:StopPoint:Q:\(number):" }
        if parts.count == 4, parts[2] == "monomodalStopPlace" { return "STIF:StopArea:SP:\(number):" }
        return nil
    }

    /// "line:IDFM:C01742" → "STIF:Line::C01742:" (pour que le relais ne renvoie que cette ligne).
    public static func lineRef(for lineID: String?) -> String? {
        guard let lineID, let range = lineID.range(of: "C[0-9]{5}$", options: .regularExpression) else { return nil }
        return "STIF:Line::\(lineID[range]):"
    }

    /// "STIF:StopPoint:Q:473924:" → "stop_point:IDFM:473924"
    static func stopPointID(from ref: String?) -> String? {
        guard let ref, let range = ref.range(of: "StopPoint:Q:[0-9]+", options: .regularExpression) else { return nil }
        return "stop_point:IDFM:\(ref[range].split(separator: ":").last ?? "")"
    }

    /// La destination à afficher et une variante pour reconnaître la direction. Les exploitants n'écrivent
    /// pas pareil : « Château de Vincennes » et « Chat.vincennes » (RATP), « Gare de Saint-Ge » tronqué et
    /// « Gare de Saint-Germain » (bus de banlieue). La plus longue des deux est la plus lisible.
    static func destinations(_ journey: SiriJourney, _ call: SiriCall?) -> (main: String, other: String?) {
        let generic: Set<String> = ["aller", "retour", "a", "r"]
        let candidates = [journey.destinationName?.text, call?.destinationDisplay?.text, journey.directionName?.text]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !generic.contains($0.lowercased()) }
        guard let main = candidates.prefix(2).max(by: { $0.count < $1.count }) ?? candidates.first else { return ("", nil) }
        return (main, candidates.first { $0 != main })
    }

    /// Passages d'une ligne à un quai, pour suivre une rame (métro, tram, navettes). Les lignes RATP n'y
    /// donnent que l'heure estimée, sans l'heure prévue : la rame se reconnaît à son heure (la plus proche
    /// de l'estimation) et à sa direction, comme le fait déjà l'app pour ces lignes.
    static func passages(_ envelope: SiriEnvelope, line: LineInfo, arrivals: Bool) -> [Departure] {
        visits(envelope).compactMap { visit -> Departure? in
            guard let journey = visit.monitoredVehicleJourney, let call = journey.monitoredCall,
                  let id = lineID(from: journey.lineRef?.text), id == line.id else { return nil }
            let expected = arrivals
                ? date(call.expectedArrivalTime) ?? date(call.expectedDepartureTime)
                : date(call.expectedDepartureTime) ?? date(call.expectedArrivalTime)
            let aimed = arrivals
                ? date(call.aimedArrivalTime) ?? date(call.aimedDepartureTime)
                : date(call.aimedDepartureTime) ?? date(call.aimedArrivalTime)
            guard let time = expected ?? aimed else { return nil }
            let destination = destinations(journey, call)
            var info = line
            info.direction = destination.main.isEmpty ? line.direction : destination.main
            info.headsign = destination.other
            let note = journey.journeyNote?.text
            let platform = (arrivals ? call.arrivalPlatformName?.text ?? call.departurePlatformName?.text
                                     : call.departurePlatformName?.text ?? call.arrivalPlatformName?.text)?
                .trimmingCharacters(in: .whitespaces)
            return Departure(time: time, baseTime: aimed, direction: info.direction, line: info,
                             stopPointID: stopPointID(from: visit.monitoringRef?.text), isRealtime: expected != nil,
                             platform: platform.flatMap { ["", "-", "unknown"].contains($0.lowercased()) ? nil : $0 },
                             mission: note.flatMap { $0.range(of: "^[A-Z]{4}$", options: .regularExpression) != nil ? $0 : nil },
                             tripName: journey.tripName)
        }
        .sorted { $0.time < $1.time }
    }

    static func visits(_ envelope: SiriEnvelope) -> [SiriVisit] {
        envelope.siri?.serviceDelivery?.stopMonitoringDelivery?.flatMap { $0.monitoredStopVisit ?? [] } ?? []
    }

    /// "STIF:Line::C01742:" → "line:IDFM:C01742"
    static func lineID(from ref: String?) -> String? {
        guard let ref, let range = ref.range(of: "C[0-9]{5}", options: .regularExpression) else { return nil }
        return "line:IDFM:\(ref[range])"
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return isoFractional.date(from: value) ?? iso.date(from: value)
    }

    static func departures(_ envelope: SiriEnvelope) -> [Departure] {
        visits(envelope).compactMap { visit -> Departure? in
            guard let journey = visit.monitoredVehicleJourney, let call = journey.monitoredCall,
                  let time = date(call.expectedDepartureTime) ?? date(call.aimedDepartureTime)
                    ?? date(call.expectedArrivalTime) ?? date(call.aimedArrivalTime) else { return nil }
            let direction = destinations(journey, call).main
            let note = journey.journeyNote?.text ?? journey.vehicleJourneyName?.text
            let mission = note.flatMap { $0.range(of: "^[A-Z]{4}$", options: .regularExpression) != nil ? $0 : nil }
            let platform = (call.departurePlatformName?.text ?? call.arrivalPlatformName?.text)?
                .trimmingCharacters(in: .whitespaces)
            return Departure(
                time: time,
                baseTime: date(call.aimedDepartureTime) ?? date(call.aimedArrivalTime),
                direction: direction,
                line: LineInfo(id: lineID(from: journey.lineRef?.text), code: "", mode: .other, modeName: "",
                               colorHex: "8A93A3", textColorHex: "FFFFFF", direction: direction),
                stopPointID: nil,
                isRealtime: call.expectedDepartureTime != nil || call.expectedArrivalTime != nil,
                platform: platform?.isEmpty == false && platform != "-" ? platform : nil,
                mission: mission
            )
        }
    }
}

// MARK: - Quai à rejoindre

public struct BoardingInfo: Equatable, Sendable {
    public var direction: String
    public var mission: String?
    public var platform: String?
    public var mode: TransitMode = .other
    /// Le repère de l'arrêt dans une gare routière (« C4 »), tiré de son nom.
    public var stopCode: String?

    public init(direction: String, mission: String? = nil, platform: String? = nil, mode: TransitMode = .other,
                stopCode: String? = nil) {
        self.direction = direction
        self.mission = mission
        self.platform = platform
        self.mode = mode
        self.stopCode = stopCode
    }

    /// « Voie 2 » quand elle est connue, sinon « Quai direction Pont de Sèvres » (« Arrêt C4 » pour un bus à une gare
    /// routière).
    public var title: String {
        platform.map { tr("Voie %@", $0) } ?? tr("%@ direction %@", stopLabel, direction)
    }

    /// Sans voie connue : « Arrêt C4 », « Arrêt », « Quai ».
    public var stopLabel: String { mode.stopLabel(code: stopCode) }

    public var detail: String? {
        var parts: [String] = []
        if platform != nil { parts.append(tr("direction %@", direction)) }
        if let mission { parts.append(tr("mission %@", mission)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// La voie n'est retenue que si elle correspond au train prévu (± 90 s sur l'horaire théorique).
    public static func make(leg: Leg, realtime: [Departure]) -> BoardingInfo? {
        guard let line = leg.line else { return nil }
        var mission: String?
        if line.mode == .rer || line.mode == .train, let headsign = line.headsign,
           headsign.range(of: "^[A-Z]{4}$", options: .regularExpression) != nil {
            mission = headsign
        }
        var platform: String?
        // La voie de notre train, jamais celle du train d'en face à la même heure.
        if let ours = Realtime.passage(of: leg, at: 0, arrival: false, in: realtime.filter { $0.platform != nil }) {
            platform = ours.platform
            mission = mission ?? ours.mission
        }
        return BoardingInfo(direction: line.shortDirection, mission: mission, platform: platform, mode: line.mode,
                            stopCode: leg.boardingStop.flatMap { LigneFormat.stopCode($0.name) })
    }

    static func gap(_ departure: Departure, _ reference: Date) -> TimeInterval {
        abs((departure.baseTime ?? departure.time).timeIntervalSince(reference))
    }
}

public enum Platforms {
    /// Ajoute aux passages Navitia la voie et la mission trouvées dans SIRI pour le même train.
    public static func enrich(_ departures: [Departure], with hints: [Departure]) -> [Departure] {
        departures.map { departure in
            let reference = departure.baseTime ?? departure.time
            let candidates = hints.filter { hint in
                (hint.platform != nil || hint.mission != nil)
                    && (hint.line.id == nil || departure.line.id == nil || hint.line.id == departure.line.id)
            }
            // Même sens de préférence (à un arrêt partagé, le train d'en face passe souvent à la même heure),
            // sinon seulement un train à 30 s près.
            let sameWay = candidates.filter { sameDirection($0, departure) }
            let pool = sameWay.isEmpty ? candidates : sameWay
            guard let best = pool.min(by: { BoardingInfo.gap($0, reference) < BoardingInfo.gap($1, reference) }),
                  BoardingInfo.gap(best, reference) <= (sameWay.isEmpty ? 30 : 90) else { return departure }
            var copy = departure
            copy.platform = copy.platform ?? best.platform
            copy.mission = copy.mission ?? best.mission
            return copy
        }
    }

    static func sameDirection(_ a: Departure, _ b: Departure) -> Bool {
        let x = Realtime.fold(a.direction), y = Realtime.fold(b.direction)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.contains(y) || y.contains(x)
    }
}
