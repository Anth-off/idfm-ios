import Foundation

// Ce qui prouve un trajet : les passages au portique (validations Navigo transmises par l'automatisation Raccourcis) et
// la montée constatée par le guidage (GPS, capteurs, Wi-Fi des stations, bouton « Je suis dans »). L'horaire seul ne
// prouve rien : le 07/12, un guidage arrêté à Anvers avait ajouté le funiculaire de Montmartre, jamais pris, parce que
// son heure de départ était passée.

extension TransitMode {
    /// Métro, RER, train : on change de ligne sans repasser de portique (dans la gare, ou par un couloir signalé).
    /// Un bus, un tram, le funiculaire ou le câble se valident à chaque montée.
    public var staysInRailNetwork: Bool { self == .metro || self == .rer || self == .train }
}

/// Les noms de gares et d'arrêts, comparés sans les « Gare de », les accents ni la ponctuation : « Gare de Massy -
/// Palaiseau » et « Massy-Palaiseau » sont la même gare.
public enum StationName {
    public static func key(_ name: String) -> String {
        var text = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR")).lowercased()
        for prefix in ["gare de ", "gare du ", "gare des ", "gare d'", "gare d’", "gare "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        return text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// La même gare (ou l'une dans le nom de l'autre : « Massy - Palaiseau » et « Massy - Palaiseau RER »).
    public static func same(_ a: String, _ b: String) -> Bool {
        let x = key(a), y = key(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.contains(y) || y.contains(x)
    }
}

/// Les passages au portique pendant un trajet guidé : la validation d'entrée de chaque section (portique de la gare,
/// valideur du bus) et les validations de sortie (gare de RER), par identifiant de section.
public struct RidePasses: Equatable, Sendable {
    public var entries: [String: Date]
    public var exits: [String: Date]

    public init(entries: [String: Date] = [:], exits: [String: Date] = [:]) {
        self.entries = entries
        self.exits = exits
    }

    public var isEmpty: Bool { entries.isEmpty && exits.isEmpty }

    /// Ceux vus en direct par le guidage, complétés par les validations enregistrées pendant le trajet (traitées en
    /// retard, app suspendue, guidage lancé après le passage) : une validation entre 30 min avant et 10 min après le
    /// départ d'une section, à sa gare (position, ou nom de la gare ; sans l'un ni l'autre, à 15 min près).
    public func completed(with validations: [NavigoValidation], in journey: Journey, until end: Date) -> RidePasses {
        var result = self
        let known = Array(entries.values) + Array(exits.values)
        var free = validations
            .filter { validation in
                validation.isExit != true && validation.date <= end
                    && !known.contains { abs($0.timeIntervalSince(validation.date)) < 2 }
            }
            .sorted { $0.date < $1.date }
        let transit = journey.legs.filter { $0.kind == .transit }
        for (index, leg) in transit.enumerated() where result.entries[leg.id] == nil {
            guard let boarding = leg.boardingStop else { continue }
            // Pas avant d'être descendu de la section d'avant (2 min de marge pour les horaires recalés).
            let notBefore = index > 0 ? transit[index - 1].arrival.addingTimeInterval(-120) : Date.distantPast
            let from = max(notBefore, leg.departure.addingTimeInterval(-30 * 60))
            let to = leg.departure.addingTimeInterval(10 * 60)
            let candidates = free.filter { $0.date >= from && $0.date <= to && Self.validation($0, isAt: boarding, departure: leg.departure) }
            guard let match = candidates.min(by: {
                abs($0.date.timeIntervalSince(leg.departure)) < abs($1.date.timeIntervalSince(leg.departure))
            }) else { continue }
            result.entries[leg.id] = match.date
            free.removeAll { abs($0.date.timeIntervalSince(match.date)) < 1 }
        }
        return result
    }

    /// Seulement les sections où la montée a aussi été constatée : trajet abandonné (trains ratés), on n'est peut-être
    /// jamais monté dans la ligne pour laquelle on a validé.
    public func keeping(boarded: Set<String>) -> RidePasses {
        RidePasses(entries: entries.filter { boarded.contains($0.key) }, exits: exits.filter { boarded.contains($0.key) })
    }

    /// La validation a eu lieu à cet arrêt : position à 400 m près (plus l'imprécision), ou même nom de gare.
    static func validation(_ validation: NavigoValidation, isAt stop: StopTime, departure: Date) -> Bool {
        var located = false
        if let here = validation.coordinate, let there = stop.coordinate {
            located = true
            if here.distance(to: there) <= 400 + min(max(validation.accuracy ?? 100, 0), 300) { return true }
        }
        if let station = validation.station, !station.isEmpty, station != "Validation Navigo" {
            located = true
            if StationName.same(station, stop.name) { return true }
        }
        return !located && abs(validation.date.timeIntervalSince(departure)) <= 15 * 60
    }
}

public enum RideEvidence {
    /// Les sections vraiment prises, dans l'ordre. Une section validée (entrée au portique ou au valideur, ou sortie au
    /// portique de sa gare d'arrivée) est prise. Sans aucune validation (automatisation pas installée), il faut que la
    /// montée ait été constatée. Avec des validations, une section sans passage à elle n'est qu'une correspondance sans
    /// portique : métro, RER ou train, montée constatée, juste après une section prise de métro, RER ou train. Un bus,
    /// un tram ou le funiculaire sans validation n'a pas été pris.
    public static func taken(in journey: Journey, passes: RidePasses, boarded: Set<String>, until end: Date) -> [Leg] {
        let transit = journey.legs.filter { $0.kind == .transit }
        let withPasses = !passes.entries.isEmpty
        var taken: [Leg] = []
        for (index, leg) in transit.enumerated() {
            if let entry = passes.entries[leg.id], entry <= end {
                taken.append(leg)
                continue
            }
            if let exit = passes.exits[leg.id], exit <= end {
                taken.append(leg)
                continue
            }
            guard boarded.contains(leg.id), leg.departure <= end.addingTimeInterval(60) else { continue }
            if withPasses {
                guard leg.line?.mode.staysInRailNetwork == true, index > 0, let last = taken.last,
                      last.id == transit[index - 1].id, last.line?.mode.staysInRailNetwork == true else { continue }
            }
            taken.append(leg)
        }
        return taken
    }
}

/// Ce que coûte un trajet dans sa course (voir `Expenses.prices`).
public struct TripPrice: Equatable, Sendable {
    /// nil : compris dans le forfait.
    public var amount: Double?
    /// Correspondance d'un passage précédent du même trajet guidé.
    public var isConnection: Bool

    public init(amount: Double?, isConnection: Bool) {
        self.amount = amount
        self.isConnection = isConnection
    }

    /// Rien de plus à payer : compris dans le forfait, ou correspondance.
    public var isFree: Bool {
        guard let amount else { return true }
        return isConnection && amount < 0.005
    }
}

extension TripRecord {
    /// Le trajet guidé tel qu'il s'est passé, d'après ce qui le prouve (`RideEvidence`). Avec des validations : un
    /// trajet par passage au portique, avec la ou les lignes prises depuis (correspondances sans portique comprises),
    /// de la gare du passage à l'arrêt où l'on descend. Sans validation : un trajet avec les lignes où la montée a été
    /// constatée. Rien de prouvé : aucun trajet.
    public static func records(from journey: Journey, endedAt end: Date, passes: RidePasses, boarded: Set<String>) -> [TripRecord] {
        let taken = RideEvidence.taken(in: journey, passes: passes, boarded: boarded, until: end)
        guard !taken.isEmpty else { return [] }
        let transit = journey.legs.filter { $0.kind == .transit }
        let order = Dictionary(transit.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        // Un nouveau trajet à chaque passage au portique, ou après une section qui n'a pas été prise.
        var groups: [[Leg]] = []
        for leg in taken {
            let previous = groups.last?.last.flatMap { order[$0.id] }
            let follows = previous.map { $0 + 1 == order[leg.id] } ?? false
            if passes.entries[leg.id] != nil || !follows {
                groups.append([leg])
            } else {
                groups[groups.count - 1].append(leg)
            }
        }
        let withPasses = !passes.isEmpty
        let lastTransit = transit.last?.id
        return groups.enumerated().map { index, legs in
            let isLast = index == groups.count - 1
            return segment(legs, of: journey, endedAt: end, passes: passes, isLast: isLast,
                           reachesDestination: !withPasses && isLast && legs.last?.id == lastTransit)
        }
    }

    /// Un trajet : `legs` prises à la suite. `reachesDestination` : la dernière ligne du trajet guidé, sans validation ;
    /// une fois descendu, l'arrivée est la destination du trajet (l'adresse), comme avant le découpage par passage.
    private static func segment(_ legs: [Leg], of journey: Journey, endedAt end: Date, passes: RidePasses, isLast: Bool,
                                reachesDestination: Bool) -> TripRecord {
        let first = legs[0], last = legs[legs.count - 1]
        let entry = passes.entries[first.id]
        // Descendu : l'heure d'arrivée est passée, la sortie a été validée, ou une autre ligne a été prise ensuite.
        let finished = last.arrival <= end || passes.exits[last.id] != nil || !isLast
        let complete = finished && reachesDestination
        var byMode: [String: Double] = [:]
        for leg in legs {
            byMode[(leg.line?.mode ?? .other).rawValue, default: 0] += leg.rideDistance
        }
        let total = byMode.values.reduce(0, +)
        let start = entry.map { min($0, first.departure) } ?? first.departure
        let stopped = finished ? (complete ? min(end, journey.arrival) : min(end, last.arrival)) : end
        let alighting = last.alightingStop
        // Un passage au portique ne fait qu'un trajet : son identifiant suit le passage, même après un recalcul
        // d'itinéraire ou une reprise du guidage.
        var record = TripRecord(
            id: entry.map { "pass-\(Int($0.timeIntervalSince1970))" } ?? "\(journey.id)-\(Int(first.departure.timeIntervalSince1970))",
            start: start,
            end: max(start, stopped),
            origin: first.boardingStop?.name ?? journey.origin?.name ?? tr("Départ"),
            destination: complete ? (journey.destination?.name ?? alighting?.name ?? tr("Arrivée")) : (alighting?.name ?? tr("Arrivée")),
            lines: legs.compactMap(\.line),
            source: .guidance,
            distance: total > 0 ? total : nil,
            distanceByMode: total > 0 ? byMode : nil
        )
        // L'horaire prévu de la dernière descente, et le retard qu'on y a eu.
        let planned = alighting?.baseArrival ?? alighting?.baseDeparture
        if finished, let planned, let actual = alighting?.arrival {
            record.plannedArrival = planned
            record.arrivalDelay = actual.timeIntervalSince(planned)
        }
        record.stops = stops(after: last)
        record.validations = ([entry] + legs.map { passes.exits[$0.id] }).compactMap { $0 }
        record.journey = journey.id
        return record
    }

    /// Ce trajet guidé repose sur ce passage au portique ; sans liste de passages (aucun, ou ancienne version), le
    /// passage a eu lieu pendant le trajet.
    public func covers(_ validation: NavigoValidation) -> Bool {
        if let passes = validations, !passes.isEmpty {
            return passes.contains { abs($0.timeIntervalSince(validation.date)) < 2 }
        }
        return validation.date >= start.addingTimeInterval(-900) && validation.date <= end.addingTimeInterval(120)
    }

    /// L'arrivée dite par le voyageur : un arrêt de la ligne (l'heure, la distance et le retard suivent) ou un nom.
    public func choosingExit(_ name: String) -> TripRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        if let stops, let index = stops.firstIndex(where: { StationName.key($0.name) == StationName.key(trimmed) }) {
            return alighting(atStop: index)
        }
        return alighting(named: trimmed)
    }

    /// Le même trajet, enregistré à nouveau par le guidage : l'arrivée choisie par le voyageur reste.
    public func keepingExit(of previous: TripRecord) -> TripRecord {
        guard previous.exitChosen == true, !previous.destination.isEmpty else { return self }
        return choosingExit(previous.destination)
    }
}

/// Les trajets guidés enregistrés avant le découpage par passage au portique.
public enum TripTimeline {
    public struct Migration: Equatable, Sendable {
        public var trips: [TripRecord]
        public var validations: [NavigoValidation]
    }

    /// Un ancien trajet guidé qui a eu des passages au portique : s'il a une ligne sans passage pour la justifier (le
    /// funiculaire du 07/12), il laisse la place à ses passages, chacun avec sa ligne, dans l'ordre ; sinon il reste,
    /// rattaché à ses passages. Une ligne de métro, RER ou train qui suit une autre sans passage est une correspondance
    /// sans portique : elle va avec le passage d'avant.
    public static func migrate(trips: [TripRecord], validations: [NavigoValidation]) -> Migration {
        var trips = trips
        var validations = validations
        for record in trips where record.source == .guidance && record.validations == nil {
            let inside = validations.indices
                .filter { validations[$0].isExit != true && record.covers(validations[$0]) }
                .sorted { validations[$0].date < validations[$1].date }
            guard !inside.isEmpty else { continue }
            let plan = lines(record.lines, passes: inside.count)
            if plan.dropped.isEmpty {
                guard let index = trips.firstIndex(where: { $0.id == record.id }) else { continue }
                trips[index].validations = inside.map { validations[$0].date }
                continue
            }
            for (k, i) in inside.enumerated() {
                if validations[i].lines == nil, !plan.lines[k].isEmpty { validations[i].lines = plan.lines[k] }
                if validations[i].journey == nil { validations[i].journey = record.id }
            }
            trips.removeAll { $0.id == record.id }
        }
        return Migration(trips: trips, validations: validations)
    }

    /// Les lignes d'un ancien trajet guidé réparties sur ses passages au portique, dans l'ordre ; `dropped` : celles
    /// qu'aucun passage ne justifie.
    static func lines(_ lines: [LineInfo], passes: Int) -> (lines: [[LineInfo]], dropped: [LineInfo]) {
        guard passes > 0 else { return ([], lines) }
        var result = Array(repeating: [LineInfo](), count: passes)
        for k in 0..<min(passes, lines.count) { result[k] = [lines[k]] }
        var dropped: [LineInfo] = []
        if lines.count > passes {
            var previous = lines[passes - 1]
            var following = true
            for line in lines[passes...] {
                if following && previous.mode.staysInRailNetwork && line.mode.staysInRailNetwork {
                    result[passes - 1].append(line)
                    previous = line
                } else {
                    following = false
                    dropped.append(line)
                }
            }
        }
        return (result, dropped)
    }
}
