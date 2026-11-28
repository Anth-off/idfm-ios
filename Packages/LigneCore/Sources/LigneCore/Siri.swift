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

struct SiriJourney: Decodable {
    let lineRef: SiriText?
    let destinationName: SiriText?
    let directionName: SiriText?
    let journeyNote: SiriText?
    let vehicleJourneyName: SiriText?
    let monitoredCall: SiriCall?

    enum CodingKeys: String, CodingKey {
        case lineRef = "LineRef"
        case destinationName = "DestinationName"
        case directionName = "DirectionName"
        case journeyNote = "JourneyNote"
        case vehicleJourneyName = "VehicleJourneyName"
        case monitoredCall = "MonitoredCall"
    }
}

struct SiriVisit: Decodable {
    let monitoredVehicleJourney: SiriJourney?
    enum CodingKeys: String, CodingKey { case monitoredVehicleJourney = "MonitoredVehicleJourney" }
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
    /// "stop_point:IDFM:473924" → "STIF:StopPoint:Q:473924:"
    public static func monitoringRef(for stopPointID: String) -> String? {
        let parts = stopPointID.split(separator: ":")
        guard parts.count == 3, parts[0] == "stop_point", parts[1] == "IDFM",
              !parts[2].isEmpty, parts[2].allSatisfy(\.isNumber) else { return nil }
        return "STIF:StopPoint:Q:\(parts[2]):"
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
        let visits = envelope.siri?.serviceDelivery?.stopMonitoringDelivery?.flatMap { $0.monitoredStopVisit ?? [] } ?? []
        return visits.compactMap { visit -> Departure? in
            guard let journey = visit.monitoredVehicleJourney, let call = journey.monitoredCall,
                  let time = date(call.expectedDepartureTime) ?? date(call.aimedDepartureTime)
                    ?? date(call.expectedArrivalTime) ?? date(call.aimedArrivalTime) else { return nil }
            let direction = call.destinationDisplay?.text ?? journey.destinationName?.text ?? journey.directionName?.text ?? ""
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

    /// « Voie 2 » quand elle est connue, sinon « Quai direction Pont de Sèvres » (« Arrêt » pour un bus).
    public var title: String {
        platform.map { "Voie \($0)" } ?? "\(mode.stopNoun) direction \(direction)"
    }

    public var detail: String? {
        var parts: [String] = []
        if platform != nil { parts.append("direction \(direction)") }
        if let mission { parts.append("mission \(mission)") }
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
        return BoardingInfo(direction: line.shortDirection, mission: mission, platform: platform, mode: line.mode)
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
