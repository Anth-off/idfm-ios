import Foundation

// Récapitulatif d'un trajet : distances, arrêts, retards, étapes déjà faites.

extension LigneFormat {
    /// « 80 m », « 450 m », « 1,2 km », « 12 km ».
    public static func distance(_ meters: Double) -> String {
        let m = max(0, meters)
        if m < 1000 { return tr("%@ m", Int((m / 10).rounded() * 10)) }
        if m < 10_000 { return String(format: "%.1f km", m / 1000).replacingOccurrences(of: ".", with: ",") }
        return tr("%@ km", Int((m / 1000).rounded()))
    }

    /// « +3 min », « −2 min », nil à moins d'une minute.
    public static func delay(_ seconds: TimeInterval) -> String? {
        let minutes = Int((seconds / 60).rounded())
        guard minutes != 0 else { return nil }
        return minutes > 0 ? tr("+%@ min", minutes) : tr("−%@ min", -minutes)
    }
}

extension Leg {
    /// Longueur parcourue (m) : le tracé s'il existe, sinon la ligne droite entre les extrémités.
    public var distance: Double {
        if path.count >= 2 { return PolylineMath.cumulative(path).last ?? 0 }
        let points = stops.compactMap(\.coordinate)
        if points.count >= 2 { return PolylineMath.cumulative(points).last ?? 0 }
        guard let a = from?.coordinate, let b = to?.coordinate else { return 0 }
        return a.distance(to: b)
    }

    /// Arrêts entre la montée et la descente.
    public var intermediateStops: [StopTime] {
        stops.count > 2 ? Array(stops[1..<(stops.count - 1)]) : []
    }

    /// Nombre d'arrêts parcourus jusqu'à la descente.
    public var stopCount: Int { max(0, stops.count - 1) }

    /// Retard au départ et à l'arrivée par rapport à l'horaire théorique (positif : en retard).
    public var departureDelay: TimeInterval {
        guard let first = stops.first, let base = first.baseDeparture else { return 0 }
        return first.departure.timeIntervalSince(base)
    }

    public var arrivalDelay: TimeInterval {
        guard let last = stops.last, let base = last.baseArrival ?? last.baseDeparture else { return 0 }
        return last.arrival.timeIntervalSince(base)
    }
}

extension StopTime {
    /// Retard à l'arrivée sur l'horaire théorique.
    public var arrivalDelay: TimeInterval {
        guard let base = baseArrival ?? baseDeparture else { return 0 }
        return arrival.timeIntervalSince(base)
    }
}

extension Journey {
    public var walkingDistance: Double {
        legs.filter { $0.kind == .walk || $0.kind == .transfer }.reduce(0) { $0 + $1.distance }
    }

    public var transitDistance: Double {
        transitLegs.reduce(0) { $0 + $1.distance }
    }

    /// Temps passé à attendre sur les quais.
    public var waitingDuration: TimeInterval {
        var total: TimeInterval = 0
        for (index, leg) in legs.enumerated() where leg.kind == .transit {
            let previous = legs[..<index].last { $0.kind != .wait && $0.duration > 0 }
            if let previous { total += max(0, leg.departure.timeIntervalSince(previous.arrival)) }
        }
        return total
    }
}

/// Où en est chaque étape pendant le guidage.
public enum LegStatus: Equatable, Sendable {
    case done, current, upcoming
}

extension TripProgress {
    /// Étape faite, en cours ou à venir (sans guidage : tout est à venir).
    public func status(ofLeg index: Int) -> LegStatus {
        if phase == .arrived { return .done }
        if phase == .notStarted { return .upcoming }
        guard let current = legIndex else { return .upcoming }
        if index < current { return .done }
        return index == current ? .current : .upcoming
    }
}

// MARK: - Étapes en phrases

