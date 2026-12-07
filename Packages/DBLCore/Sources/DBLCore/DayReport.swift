import Foundation

public struct MachineDayStats: Identifiable, Sendable {
    public var machine: Machine
    /// Pannes commencées pendant la journée.
    public var breakdowns: [Entry]
    /// Temps d'arrêt pendant les plages de travail (pannes commencées avant comprises).
    public var downtime: TimeInterval
    /// Morceaux de pannes dans les plages de travail, pour la frise.
    public var segments: [DateInterval]
    public var longest: TimeInterval
    /// Durée moyenne d'une panne terminée.
    public var mttr: TimeInterval?
    public var availability: Double?
    public var jams: Int
    public var refills: Int
    public var pallets: Int
    public var openBreakdown: Entry?
    /// Arrêts de prod pendant une panne de cette machine.
    public var productionStops: Int
    /// Temps de prod perdu attribué à cette machine.
    public var productionLost: TimeInterval
    /// Nettoyages commencés pendant la journée.
    public var cleanings: [Entry]
    /// Temps passé à l'arrêt pour nettoyage pendant les plages de travail.
    public var cleaningTime: TimeInterval
    public var cleaningSegments: [DateInterval]
    public var openCleaning: Entry?

    public var id: UUID { machine.id }
    public var isDown: Bool { openBreakdown != nil }
    public var isCleaning: Bool { openCleaning != nil }
    /// Temps à l'arrêt, pannes et nettoyages compris.
    public var stoppedTime: TimeInterval { downtime + cleaningTime }
}

/// Une cause d'arrêt de prod liée à une machine : sa panne ou son nettoyage.
struct MachineCause: Hashable {
    var machine: UUID
    var kind: EntryKind
}

public struct ConsumableStats: Identifiable, Sendable {
    public var machineID: UUID
    public var machineName: String
    public var consumable: Consumable
    public var refills: Int
    public var pallets: Int
    public var lastRefill: Date?
    public var lastPallet: Date?
    public var refillIntervals: [TimeInterval]
    public var palletIntervals: [TimeInterval]

    public var id: String { "\(machineID.uuidString)|\(consumable.id.uuidString)" }
    public var averageRefillInterval: TimeInterval? { refillIntervals.average }
    public var averagePalletInterval: TimeInterval? { palletIntervals.average }
}

public struct PersonalStats: Equatable, Sendable {
    public var count: Int
    public var total: TimeInterval
    public var longest: TimeInterval

    public init(count: Int = 0, total: TimeInterval = 0, longest: TimeInterval = 0) {
        self.count = count
        self.total = total
        self.longest = longest
    }

    public var average: TimeInterval? { count > 0 ? total / Double(count) : nil }

    mutating func add(_ other: PersonalStats) {
        count += other.count
        total += other.total
        longest = max(longest, other.longest)
    }
}

public struct ReasonStats: Identifiable, Sendable {
    public var reason: String
    public var count: Int
    public var downtime: TimeInterval
    public var id: String { reason }
}

public struct ZoneStats: Identifiable, Sendable {
    public var zone: String
    public var count: Int
    public var id: String { zone }
}

public struct ActionStats: Identifiable, Sendable {
    public var actionID: UUID?
    public var name: String
    public var symbol: String
    public var count: Int
    public var id: String { actionID?.uuidString ?? name }
}

public struct HourBucket: Identifiable, Sendable {
    public var hour: Int
    public var breakdowns: Int = 0
    public var jams: Int = 0
    public var conveyors: Int = 0
    public var supplies: Int = 0

    public var id: Int { hour }
    public var incidents: Int { breakdowns + jams + conveyors }

    mutating func add(_ other: HourBucket) {
        breakdowns += other.breakdowns
        jams += other.jams
        conveyors += other.conveyors
        supplies += other.supplies
    }
}

public let noReasonLabel = "Non renseignée"

/// Colis passés sur une machine pendant la journée.
public struct ParcelStats: Identifiable, Sendable {
    public var machine: Machine
    public var quantity: Int
    public var id: UUID { machine.id }
}

/// Temps de prod perdu attribué à une cause : la panne d'une machine, une palette, les poubelles…
public struct StopCauseStats: Identifiable, Sendable {
    public var cause: String
    /// La machine en panne, quand la cause est une panne.
    public var machineID: UUID?
    public var count: Int
    public var duration: TimeInterval

    public var id: String { cause }
}

