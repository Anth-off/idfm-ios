import Foundation

/// Une journée de travail : les postes commencés ce jour-là et les entrées qui s'y rattachent.
/// Un poste de nuit (21 h → 5 h) reste entièrement sur le jour où il a commencé.
public struct WorkDay: Identifiable, Equatable, Sendable {
    /// Minuit du jour (calendrier local).
    public var day: Date
    public var shifts: [Entry]
    /// Entrées hors postes, triées par début.
    public var entries: [Entry]

    public init(day: Date, shifts: [Entry] = [], entries: [Entry] = []) {
        self.day = day
        self.shifts = shifts
        self.entries = entries
    }

    public var id: Date { day }

    public var isOngoing: Bool { shifts.contains { $0.end == nil } }

    /// Plages de travail : les postes, ou à défaut de la première à la dernière action.
    public func windows(now: Date) -> [DateInterval] {
        if !shifts.isEmpty {
            return Self.merge(shifts.map { $0.interval(now: now) })
        }
        guard let first = entries.first else { return [] }
        var end = first.start
        for entry in entries {
            end = max(end, entry.isOpen ? max(entry.start, now) : (entry.end ?? entry.start))
        }
        return [DateInterval(start: first.start, end: end)]
    }

    static func merge(_ intervals: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, interval.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                result.append(interval)
            }
        }
        return result
    }
}

public enum WorkDayBuilder {
    /// Regroupe des entrées (triées par début) en journées de travail, de la plus ancienne à la plus récente.
    public static func build(entries: [Entry], calendar: Calendar, now: Date) -> [WorkDay] {
        let shifts = entries.filter { $0.kind == .shift }.sorted { $0.start < $1.start }
        let ends = shifts.map { $0.effectiveEnd(now: now) }
        var days: [Date: WorkDay] = [:]
        for shift in shifts {
            let day = calendar.startOfDay(for: shift.start)
            days[day, default: WorkDay(day: day)].shifts.append(shift)
        }
        for entry in entries where entry.kind != .shift {
            let day = attribute(entry, shifts: shifts, ends: ends, calendar: calendar)
            days[day, default: WorkDay(day: day)].entries.append(entry)
        }
        return days.values.sorted { $0.day < $1.day }
    }

    /// Le jour du poste qui contient l'entrée, sinon le jour calendaire de l'entrée.
    static func attribute(_ entry: Entry, shifts: [Entry], ends: [Date], calendar: Calendar) -> Date {
        var low = 0
        var high = shifts.count
        while low < high {
            let mid = (low + high) / 2
            if shifts[mid].start <= entry.start {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var i = low - 1
        var checked = 0
        while i >= 0, checked < 4 {
            if entry.start <= ends[i] {
                return calendar.startOfDay(for: shifts[i].start)
            }
            i -= 1
            checked += 1
        }
        return calendar.startOfDay(for: entry.start)
    }
}

/// Les arrêts de machine (pannes, nettoyages) triés par début, pour retrouver vite ceux qui chevauchent une journée.
struct BreakdownIndex {
    let sorted: [Entry]
    let open: [Entry]

    init(entries: [Entry]) {
        sorted = entries.filter { $0.kind.stopsMachine }.sorted { $0.start < $1.start }
        open = sorted.filter { $0.end == nil }
    }

    /// Pannes susceptibles de chevaucher [from, to] (les pannes de plus de 7 jours non closes comprises).
    func candidates(from: Date, to: Date) -> [Entry] {
        let low = sorted.lowerBound(start: from.addingTimeInterval(-7 * 86_400))
        let high = sorted.lowerBound(start: to.addingTimeInterval(1))
        var result = low < high ? Array(sorted[low..<high]) : []
        let ids = Set(result.map(\.id))
        for entry in open where !ids.contains(entry.id) && entry.start < to {
            result.append(entry)
        }
        return result
    }
}

extension Journal {
    /// Toutes les journées de travail, de la plus ancienne à la plus récente.
    public func workDays(now: Date, calendar: Calendar) -> [WorkDay] {
        WorkDayBuilder.build(entries: entries, calendar: calendar, now: now)
    }

    /// La journée à afficher en ce moment : celle du poste en cours, ou du poste fini il y a moins de 10 h,
    /// sinon aujourd'hui.
    public func focusDay(now: Date, calendar: Calendar) -> Date {
        if let open = openShift {
            return calendar.startOfDay(for: open.start)
        }
        if let last = entries.last(where: { $0.kind == .shift }), let end = last.end,
           now.timeIntervalSince(end) < 10 * 3600 {
            return calendar.startOfDay(for: last.start)
        }
        return calendar.startOfDay(for: now)
    }

    /// La journée de travail `day` (minuit), construite à partir des entrées voisines seulement.
    public func workDay(_ day: Date, now: Date, calendar: Calendar) -> WorkDay {
        let start = calendar.startOfDay(for: day)
        let from = entries.lowerBound(start: start.addingTimeInterval(-36 * 3600))
        let to = entries.lowerBound(start: start.addingTimeInterval(60 * 3600))
        let slice = from < to ? Array(entries[from..<to]) : []
        let days = WorkDayBuilder.build(entries: slice, calendar: calendar, now: now)
        return days.first { $0.day == start } ?? WorkDay(day: start)
    }

    public func dayReport(_ day: Date, now: Date, calendar: Calendar) -> DayReport {
        let workDay = workDay(day, now: now, calendar: calendar)
        let index = BreakdownIndex(entries: entries)
        return DayReport(workDay: workDay, setup: setup, index: index, calendar: calendar, now: now)
    }
}
