import Foundation

public struct MachinePeriodStats: Identifiable, Sendable {
    public var machine: Machine
    public var breakdowns: Int
    public var downtime: TimeInterval
    public var activeDuration: TimeInterval
    public var repairDurations: [TimeInterval]
    public var longest: TimeInterval
    public var jams: Int
    public var refills: Int
    public var pallets: Int
    public var productionStops: Int
    public var productionLost: TimeInterval
    public var cleanings: Int
    public var cleaningTime: TimeInterval

    public var id: UUID { machine.id }
    public var mttr: TimeInterval? { repairDurations.average }
    /// Part du temps où la machine tournait (pannes et nettoyages exclus).
    public var availability: Double? {
        activeDuration > 0 ? max(0, 1 - (downtime + cleaningTime) / activeDuration) : nil
    }
}

public struct ConsumablePeriodStats: Identifiable, Sendable {
    public var machineID: UUID
    public var machineName: String
    public var consumable: Consumable
    public var refills: Int
    public var pallets: Int
    public var refillIntervals: [TimeInterval]
    public var palletIntervals: [TimeInterval]

    public var id: String { "\(machineID.uuidString)|\(consumable.id.uuidString)" }
    public var averageRefillInterval: TimeInterval? { refillIntervals.average }
    public var averagePalletInterval: TimeInterval? { palletIntervals.average }
}

public struct WeekdayBucket: Identifiable, Sendable {
    /// 1 = lundi … 7 = dimanche.
    public var weekday: Int
    public var label: String
    public var days: Int
    public var incidents: Int
    public var downtime: TimeInterval

    public var id: Int { weekday }
    public var incidentsPerDay: Double { days > 0 ? Double(incidents) / Double(days) : 0 }
}

public struct LongestBreakdown: Sendable {
    public var entry: Entry
    public var machineName: String
    public var duration: TimeInterval
}

/// Bilan d'une période (7 jours, 30 jours, tout…).
public struct PeriodReport: Sendable {
    /// Journées avec activité, de la plus ancienne à la plus récente.
    public var days: [DayReport]
    public var activeDuration: TimeInterval
    public var machines: [MachinePeriodStats]
    public var consumables: [ConsumablePeriodStats]
    public var reasons: [ReasonStats]
    public var zones: [ZoneStats]
    public var actions: [ActionStats]
    public var hours: [HourBucket]
    public var weekdays: [WeekdayBucket]
    public var toilet: PersonalStats
    public var pause: PersonalStats
    public var conveyorCount: Int
    public var repairDurations: [TimeInterval]
    public var longest: LongestBreakdown?
    /// Disponibilité de la période précédente de même longueur (pour la tendance).
    public var previousAvailability: Double?
    public var stopCauses: [StopCauseStats]

    public var stopCount: Int { days.reduce(0) { $0 + $1.stopCount } }
    public var stopDuration: TimeInterval { days.reduce(0) { $0 + $1.stopDuration } }
    public var breakdownsStoppingProd: Int { days.reduce(0) { $0 + $1.breakdownsStoppingProd } }

    /// Journées où les colis ont été notés.
    public var parcelDays: [DayReport] { days.filter { $0.parcelTotal != nil } }
    public var parcelTotal: Int? {
        let counted = parcelDays
        return counted.isEmpty ? nil : counted.reduce(0) { $0 + ($1.parcelTotal ?? 0) }
    }
    public var parcelsPerShift: Double? {
        guard let total = parcelTotal, !parcelDays.isEmpty else { return nil }
        return Double(total) / Double(parcelDays.count)
    }
    public var parcelsPerHour: Double? {
        let active = parcelDays.reduce(0) { $0 + $1.activeDuration }
        guard let total = parcelTotal, active >= 600 else { return nil }
        return Double(total) / (active / 3600)
    }
    public var parcelsPerRunningHour: Double? {
        let running = parcelDays.reduce(0) { $0 + $1.runningDuration }
        guard let total = parcelTotal, running >= 600 else { return nil }
        return Double(total) / (running / 3600)
    }
    public var parcelsLostEstimate: Int? {
        let lost = parcelDays.compactMap(\.parcelsLostEstimate)
        return lost.isEmpty ? nil : lost.reduce(0, +)
    }
    /// Colis par machine sur la période.
    public var parcelsByMachine: [ParcelStats] {
        var order: [UUID] = []
        var totals: [UUID: ParcelStats] = [:]
        for day in parcelDays {
            for stats in day.parcels {
                if totals[stats.machine.id] == nil {
                    order.append(stats.machine.id)
                    totals[stats.machine.id] = ParcelStats(machine: stats.machine, quantity: 0)
                }
                totals[stats.machine.id]?.quantity += stats.quantity
            }
        }
        return order.compactMap { totals[$0] }
    }
    public var bestParcelDay: DayReport? {
        parcelDays.max { ($0.parcelTotal ?? 0) < ($1.parcelTotal ?? 0) }
    }

