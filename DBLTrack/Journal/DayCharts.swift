import Charts
import DBLCore
import SwiftUI

struct TimelineSegment: Identifiable {
    let id = UUID()
    let row: String
    let start: Date
    let end: Date
    let color: Color
}

struct TimelinePoint: Identifiable {
    let id: UUID
    let row: String
    let date: Date
    let color: Color
}

/// Frise de la journée : pannes par machine, pauses perso, et chaque action en point.
struct DayTimelineCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    let now: Date

    var body: some View {
        let setup = model.journal.setup
        let machineRows = report.machines.map(\.machine.displayShortName)
        let rows = ["Prod"] + machineRows + ["Convoyeur", "Perso", "Autres"]
        let segments = makeSegments()
        let points = makePoints(setup: setup)
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Frise de la journée")
            if let domain = domain {
                Chart {
                    ForEach(segments) { segment in
                        RectangleMark(
                            xStart: .value("Début", segment.start),
                            xEnd: .value("Fin", segment.end),
                            y: .value("Ligne", segment.row),
                            height: .fixed(16)
                        )
                        .foregroundStyle(segment.color)
                        .cornerRadius(4)
                    }
                    ForEach(points) { point in
                        PointMark(
                            x: .value("Heure", point.date),
                            y: .value("Ligne", point.row)
                        )
                        .foregroundStyle(point.color)
                        .symbolSize(28)
                    }
                }
                .chartXScale(domain: domain)
                .chartYScale(domain: rows)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel(format: .dateTime.hour())
                    }
                }
                .frame(height: CGFloat(rows.count) * 28 + 34)
                Legend(items: [
                    LegendItem("Prod stoppée", Palette.stop), LegendItem("Panne", Palette.down), LegendItem("Nettoyage", Palette.cleaning), LegendItem("Bourrage", Palette.jam), LegendItem("Remplissage", Palette.refill),
                    LegendItem("Palette/carton", Palette.pallet), LegendItem("Convoyeur", Palette.conveyor),
                    LegendItem("Toilettes", Palette.toilet), LegendItem("Pause", Palette.pause),
                ])
            }
        }
        .card()
    }

    private var domain: ClosedRange<Date>? {
        guard let first = report.windows.first, let last = report.windows.last else { return nil }
        let end = max(last.end, first.start.addingTimeInterval(3600))
        return first.start...end
    }

    private func makeSegments() -> [TimelineSegment] {
        var segments: [TimelineSegment] = []
        for piece in report.stopSegments {
            segments.append(TimelineSegment(row: "Prod", start: piece.start, end: piece.end, color: Palette.stop))
        }
        for stats in report.machines {
            for piece in stats.segments {
                segments.append(TimelineSegment(row: stats.machine.displayShortName, start: piece.start, end: piece.end, color: Palette.down))
            }
            for piece in stats.cleaningSegments {
                segments.append(TimelineSegment(row: stats.machine.displayShortName, start: piece.start, end: piece.end, color: Palette.cleaning))
            }
        }
        for entry in report.entries where entry.kind.isPersonal {
            segments.append(TimelineSegment(
                row: "Perso",
                start: entry.start,
                end: entry.effectiveEnd(now: now),
                color: entry.kind == .toilet ? Palette.toilet : Palette.pause
            ))
        }
        return segments
    }

    private func makePoints(setup: Setup) -> [TimelinePoint] {
        report.entries.compactMap { entry in
            switch entry.kind {
            case .refill, .pallet, .jam:
                guard let machine = setup.machine(entry.machineID) else { return nil }
                return TimelinePoint(id: entry.id, row: machine.displayShortName, date: entry.start, color: entry.kind.tint)
            case .conveyor:
                return TimelinePoint(id: entry.id, row: "Convoyeur", date: entry.start, color: Palette.conveyor)
            case .custom, .note:
                return TimelinePoint(id: entry.id, row: "Autres", date: entry.start, color: entry.kind.tint)
            default:
                return nil
            }
        }
    }
}

struct LegendItem: Identifiable {
    let name: String
    let color: Color
    var id: String { name }

    init(_ name: String, _ color: Color) {
        self.name = name
        self.color = color
    }
}

/// Petite légende en pastilles.
struct Legend: View {
    let items: [LegendItem]

    var body: some View {
        FlowLayout(spacing: 10, lineSpacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 5) {
                    Circle().fill(item.color).frame(width: 8, height: 8)
                    Text(item.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

struct HourValue: Identifiable {
    let id = UUID()
    let hour: String
    let type: String
    let count: Int
}

/// Incidents heure par heure.
struct HourlyCard: View {
    let report: DayReport

    var body: some View {
        let values = Self.values(report.hours)
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Incidents par heure")
                HourlyChart(values: values)
                    .frame(height: 170)
            }
            .card()
        }
    }

    static func values(_ hours: [HourBucket]) -> [HourValue] {
        let active = hours.filter { $0.incidents > 0 || $0.supplies > 0 }
        guard let first = active.first?.hour, let last = active.last?.hour else { return [] }
        var values: [HourValue] = []
        for bucket in hours where bucket.hour >= first && bucket.hour <= last {
            let label = "\(bucket.hour)h"
            values.append(HourValue(hour: label, type: "Pannes", count: bucket.breakdowns))
            values.append(HourValue(hour: label, type: "Bourrages", count: bucket.jams))
            values.append(HourValue(hour: label, type: "Convoyeur", count: bucket.conveyors))
        }
        return values
    }
}

struct HourlyChart: View {
    let values: [HourValue]

    var body: some View {
        Chart(values) { value in
            BarMark(
                x: .value("Heure", value.hour),
                y: .value("Nombre", value.count)
            )
            .foregroundStyle(by: .value("Type", value.type))
        }
        .chartForegroundStyleScale([
            "Pannes": Palette.down,
            "Bourrages": Palette.jam,
            "Convoyeur": Palette.conveyor,
        ])
        .chartLegend(position: .bottom, spacing: 8)
    }
}