/// Analyse des arrêts de prod d'une journée.
///
/// Le temps d'arrêt qui chevauche des pannes liées est attribué à ces machines (au prorata quand
/// plusieurs sont en panne en même temps) ; le reste va à la machine la plus en cause, sinon à ce qui
/// a été noté pendant l'arrêt (palette, poubelles, convoyeur…), sinon à la cause choisie.
struct StopAnalysis {
    var stops: [Entry] = []
    var duration: TimeInterval = 0
    var segments: [DateInterval] = []
    var lostByMachine: [UUID: TimeInterval] = [:]
    var stopsByMachine: [UUID: Int] = [:]
    var linkedBreakdowns = Set<UUID>()
    var causes: [StopCauseStats] = []

    init(entries: [Entry], candidates: [Entry], windows: [DateInterval], setup: Setup, now: Date) {
        stops = entries.filter { $0.kind == .stop }
        guard !stops.isEmpty else { return }
        var byID: [UUID: Entry] = [:]
        for entry in candidates { byID[entry.id] = entry }
        for entry in entries { byID[entry.id] = entry }
        var totals: [String: StopCauseStats] = [:]
        for stop in stops {
            let interval = stop.interval(now: now)
            let pieces = windows.compactMap { window -> DateInterval? in
                guard let overlap = interval.intersection(with: window), overlap.duration > 0 else { return nil }
                return overlap
            }
            let total = pieces.reduce(0) { $0 + $1.duration }
            duration += total
            segments += pieces
            let linked = (stop.linkedIDs ?? []).compactMap { byID[$0] }
            let machineStops = linked.filter { $0.kind.stopsMachine }
            var overlapByCause: [MachineCause: TimeInterval] = [:]
            var overlaps: [DateInterval] = []
            for machineStop in machineStops {
                if machineStop.kind == .breakdown { linkedBreakdowns.insert(machineStop.id) }
                let span = machineStop.interval(now: now)
                for piece in pieces {
                    guard let overlap = piece.intersection(with: span), overlap.duration > 0 else { continue }
                    overlaps.append(overlap)
                    if let machine = machineStop.machineID {
                        overlapByCause[MachineCause(machine: machine, kind: machineStop.kind), default: 0] += overlap.duration
                    }
                }
            }
            for machine in Set(machineStops.compactMap(\.machineID)) { stopsByMachine[machine, default: 0] += 1 }

            let union = WorkDay.merge(overlaps).reduce(0) { $0 + $1.duration }
            let rawSum = overlapByCause.values.reduce(0, +)
            let scale = rawSum > 0 ? union / rawSum : 0
            var attributed = overlapByCause.mapValues { $0 * scale }
            var others: [String: TimeInterval] = [:]
            let remaining = max(0, total - union)
            if remaining > 0 {
                let fallback = machineStops.first.flatMap { first in first.machineID.map { MachineCause(machine: $0, kind: first.kind) } }
                if let reason = stop.reason {
                    // La cause choisie passe avant ce que l'app a lié tout seule.
                    others[reason, default: 0] += remaining
                } else if let top = overlapByCause.max(by: { $0.value < $1.value })?.key ?? fallback {
                    attributed[top, default: 0] += remaining
                } else {
                    others[Self.cause(of: stop, linked: linked, setup: setup), default: 0] += remaining
                }
            }
            for (cause, seconds) in attributed where seconds > 0 {
                lostByMachine[cause.machine, default: 0] += seconds
                let machineName = setup.machine(cause.machine)?.name ?? "machine supprimée"
                let name = cause.kind == .cleaning ? "Nettoyage · \(machineName)" : "Panne · \(machineName)"
                var stats = totals[name] ?? StopCauseStats(cause: name, machineID: cause.machine, count: 0, duration: 0)
                stats.count += 1
                stats.duration += seconds
                totals[name] = stats
            }
            for (name, seconds) in others {
                var stats = totals[name] ?? StopCauseStats(cause: name, machineID: nil, count: 0, duration: 0)
                stats.count += 1
                stats.duration += seconds
                totals[name] = stats
            }
        }
        causes = totals.values.sorted { ($0.duration, $1.cause) > ($1.duration, $0.cause) }
    }

