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

    public var id: UUID { machine.id }
    public var isDown: Bool { openBreakdown != nil }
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

    public var id: Date { day }

    public var hasActivity: Bool { !entries.isEmpty || !shifts.isEmpty }
    public var breakdownCount: Int { machines.reduce(0) { $0 + $1.breakdowns.count } }
    public var totalDowntime: TimeInterval { machines.reduce(0) { $0 + $1.downtime } }
    public var jamCount: Int { machines.reduce(0) { $0 + $1.jams } }
    public var refillCount: Int { entries.filter { $0.kind == .refill }.count }
    public var palletCount: Int { entries.filter { $0.kind == .pallet }.count }
    public var incidentCount: Int { hours.reduce(0) { $0 + $1.incidents } }

    /// Disponibilité de l'ensemble des machines : 1 − arrêts / (machines × temps de poste).
    public var availability: Double? {
        guard activeDuration > 0, !machines.isEmpty else { return nil }
        let capacity = activeDuration * Double(machines.count)
        return max(0, 1 - totalDowntime / capacity)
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

        var machines: [MachineDayStats] = []
        var consumables: [ConsumableStats] = []
        var reasonCounts: [String: (count: Int, downtime: TimeInterval)] = [:]
        for machine in machineList {
            let started = entries.filter { $0.kind == .breakdown && $0.machineID == machine.id }
            var downtime: TimeInterval = 0
            var segments: [DateInterval] = []
            for breakdown in candidates where breakdown.machineID == machine.id {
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
            let availability: Double? = activeDuration > 0 ? max(0, 1 - downtime / activeDuration) : nil
            let openBreakdown = candidates.last { $0.machineID == machine.id && $0.end == nil }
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
                openBreakdown: workDay.isOngoing || workDay.day == calendar.startOfDay(for: now) ? openBreakdown : nil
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
