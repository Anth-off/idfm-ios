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
    /// Vitesse estimée de la rame (m/s) : accélération, croisière et freinage entre deux arrêts.
    public var speed: Double? = nil
    /// Une ligne a déjà été prise avant la section en cours : on marche vers une correspondance, pas vers la première
    /// ligne du trajet.
    public var afterTransit = false

    /// Changement visible pour l'utilisateur (sert à limiter les mises à jour de la Live Activity).
    public var milestone: String {
        "\(phase.rawValue)-\(legIndex ?? -1)-\(stopsRemaining ?? -1)-\(Int(remaining / 60))"
    }
}

/// Le dernier arrêt d'une section où l'on a vu passer la rame : le compte des arrêts restants n'y revient plus.
public struct PassedStop: Equatable, Sendable {
    public let legID: String
    public let stopID: String

    public init(legID: String, stopID: String) {
        self.legID = legID
        self.stopID = stopID
    }
}

public enum TripTracker {
    /// Écart maximal (en mètres) entre le GPS et le tracé pour croire le GPS dans une rame.
    public static let gpsOnTrackTolerance = 150.0

    /// `userAccuracy` : précision du GPS en mètres. Dans une rame, un GPS imprécis (jusqu'à ~150 m)
    /// reste utile une fois recalé sur la voie.
    public static func progress(for journey: Journey, at now: Date, userLocation: Coordinate? = nil, userAccuracy: Double? = nil) -> TripProgress {
        let legs = journey.legs
        let useful = legs.indices.filter { legs[$0].kind == .transit || legs[$0].duration >= 1 }
        // À pied, seul un GPS précis vaut mieux que l'estimation ; dans une rame, on le recale sur la voie.
        let riderLocation = userLocation
        let userLocation = (userAccuracy ?? 0) <= 60 ? userLocation : nil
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
        progress.afterTransit = legs[..<index].contains { $0.kind == .transit }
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
            if let userLocation = riderLocation {
                let track = leg.path.count >= 2 ? leg.path : leg.stops.compactMap(\.coordinate)
                let accuracy = userAccuracy ?? 0
                let tolerance = max(gpsOnTrackTolerance, accuracy * 1.5)
                if track.count >= 2 {
                    let cum = PolylineMath.cumulative(track)
                    if let fit = PolylineMath.fit(userLocation, onto: track, cumulative: cum) {
                        if fit.offset <= tolerance {
                            // La rame est sur la voie : on la dessine sur le tracé de la ligne (le point bleu
                            // du GPS, affiché à part, montre la position brute).
                            progress.position = PolylineMath.point(on: track, cumulative: cum, at: fit.along)
                            progress.positionIsEstimated = false
                            // Bon GPS : les arrêts restants se comptent là où est vraiment la rame,
                            // pas là où l'horaire la croit (la carte et le compte disent la même chose).
                            if accuracy <= 65 { alignStops(&progress, leg: leg, along: fit.along, track: track, cumulative: cum) }
                        } else if accuracy <= 65, fit.fits(tolerance) {
                            // Tracé grossier (ligne droite d'une gare à l'autre, faute de géométrie PRIM) : c'est le
                            // tracé qui est faux, pas le GPS. La rame est là où le GPS la voit, et les arrêts se
                            // comptent d'après sa projection. Le 07/12, le RER C roulait à 130 km/h avec un GPS à
                            // ± 10 m, à 2 km de la ligne droite Bibliothèque → Juvisy : l'app restait « sans GPS ».
                            progress.position = userLocation
                            progress.positionIsEstimated = false
                            alignStops(&progress, leg: leg, along: fit.along, track: track, cumulative: cum)
                        }
                    }
                } else if let point = track.first, userLocation.distance(to: point) <= tolerance {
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

    /// Recompte les arrêts d'après la position sur la voie (`along`, en mètres depuis le début du tracé).
    static func alignStops(_ progress: inout TripProgress, leg: Leg, along: Double, track: [Coordinate], cumulative cum: [Double]) {
        let stops = leg.stops
        guard stops.count >= 2 else { return }
        let marks = stops.map { $0.coordinate.map { PolylineMath.project($0, onto: track, cumulative: cum) } }
        guard marks.allSatisfy({ $0 != nil }) else { return }
        let positions = marks.compactMap { $0 }
        // Tracé en désordre (boucle) : on ne s'y fie pas.
        guard zip(positions, positions.dropFirst()).allSatisfy({ $0 <= $1 + 1 }) else { return }
        let passed = positions.lastIndex { $0 <= along + 30 } ?? 0
        let k = min(passed, stops.count - 2)
        progress.nextStop = stops[k + 1]
        progress.stopsRemaining = stops.count - 1 - k
        progress.upcomingStops = Array(stops[(k + 1)...])
    }

    /// Le compte des arrêts restants ne remonte jamais avant un arrêt vu passé. Le 11/12, le bus 9103 prenait
    /// après un arrêt un rond-point où son tracé repasse à quelques mètres de lui-même : recalé sur
    /// l'autre brin, le GPS le remettait avant l'arrêt, et le compte faisait 3 → 2 → 3 → 2.
    public static func keepPassed(_ progress: inout TripProgress, passed: PassedStop?) {
        guard let passed, progress.phase == .riding, let leg = progress.leg, leg.id == passed.legID,
              let remaining = progress.stopsRemaining else { return }
        let stops = leg.stops
        guard let i = stops.firstIndex(where: { $0.id == passed.stopID }), i <= stops.count - 2,
              stops.count - 1 - remaining < i else { return }
        progress.nextStop = stops[i + 1]
        progress.stopsRemaining = stops.count - 1 - i
        progress.upcomingStops = Array(stops[(i + 1)...])
    }

    /// L'arrêt que la progression dit atteint, quand un GPS précis le confirme (la rame à moins d'un demi-quai
    /// et de la marge GPS de l'arrêt) : il devient le plancher du compte. Un saut du GPS en avant, sur un tracé
    /// qui se replie, ne confirme rien : loin de l'arrêt, il reste sans suite. Le 11/12, la route du 9103 faisait
    /// le tour d'un arrêt : à 58 m de lui à vol d'oiseau, il restait 210 m à faire, et le recalage avait sauté après.
    public static func passedStop(in progress: TripProgress, position: Coordinate?, accuracy: Double?, current: PassedStop?) -> PassedStop? {
        guard progress.phase == .riding, let leg = progress.leg, let mode = leg.line?.mode,
              let remaining = progress.stopsRemaining, let position, let accuracy, accuracy <= 50 else { return nil }
        let stops = leg.stops
        let k = stops.count - 1 - remaining
        guard k > 0, k < stops.count, let point = stops[k].coordinate,
              position.distance(to: point) <= mode.atStopTolerance + accuracy else { return nil }
        if let current, current.legID == leg.id, let i = stops.firstIndex(where: { $0.id == current.stopID }), i >= k {
            return nil
        }
        return PassedStop(legID: leg.id, stopID: stops[k].id)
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
            // La rame est à quai : sur la voie, au droit de la gare.
            progress.position = onTrack(current.coordinate, leg.path)
            progress.speed = 0
        } else if now >= next.arrival {
            progress.position = onTrack(next.coordinate, leg.path)
            progress.speed = 0
        } else {
            let duration = next.arrival.timeIntervalSince(current.departure)
            let elapsed = now.timeIntervalSince(current.departure)
            let acceleration = leg.line?.mode.typicalAcceleration ?? 0.8
            if leg.path.count >= 2, let a = current.coordinate, let b = next.coordinate {
                let cum = PolylineMath.cumulative(leg.path)
                let da = PolylineMath.project(a, onto: leg.path, cumulative: cum)
                let db = PolylineMath.project(b, onto: leg.path, cumulative: cum)
                if db > da {
                    let run = RunProfile.state(elapsed: elapsed, duration: duration, length: db - da, acceleration: acceleration)
                    progress.position = PolylineMath.point(on: leg.path, cumulative: cum, at: da + run.distance)
                    progress.speed = run.speed
                    return
                }
            }
            let f = fraction(now, from: current.departure, to: next.arrival)
            progress.position = PolylineMath.interpolate(path: leg.path, from: current.coordinate, to: next.coordinate, fraction: f)
            if let a = current.coordinate, let b = next.coordinate {
                let run = RunProfile.state(elapsed: elapsed, duration: duration, length: a.distance(to: b), acceleration: acceleration)
                progress.position = PolylineMath.interpolate(path: [], from: a, to: b, fraction: run.distance / max(1, a.distance(to: b)))
                progress.speed = run.speed
            }
        }
    }

    /// Un arrêt ramené sur le tracé (le point PRIM d'une gare est parfois au milieu du bâtiment).
    static func onTrack(_ coordinate: Coordinate?, _ path: [Coordinate]) -> Coordinate? {
        guard let coordinate, path.count >= 2 else { return coordinate }
        let cum = PolylineMath.cumulative(path)
        let along = PolylineMath.project(coordinate, onto: path, cumulative: cum)
        guard let point = PolylineMath.point(on: path, cumulative: cum, at: along),
              point.distance(to: coordinate) <= 300 else { return coordinate }
        return point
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