    /// Taux de marche de la prod sur la période.
    public var productionAvailability: Double? {
        activeDuration > 0 ? max(0, 1 - stopDuration / activeDuration) : nil
    }

    public var breakdownCount: Int { machines.reduce(0) { $0 + $1.breakdowns } }
    public var totalDowntime: TimeInterval { machines.reduce(0) { $0 + $1.downtime } }
    public var totalCleaningTime: TimeInterval { machines.reduce(0) { $0 + $1.cleaningTime } }
    public var totalStoppedTime: TimeInterval { totalDowntime + totalCleaningTime }
    public var cleaningCount: Int { machines.reduce(0) { $0 + $1.cleanings } }
    public var jamCount: Int { machines.reduce(0) { $0 + $1.jams } }
    public var refillCount: Int { days.reduce(0) { $0 + $1.refillCount } }
    public var palletCount: Int { days.reduce(0) { $0 + $1.palletCount } }
    public var incidentCount: Int { hours.reduce(0) { $0 + $1.incidents } }
    public var mttr: TimeInterval? { repairDurations.average }
    public var medianRepair: TimeInterval? { repairDurations.median }
    public var dayCount: Int { days.count }

    public var availability: Double? { Self.availability(of: days) }

    /// Meilleure et pire journée terminée (au moins 1 h de poste).
    public var bestDay: DayReport? {
        completedDays.max { ($0.availability ?? 0) < ($1.availability ?? 0) }
    }

    public var worstDay: DayReport? {
        completedDays.min { ($0.availability ?? 0) < ($1.availability ?? 0) }
    }

    var completedDays: [DayReport] {
        days.filter { !$0.isOngoing && $0.activeDuration >= 3600 && $0.availability != nil }
    }

    static func availability(of days: [DayReport]) -> Double? {
        var capacity: TimeInterval = 0
        var downtime: TimeInterval = 0
        for day in days {
            capacity += day.activeDuration * Double(day.machines.count)
            downtime += day.totalStoppedTime
        }
        return capacity > 0 ? max(0, 1 - downtime / capacity) : nil
    }