/// Une étape du trajet, dite en clair : « Prenez le RER C direction Musée d'Orsay »,
/// « Changez à Saint-Michel », « Marchez jusqu'à … ».
public struct RouteStep: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case walk, ride, change, arrive }

    public var id: String
    public var kind: Kind
    /// Section du trajet concernée (la rame pour `ride`, la marche sinon).
    public var legIndex: Int?
    /// Heure du début de l'étape (heure d'arrivée pour `arrive`).
    public var time: Date
    /// Heure prévue avant les retards, quand elle diffère d'au moins une minute.
    public var plannedTime: Date?
    public var title: String
    /// Phrases de détail, dans l'ordre.
    public var details: [String]
    public var line: LineInfo?
    public var duration: TimeInterval
}

public enum RouteSteps {
    static func place(_ name: String?) -> String { LigneFormat.shortName(name ?? "") }

    public static func make(_ journey: Journey) -> [RouteStep] {
        let legs = journey.legs
        let transitIndices = legs.indices.filter { legs[$0].kind == .transit }
        var steps: [RouteStep] = []

        for index in legs.indices {
            let leg = legs[index]
            let previousTransit = transitIndices.last { $0 < index }
            let nextTransit = transitIndices.first { $0 > index }

            switch leg.kind {
            case .transit:
                // Deux rames de suite sans marche : on change sur place.
                if let previous = previousTransit, !legs[(previous + 1)..<index].contains(where: { ($0.kind == .walk || $0.kind == .transfer) && $0.duration >= 30 }) {
                    steps.append(change(at: legs[previous], walk: nil, next: leg, journey: journey, index: index))
                } else if previousTransit == nil, let wait = waitBefore(index, in: legs), wait >= 60, let line = leg.line {
                    steps.append(RouteStep(id: "wait-\(index)", kind: .change, legIndex: index, time: leg.departure.addingTimeInterval(-wait),
                                           plannedTime: nil, title: tr("Attendez %@ sur le quai", article(line)),
                                           details: [tr("Départ dans %@, à %@", LigneFormat.duration(wait), LigneFormat.time(leg.departure))],
                                           line: line, duration: wait))
                }
                steps.append(ride(leg, index: index, journey: journey))

            case .walk, .transfer:
                guard leg.duration >= 30 else { continue }
                if let previous = previousTransit, let next = nextTransit {
                    steps.append(change(at: legs[previous], walk: leg, next: legs[next], journey: journey, index: index))
                } else if let next = nextTransit {
                    let target = place(legs[next].boardingStop?.name ?? leg.to?.name)
                    var details = [tr("%@ à pied · %@", LigneFormat.duration(leg.duration), LigneFormat.distance(leg.distance))]
                    if let access = leg.access { details.append(tr("Entrez par l'%@", access.label(tr("accès")))) }
                    steps.append(RouteStep(id: "walk-\(index)", kind: .walk, legIndex: index, time: leg.departure, plannedTime: nil,
                                           title: tr("Marchez jusqu'à %@", target),
                                           details: details,
                                           line: nil, duration: leg.duration))
                } else {
                    let target = place(leg.to?.name ?? journey.destination?.name)
                    var details = [tr("%@ à pied · %@", LigneFormat.duration(leg.duration), LigneFormat.distance(leg.distance))]
                    if previousTransit != nil, let access = leg.access { details.insert(tr("Prenez la %@", access.label(tr("sortie"))), at: 0) }
                    steps.append(RouteStep(id: "walk-\(index)", kind: .walk, legIndex: index, time: leg.departure, plannedTime: nil,
                                           title: tr("Marchez jusqu'à %@", target),
                                           details: details,
                                           line: nil, duration: leg.duration))
                }

            case .wait:
                continue
            }
        }

        steps.append(RouteStep(id: "arrive", kind: .arrive, legIndex: nil, time: journey.arrival, plannedTime: nil,
                               title: tr("Arrivée à %@", place(journey.destination?.name ?? "destination")),
                               details: [], line: nil, duration: 0))
        return steps
    }

    /// « le RER B », « le métro 9 », « le bus 20 ».
    static func article(_ line: LineInfo) -> String { VoiceScript.line(line) }

