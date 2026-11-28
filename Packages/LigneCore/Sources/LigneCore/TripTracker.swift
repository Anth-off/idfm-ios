import Foundation

/// Où en est le voyageur sur son trajet, à un instant donné.
public struct TripProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case notStarted, walking, transfer, waiting, riding, arrived
    }

    public var phase: Phase
    /// Index de la section en cours dans `journey.legs`.
    public var legIndex: Int?
    public var leg: Leg?
    /// Prochaine section utile après celle en cours (pour la ligne « Ensuite »).
    public var nextLeg: Leg?
    /// Prochaine section en transport en commun, en cours comprise si on attend.
    public var nextTransitLeg: Leg?
    public var stopsRemaining: Int?
    public var nextStop: StopTime?
    public var upcomingStops: [StopTime]
    /// Le lieu à rejoindre maintenant : arrêt de descente, quai, destination…
    public var targetName: String
    public var position: Coordinate?
    /// Vrai quand la position vient des horaires et non du GPS (sous terre, en rame).
    public var positionIsEstimated: Bool
    public var currentInstruction: String?
    public var journeyFraction: Double
    public var legFraction: Double
    public var legStart: Date
    public var legEnd: Date
    public var arrival: Date
    public var remaining: TimeInterval

    /// Changement visible pour l'utilisateur (sert à limiter les mises à jour de la Live Activity).
    public var milestone: String {
        "\(phase.rawValue)-\(legIndex ?? -1)-\(stopsRemaining ?? -1)-\(Int(remaining / 60))"
    }
}

public enum TripTracker {
    /// Écart maximal (en mètres) entre le GPS et le tracé pour croire le GPS dans une rame.
    public static let gpsOnTrackTolerance = 150.0

    public static func progress(for journey: Journey, at now: Date, userLocation: Coordinate? = nil) -> TripProgress {
        let legs = journey.legs
        let useful = legs.indices.filter { legs[$0].kind == .transit || legs[$0].duration >= 1 }
        let firstTransit = legs.first { $0.kind == .transit }

        var progress = TripProgress(
            phase: .notStarted,
            legIndex: useful.first,
            leg: useful.first.map { legs[$0] },
            nextLeg: nil,
            nextTransitLeg: firstTransit,
            stopsRemaining: nil,
            nextStop: nil,
            upcomingStops: [],
            targetName: firstTransit?.boardingStop?.name ?? journey.destination?.name ?? "",
            position: userLocation ?? journey.origin?.coordinate ?? legs.first?.path.first,
            positionIsEstimated: userLocation == nil,
            currentInstruction: nil,
            journeyFraction: fraction(now, from: journey.departure, to: journey.arrival),
            legFraction: 0,
            legStart: journey.departure,
            legEnd: useful.first.map { legs[$0].arrival } ?? journey.arrival,
            arrival: journey.arrival,
            remaining: max(0, journey.arrival.timeIntervalSince(now))
        )

        if now >= journey.arrival {
            progress.phase = .arrived
            progress.legIndex = nil
            progress.leg = nil
            progress.nextTransitLeg = nil
            progress.targetName = journey.destination?.name ?? ""
            progress.position = userLocation ?? journey.destination?.coordinate ?? legs.last?.path.last
            progress.journeyFraction = 1
            progress.legFraction = 1
            progress.legStart = journey.arrival
            progress.legEnd = journey.arrival
            return progress
        }

        if now < journey.departure {
            progress.nextLeg = useful.dropFirst().first.map { legs[$0] }
            if let leg = progress.leg, leg.kind == .walk {
                progress.targetName = leg.to?.name ?? progress.targetName
            }
            progress.legStart = now
            progress.legEnd = journey.departure
            return progress
        }

        guard let index = useful.first(where: { legs[$0].arrival > now }) else {
            progress.phase = .arrived
            return progress
        }
        let leg = legs[index]
        progress.legIndex = index
        progress.leg = leg
        progress.legStart = leg.departure
        progress.legEnd = leg.arrival
        progress.legFraction = fraction(now, from: leg.departure, to: leg.arrival)
        progress.nextLeg = useful.first(where: { $0 > index && legs[$0].kind != .wait }).map { legs[$0] }
        progress.nextTransitLeg = legs[index...].first { $0.kind == .transit }

        switch leg.kind {
        case .transit where now >= leg.departure:
            progress.phase = .riding
            fillRiding(&progress, leg: leg, now: now)
            // En surface (RER, train, tram), le vrai GPS est plus juste que l'horaire,
            // à condition d'être bien sur le tracé de la ligne.
            if let userLocation {
                let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
                if PolylineMath.distance(from: userLocation, to: track) <= gpsOnTrackTolerance {
                    progress.position = userLocation
                    progress.positionIsEstimated = false
                }
            }
        case .transit, .wait:
            progress.phase = .waiting
            let boarding = progress.nextTransitLeg?.boardingStop
            progress.targetName = boarding?.name ?? leg.from?.name ?? ""
            progress.position = userLocation ?? boarding?.coordinate ?? leg.from?.coordinate
            progress.positionIsEstimated = userLocation == nil
            if leg.kind == .transit {
                progress.legStart = previousArrival(before: index, in: legs) ?? now
                progress.legEnd = leg.departure
            }
        case .walk, .transfer:
            progress.phase = leg.kind == .walk ? .walking : .transfer
            progress.targetName = leg.to?.name ?? ""
            if let userLocation {
                progress.position = userLocation
                progress.positionIsEstimated = false
            } else {
                progress.position = PolylineMath.point(on: leg.path, fraction: progress.legFraction) ?? leg.from?.coordinate
                progress.positionIsEstimated = true
            }
            if !leg.instructions.isEmpty {
                let i = min(leg.instructions.count - 1, Int(progress.legFraction * Double(leg.instructions.count)))
                progress.currentInstruction = leg.instructions[i]
            }
        }
        return progress
    }