    /// Cause d'un arrêt sans panne ni cause choisie : ce qui a été noté pendant l'arrêt (les remplissages,
    /// gestes courants, ne comptent pas).
    static func cause(of stop: Entry, linked: [Entry], setup: Setup) -> String {
        let events = linked.filter { Journal.stopCauseKinds.contains($0.kind) }.sorted { $0.start < $1.start }
        if let first = events.first {
            switch first.kind {
            case .pallet: return setup.consumable(first.consumableID, machineID: first.machineID)?.supplyUnit.change ?? "Changement de palette"
            case .conveyor: return "Convoyeur"
            case .jam: return "Bourrage"
            case .custom: return setup.action(first.actionID)?.name ?? "Action"
            default: break
            }
        }
        if let personal = linked.first(where: { $0.kind.isPersonal }) { return personal.kind.label }
        return stop.reason ?? noReasonLabel
    }
}
public let noZoneLabel = "Non précisée"

/// Bilan d'une journée de travail.
public struct DayReport: Identifiable, Sendable {
    public var day: Date
    public var windows: [DateInterval]
    public var activeDuration: TimeInterval
    public var shifts: [Entry]
    public var start: Date?
    /// Fin du dernier poste ; nulle si un poste est en cours.
    public var end: Date?
    public var isOngoing: Bool
    public var entries: [Entry]
    public var machines: [MachineDayStats]
    public var consumables: [ConsumableStats]
    public var reasons: [ReasonStats]
    public var zones: [ZoneStats]
    public var actions: [ActionStats]
    public var hours: [HourBucket]
    public var toilet: PersonalStats
    public var pause: PersonalStats
    public var conveyorCount: Int
    public var notes: [Entry]
    /// Arrêts de prod de la journée.
    public var stops: [Entry]
    /// Temps de prod perdu pendant les plages de travail.
    public var stopDuration: TimeInterval
    public var stopSegments: [DateInterval]
    public var stopCauses: [StopCauseStats]
    /// Pannes de la journée pendant lesquelles la prod était stoppée.
    public var breakdownsStoppingProd: Int
    /// Colis comptés en fin de poste, par machine.
    public var parcels: [ParcelStats]

    public var id: Date { day }
    public var stopCount: Int { stops.count }
    public var openStop: Entry? { stops.last { $0.end == nil } }

    /// Total des colis, ou nil s'ils n'ont pas été notés.
    public var parcelTotal: Int? { parcels.isEmpty ? nil : parcels.reduce(0) { $0 + $1.quantity } }
    /// Temps de poste pendant lequel la prod tournait.
    public var runningDuration: TimeInterval { max(0, activeDuration - stopDuration) }
    /// Colis par heure de poste.
    public var parcelsPerHour: Double? {
        guard let total = parcelTotal, activeDuration >= 600 else { return nil }
        return Double(total) / (activeDuration / 3600)
    }
    /// Colis par heure où la prod tournait.
    public var parcelsPerRunningHour: Double? {
        guard let total = parcelTotal, runningDuration >= 600 else { return nil }
        return Double(total) / (runningDuration / 3600)
    }
    /// Colis qui auraient pu passer pendant les arrêts de prod, au rythme du reste du poste.
    public var parcelsLostEstimate: Int? {
        guard let rate = parcelsPerRunningHour, stopDuration > 0 else { return nil }
        return Int((rate * stopDuration / 3600).rounded())
    }

    /// Taux de marche de la prod : 1 − temps de prod perdu / temps de poste.
    public var productionAvailability: Double? {
        activeDuration > 0 ? max(0, 1 - stopDuration / activeDuration) : nil
    }

    public var hasActivity: Bool { !entries.isEmpty || !shifts.isEmpty }
    public var breakdownCount: Int { machines.reduce(0) { $0 + $1.breakdowns.count } }
    /// Temps de panne des machines.
    public var totalDowntime: TimeInterval { machines.reduce(0) { $0 + $1.downtime } }
    public var totalCleaningTime: TimeInterval { machines.reduce(0) { $0 + $1.cleaningTime } }
    /// Temps à l'arrêt des machines, pannes et nettoyages compris.
    public var totalStoppedTime: TimeInterval { totalDowntime + totalCleaningTime }
    public var cleaningCount: Int { machines.reduce(0) { $0 + $1.cleanings.count } }
    public var jamCount: Int { machines.reduce(0) { $0 + $1.jams } }
    public var refillCount: Int { entries.filter { $0.kind == .refill }.count }
    public var palletCount: Int { entries.filter { $0.kind == .pallet }.count }
    public var incidentCount: Int { hours.reduce(0) { $0 + $1.incidents } }

    /// Disponibilité de l'ensemble des machines : 1 − arrêts (pannes et nettoyages) / (machines × temps de poste).
    public var availability: Double? {
        guard activeDuration > 0, !machines.isEmpty else { return nil }
        let capacity = activeDuration * Double(machines.count)
        return max(0, 1 - totalStoppedTime / capacity)
    }