    static func ride(_ leg: Leg, index: Int, journey: Journey) -> RouteStep {
        let line = leg.line
        let first = leg.boardingStop, last = leg.alightingStop
        var details: [String] = []
        if let first { details.append(tr("Montez à %@ · %@", place(first.name), LigneFormat.time(first.departure))) }
        if let last { details.append(tr("Descendez à %@ · %@", place(last.name), LigneFormat.time(last.arrival))) }
        // La ponctualité habituelle de cette ligne à cet arrêt, à cette heure.
        if let reliability = leg.reliability { details.append(reliability.label) }
        // Le bus le soir : descendre entre deux arrêts, sur demande.
        if NightBus.offersStopOnRequest(leg) {
            details.append(tr("Après 22 h : descente à la demande entre deux arrêts, prévenez le conducteur"))
        }
        // La sortie à prendre, et la voiture où monter pour en être au plus près.
        if let exit = StationExits.exit(after: index, in: journey) {
            var text = exit.label(tr("Sortie"))
            if let position = StationExits.boardingPosition(for: leg, toward: exit), position != .partout {
                text += " · \(position.advice.lowercased())"
            }
            details.append(text)
        }
        var facts = ["\(LigneFormat.stops(leg.stopCount))", LigneFormat.duration(leg.duration)]
        if let mission = line?.headsign, (line?.mode == .rer || line?.mode == .train),
           mission.range(of: "^[A-Z]{4}$", options: .regularExpression) != nil {
            facts.append(tr("mission %@", mission))
        }
        details.append(facts.joined(separator: " · "))
        let planned = first?.baseDeparture.flatMap { abs($0.timeIntervalSince(leg.departure)) >= 60 ? $0 : nil }
        let title = line.map { tr("Prenez %@ direction %@", article($0), place($0.shortDirection)) } ?? tr("Prenez le transport")
        return RouteStep(id: "ride-\(index)", kind: .ride, legIndex: index, time: leg.departure, plannedTime: planned,
                         title: title, details: details, line: line, duration: leg.duration)
    }

    static func change(at previous: Leg, walk: Leg?, next: Leg, journey: Journey, index: Int) -> RouteStep {
        let station = place(previous.alightingStop?.name ?? previous.to?.name)
        var details: [String] = []
        if let walk, let line = next.line {
            let target = place(next.boardingStop?.name)
            let towards = target.isEmpty || target == station ? tr("vers %@", article(line)) : tr("vers %@ à %@", article(line), target)
            details.append(tr("%@ à pied %@", LigneFormat.duration(walk.duration), towards))
        } else if let line = next.line {
            details.append(tr("Même gare : prenez %@", article(line)))
        }
        let ready = walk?.arrival ?? previous.arrival
        let wait = next.departure.timeIntervalSince(ready)
        if wait >= 60 { details.append(tr("Attente %@ · départ à %@", LigneFormat.duration(wait), LigneFormat.time(next.departure))) }
        return RouteStep(id: "change-\(index)", kind: .change, legIndex: walk == nil ? nil : index, time: walk?.departure ?? previous.arrival,
                         plannedTime: nil, title: tr("Changez à %@", station), details: details, line: next.line,
                         duration: next.departure.timeIntervalSince(walk?.departure ?? previous.arrival))
    }

    static func waitBefore(_ index: Int, in legs: [Leg]) -> TimeInterval? {
        guard let previous = legs[..<index].last(where: { $0.kind != .wait && $0.duration > 0 }) else { return nil }
        return legs[index].departure.timeIntervalSince(previous.arrival)
    }

    /// Le trajet en une ligne : « RER C jusqu'à Saint-Michel Notre-Dame, puis RER B jusqu'à Aéroport CDG 2 ».
    public static func oneLine(_ journey: Journey) -> String {
        let parts = journey.transitLegs.compactMap { leg -> String? in
            guard let line = leg.line, let last = leg.alightingStop else { return nil }
            return tr("%@ jusqu'à %@", line.displayName, place(last.name))
        }
        if parts.isEmpty { return tr("À pied, %@", LigneFormat.duration(journey.duration)) }
        return parts.joined(separator: tr(", puis "))
    }
}