    private static func fillRiding(_ progress: inout TripProgress, leg: Leg, now: Date) {
        let stops = leg.stops
        progress.positionIsEstimated = true
        progress.targetName = leg.alightingStop?.name ?? leg.to?.name ?? ""
        guard stops.count >= 2 else {
            progress.stopsRemaining = stops.isEmpty ? nil : 0
            progress.position = PolylineMath.point(on: leg.path, fraction: progress.legFraction)
            return
        }
        // Dernier arrêt déjà quitté (ou en cours de stationnement).
        var k = 0
        for i in stops.indices where stops[i].arrival <= now {
            k = i
        }
        k = min(k, stops.count - 2)
        let current = stops[k]
        let next = stops[k + 1]
        progress.nextStop = next
        progress.stopsRemaining = stops.count - 1 - k
        progress.upcomingStops = Array(stops[(k + 1)...])

        if now < current.departure {
            // La rame est à quai.
            progress.position = current.coordinate
        } else {
            let f = fraction(now, from: current.departure, to: next.arrival)
            progress.position = PolylineMath.interpolate(path: leg.path, from: current.coordinate, to: next.coordinate, fraction: f)
        }
    }

    private static func previousArrival(before index: Int, in legs: [Leg]) -> Date? {
        legs[..<index].last(where: { $0.duration > 0 })?.arrival
    }

    static func fraction(_ now: Date, from start: Date, to end: Date) -> Double {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return now >= end ? 1 : 0 }
        return min(1, max(0, now.timeIntervalSince(start) / total))
    }
}

/// Horloge du suivi : réelle en production, accélérée en démo pour voir le trajet avancer.
public struct TripClock: Sendable {
    public var realStart: Date
    public var tripStart: Date
    public var speed: Double

    public init(realStart: Date = Date(), tripStart: Date = Date(), speed: Double = 1) {
        self.realStart = realStart
        self.tripStart = tripStart
        self.speed = speed
    }

    public func now(_ real: Date = Date()) -> Date {
        tripStart.addingTimeInterval(real.timeIntervalSince(realStart) * speed)
    }

    public static let live = TripClock()
}