    public init(days: [DayReport], previous: [DayReport] = [], calendar: Calendar) {
        self.days = days
        previousAvailability = previous.isEmpty ? nil : Self.availability(of: previous)
        activeDuration = days.reduce(0) { $0 + $1.activeDuration }

        var machineOrder: [UUID] = []
        var machineStats: [UUID: MachinePeriodStats] = [:]
        var consumableOrder: [String] = []
        var consumableStats: [String: ConsumablePeriodStats] = [:]
        var reasonTotals: [String: ReasonStats] = [:]
        var zoneTotals: [String: Int] = [:]
        var actionTotals: [String: ActionStats] = [:]
        var hours = (0..<24).map { HourBucket(hour: $0) }
        var weekdays = (1...7).map { WeekdayBucket(weekday: $0, label: Fmt.weekdayName($0), days: 0, incidents: 0, downtime: 0) }
        var toilet = PersonalStats()
        var pause = PersonalStats()
        var conveyors = 0
        var repairs: [TimeInterval] = []
        var longest: LongestBreakdown?
        var causeTotals: [String: StopCauseStats] = [:]

        for day in days {
            for m in day.machines {
                if machineStats[m.machine.id] == nil { machineOrder.append(m.machine.id) }
                var stats = machineStats[m.machine.id] ?? MachinePeriodStats(
                    machine: m.machine, breakdowns: 0, downtime: 0, activeDuration: 0,
                    repairDurations: [], longest: 0, jams: 0, refills: 0, pallets: 0,
                    productionStops: 0, productionLost: 0, cleanings: 0, cleaningTime: 0
                )
                stats.breakdowns += m.breakdowns.count
                stats.downtime += m.downtime
                stats.activeDuration += day.activeDuration
                stats.jams += m.jams
                stats.refills += m.refills
                stats.pallets += m.pallets
                stats.productionStops += m.productionStops
                stats.productionLost += m.productionLost
                stats.cleanings += m.cleanings.count
                stats.cleaningTime += m.cleaningTime
                for breakdown in m.breakdowns {
                    guard let end = breakdown.end else { continue }
                    let duration = end.timeIntervalSince(breakdown.start)
                    repairs.append(duration)
                    stats.repairDurations.append(duration)
                    stats.longest = max(stats.longest, duration)
                    if duration > (longest?.duration ?? 0) {
                        longest = LongestBreakdown(entry: breakdown, machineName: m.machine.name, duration: duration)
                    }
                }
                machineStats[m.machine.id] = stats
            }
            for c in day.consumables {
                if consumableStats[c.id] == nil { consumableOrder.append(c.id) }
                var stats = consumableStats[c.id] ?? ConsumablePeriodStats(
                    machineID: c.machineID, machineName: c.machineName, consumable: c.consumable,
                    refills: 0, pallets: 0, refillIntervals: [], palletIntervals: []
                )
                stats.refills += c.refills
                stats.pallets += c.pallets
                stats.refillIntervals += c.refillIntervals
                stats.palletIntervals += c.palletIntervals
                consumableStats[c.id] = stats
            }
            for r in day.reasons {
                var total = reasonTotals[r.reason] ?? ReasonStats(reason: r.reason, count: 0, downtime: 0)
                total.count += r.count
                total.downtime += r.downtime
                reasonTotals[r.reason] = total
            }
            for z in day.zones { zoneTotals[z.zone, default: 0] += z.count }
            for cause in day.stopCauses {
                var total = causeTotals[cause.cause] ?? StopCauseStats(cause: cause.cause, machineID: cause.machineID, count: 0, duration: 0)
                total.count += cause.count
                total.duration += cause.duration
                causeTotals[cause.cause] = total
            }
            for a in day.actions {
                var total = actionTotals[a.id] ?? ActionStats(actionID: a.actionID, name: a.name, symbol: a.symbol, count: 0)
                total.count += a.count
                actionTotals[a.id] = total
            }
            for bucket in day.hours { hours[bucket.hour].add(bucket) }
            let weekday = Fmt.mondayBasedWeekday(day.day, calendar: calendar)
            weekdays[weekday - 1].days += 1
            weekdays[weekday - 1].incidents += day.incidentCount
            weekdays[weekday - 1].downtime += day.totalDowntime
            toilet.add(day.toilet)
            pause.add(day.pause)
            conveyors += day.conveyorCount
        }

        machines = machineOrder.compactMap { machineStats[$0] }
        consumables = consumableOrder.compactMap { consumableStats[$0] }
        reasons = reasonTotals.values.sorted { ($0.count, $0.downtime, $1.reason) > ($1.count, $1.downtime, $0.reason) }
        zones = zoneTotals.map { ZoneStats(zone: $0.key, count: $0.value) }.sorted { ($0.count, $1.zone) > ($1.count, $0.zone) }
        actions = actionTotals.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
        self.hours = hours
        self.weekdays = weekdays
        self.toilet = toilet
        self.pause = pause
        conveyorCount = conveyors
        repairDurations = repairs
        self.longest = longest
        stopCauses = causeTotals.values.sorted { ($0.duration, $1.cause) > ($1.duration, $0.cause) }
    }
}

extension Journal {
    /// Bilan des `lastDays` derniers jours (aujourd'hui compris), ou de tout l'historique si nil.
    public func periodReport(lastDays: Int?, now: Date, calendar: Calendar) -> PeriodReport {
        let today = calendar.startOfDay(for: now)
        let index = BreakdownIndex(entries: entries)
        guard let lastDays, lastDays > 0 else {
            let days = WorkDayBuilder.build(entries: entries, calendar: calendar, now: now)
                .map { DayReport(workDay: $0, setup: setup, index: index, calendar: calendar, now: now) }
                .filter(\.hasActivity)
            return PeriodReport(days: days, calendar: calendar)
        }
        let cutoff = calendar.date(byAdding: .day, value: -(lastDays - 1), to: today) ?? today
        let previousCutoff = calendar.date(byAdding: .day, value: -lastDays, to: cutoff) ?? cutoff
        let from = entries.lowerBound(start: previousCutoff.addingTimeInterval(-36 * 3600))
        let slice = Array(entries[from...])
        let all = WorkDayBuilder.build(entries: slice, calendar: calendar, now: now)
            .filter { $0.day >= previousCutoff }
            .map { DayReport(workDay: $0, setup: setup, index: index, calendar: calendar, now: now) }
            .filter(\.hasActivity)
        let current = all.filter { $0.day >= cutoff }
        let previous = all.filter { $0.day < cutoff }
        return PeriodReport(days: current, previous: previous, calendar: calendar)
    }
}