    public func stats(for machineID: UUID) -> MachineDayStats? {
        machines.first { $0.machine.id == machineID }
    }

    public func consumableStats(machineID: UUID, consumableID: UUID) -> ConsumableStats? {
        consumables.first { $0.machineID == machineID && $0.consumable.id == consumableID }
    }

    public func count(_ kind: EntryKind, machineID: UUID? = nil, consumableID: UUID? = nil, actionID: UUID? = nil) -> Int {
        entries.filter { entry in
            entry.kind == kind
                && (machineID == nil || entry.machineID == machineID)
                && (consumableID == nil || entry.consumableID == consumableID)
                && (actionID == nil || entry.actionID == actionID)
        }.count
    }

    public func last(_ kind: EntryKind, machineID: UUID? = nil) -> Entry? {
        entries.last { $0.kind == kind && (machineID == nil || $0.machineID == machineID) }
    }

    init(workDay: WorkDay, setup: Setup, index: BreakdownIndex, calendar: Calendar, now: Date) {
        day = workDay.day
        shifts = workDay.shifts
        entries = workDay.entries
        isOngoing = workDay.isOngoing
        let windows = workDay.windows(now: now)
        self.windows = windows
        activeDuration = windows.reduce(0) { $0 + $1.duration }
        start = workDay.shifts.map(\.start).min() ?? workDay.entries.first?.start
        if workDay.isOngoing {
            end = nil
        } else {
            end = workDay.shifts.compactMap(\.end).max() ?? windows.last?.end
        }

        let entries = workDay.entries
        let referenced = Set(entries.compactMap(\.machineID))
        let machineList = setup.machines.filter { !$0.isArchived || referenced.contains($0.id) }
        let candidates: [Entry]
        if let first = windows.first, let last = windows.last {
            candidates = index.candidates(from: first.start, to: last.end)
        } else {
            candidates = []
        }

        let stopAnalysis = StopAnalysis(entries: entries, candidates: candidates, windows: windows, setup: setup, now: now)
        var machines: [MachineDayStats] = []
        var consumables: [ConsumableStats] = []
        var reasonCounts: [String: (count: Int, downtime: TimeInterval)] = [:]
        for machine in machineList {
            let started = entries.filter { $0.kind == .breakdown && $0.machineID == machine.id }
            var downtime: TimeInterval = 0
            var segments: [DateInterval] = []
            for breakdown in candidates where breakdown.kind == .breakdown && breakdown.machineID == machine.id {
                let interval = breakdown.interval(now: now)
                for window in windows {
                    if let overlap = interval.intersection(with: window), overlap.duration > 0 {
                        downtime += overlap.duration
                        segments.append(overlap)
                    }
                }
            }
            let closed = started.filter { $0.end != nil }.map { $0.duration(now: now) }
            for breakdown in started {
                let key = breakdown.reason ?? noReasonLabel
                let current = reasonCounts[key] ?? (0, 0)
                reasonCounts[key] = (current.count + 1, current.downtime + breakdown.duration(now: now))
            }
            let machineEntries = entries.filter { $0.machineID == machine.id }
            var cleaningTime: TimeInterval = 0
            var cleaningSegments: [DateInterval] = []
            for cleaning in candidates where cleaning.kind == .cleaning && cleaning.machineID == machine.id {
                let interval = cleaning.interval(now: now)
                for window in windows {
                    if let overlap = interval.intersection(with: window), overlap.duration > 0 {
                        cleaningTime += overlap.duration
                        cleaningSegments.append(overlap)
                    }
                }
            }
            let availability: Double? = activeDuration > 0 ? max(0, 1 - (downtime + cleaningTime) / activeDuration) : nil
            let isCurrent = workDay.isOngoing || workDay.day == calendar.startOfDay(for: now)
            let openBreakdown = candidates.last { $0.kind == .breakdown && $0.machineID == machine.id && $0.end == nil }
            let openCleaning = candidates.last { $0.kind == .cleaning && $0.machineID == machine.id && $0.end == nil }
            machines.append(MachineDayStats(
                machine: machine,
                breakdowns: started,
                downtime: downtime,
                segments: segments,
                longest: started.map { $0.duration(now: now) }.max() ?? 0,
                mttr: closed.average,
                availability: availability,
                jams: machineEntries.filter { $0.kind == .jam }.count,
                refills: machineEntries.filter { $0.kind == .refill }.count,
                pallets: machineEntries.filter { $0.kind == .pallet }.count,
                openBreakdown: isCurrent ? openBreakdown : nil,
                productionStops: stopAnalysis.stopsByMachine[machine.id] ?? 0,
                productionLost: stopAnalysis.lostByMachine[machine.id] ?? 0,
                cleanings: entries.filter { $0.kind == .cleaning && $0.machineID == machine.id },
                cleaningTime: cleaningTime,
                cleaningSegments: cleaningSegments,
                openCleaning: isCurrent ? openCleaning : nil
            ))
            for consumable in machine.consumables {
                let refills = machineEntries.filter { $0.kind == .refill && $0.consumableID == consumable.id }
                let pallets = machineEntries.filter { $0.kind == .pallet && $0.consumableID == consumable.id }
                consumables.append(ConsumableStats(
                    machineID: machine.id,
                    machineName: machine.name,
                    consumable: consumable,
                    refills: refills.count,
                    pallets: pallets.count,
                    lastRefill: refills.last?.start,
                    lastPallet: pallets.last?.start,
                    refillIntervals: refills.map(\.start).gaps,
                    palletIntervals: pallets.map(\.start).gaps
                ))
            }
        }
        self.machines = machines
        self.consumables = consumables
        stops = stopAnalysis.stops
        stopDuration = stopAnalysis.duration
        stopSegments = stopAnalysis.segments
        stopCauses = stopAnalysis.causes
        breakdownsStoppingProd = entries.filter { $0.kind == .breakdown && stopAnalysis.linkedBreakdowns.contains($0.id) }.count
        var parcelTotals: [UUID: Int] = [:]
        for entry in entries where entry.kind == .count {
            guard let machineID = entry.machineID, let quantity = entry.quantity else { continue }
            parcelTotals[machineID, default: 0] += quantity
        }
        parcels = setup.machines.compactMap { machine in
            parcelTotals[machine.id].map { ParcelStats(machine: machine, quantity: $0) }
        }
        reasons = reasonCounts
            .map { ReasonStats(reason: $0.key, count: $0.value.count, downtime: $0.value.downtime) }
            .sorted { ($0.count, $0.downtime, $1.reason) > ($1.count, $1.downtime, $0.reason) }

        let conveyors = entries.filter { $0.kind == .conveyor }
        conveyorCount = conveyors.count
        var zoneCounts: [String: Int] = [:]
        for entry in conveyors { zoneCounts[entry.reason ?? noZoneLabel, default: 0] += 1 }
        zones = zoneCounts
            .map { ZoneStats(zone: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.zone) > ($1.count, $0.zone) }

        var actionCounts: [String: ActionStats] = [:]
        for entry in entries where entry.kind == .custom {
            let action = setup.action(entry.actionID)
            let key = entry.actionID?.uuidString ?? "?"
            var stats = actionCounts[key] ?? ActionStats(
                actionID: entry.actionID,
                name: action?.name ?? "Action supprimée",
                symbol: action?.symbol ?? EntryKind.custom.symbol,
                count: 0
            )
            stats.count += 1
            actionCounts[key] = stats
        }
        actions = actionCounts.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }

        var hours = (0..<24).map { HourBucket(hour: $0) }
        for entry in entries {
            let hour = calendar.component(.hour, from: entry.start)
            guard hours.indices.contains(hour) else { continue }
            switch entry.kind {
            case .breakdown: hours[hour].breakdowns += 1
            case .jam: hours[hour].jams += 1
            case .conveyor: hours[hour].conveyors += 1
            case .refill, .pallet: hours[hour].supplies += 1
            default: break
            }
        }
        self.hours = hours

        toilet = Self.personal(entries.filter { $0.kind == .toilet }, now: now)
        pause = Self.personal(entries.filter { $0.kind == .pause }, now: now)
        notes = entries.filter { $0.kind == .note }
    }

    static func personal(_ entries: [Entry], now: Date) -> PersonalStats {
        let durations = entries.map { $0.duration(now: now) }
        return PersonalStats(count: entries.count, total: durations.reduce(0, +), longest: durations.max() ?? 0)
    }
}

extension Array where Element == TimeInterval {
    var average: TimeInterval? {
        isEmpty ? nil : reduce(0, +) / Double(count)
    }

    var median: TimeInterval? {
        guard !isEmpty else { return nil }
        let sorted = self.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

extension Array where Element == Date {
    /// Écarts entre dates consécutives (dates triées).
    var gaps: [TimeInterval] {
        guard count > 1 else { return [] }
        return (1..<count).map { self[$0].timeIntervalSince(self[$0 - 1]) }
    }
}
