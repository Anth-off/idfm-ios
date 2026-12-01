import Charts
import DBLCore
import SwiftUI

struct TimelineSegment: Identifiable {
    let id = UUID()
    let row: String
    let start: Date
    let end: Date
    let color: Color
    let legend: String
}

struct TimelinePoint: Identifiable {
    let id: UUID
    let row: String
    let date: Date
    let color: Color
    let shape: BasicChartSymbolShape
    let legend: LegendShape
    let name: String
}

/// Frise de la journée : une ligne par machine (pannes, nettoyages, actions), les arrêts de prod
/// en bande sur toute la hauteur, les absences ; les noms restent à gauche, la journée défile.
struct DayTimelineCard: View {
    @Environment(AppModel.self) private var model
    let report: DayReport
    let now: Date

    static let rowHeight: CGFloat = 30
    static let visibleSpan: TimeInterval = 4 * 3600
    /// Un arrêt très court reste visible.
    static let minimumWidth: TimeInterval = 90

    var body: some View {
        let setup = model.journal.setup
        let segments = makeSegments()
        let points = makePoints(setup: setup)
        let rows = makeRows(segments: segments, points: points)
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Frise de la journée", trailing: isScrollable ? "glisse pour voir toute la journée" : nil)
            if let domain {
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(rows, id: \.self) { row in
                            Text(row)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(row == "Prod" ? Palette.stop : Theme.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(height: Self.rowHeight)
                        }
                    }
                    .frame(width: 52, alignment: .trailing)
                    TimelineChart(
                        rows: rows,
                        segments: segments,
                        points: points,
                        stopBands: report.stopSegments,
                        domain: domain,
                        now: report.isOngoing ? now : nil,
                        scrollable: isScrollable,
                        initialX: initialX(domain)
                    )
                }
                Legend(items: legendItems(segments: segments, points: points))
            }
        }
        .card()
    }

    private var domain: ClosedRange<Date>? {
        guard let first = report.windows.first, let last = report.windows.last else { return nil }
        let end = max(last.end, first.start.addingTimeInterval(3600))
        return first.start...end
    }

    private var isScrollable: Bool {
        guard let domain else { return false }
        return domain.upperBound.timeIntervalSince(domain.lowerBound) > Self.visibleSpan + 600
    }

    /// Poste en cours : on montre les dernières heures ; sinon le début du poste.
    private func initialX(_ domain: ClosedRange<Date>) -> Date {
        guard report.isOngoing else { return domain.lowerBound }
        let latest = domain.upperBound.addingTimeInterval(-Self.visibleSpan + 900)
        return max(domain.lowerBound, latest)
    }

    private func makeRows(segments: [TimelineSegment], points: [TimelinePoint]) -> [String] {
        var rows: [String] = []
        func add(_ row: String) { if !rows.contains(row) { rows.append(row) } }
        if !report.stopSegments.isEmpty { add("Prod") }
        for stats in report.machines { add(stats.machine.displayShortName) }
        for row in ["Convoyeur", "Perso", "Autres"] where segments.contains(where: { $0.row == row }) || points.contains(where: { $0.row == row }) {
            add(row)
        }
        return rows
    }

    private func segment(_ row: String, _ start: Date, _ end: Date, _ color: Color, _ legend: String) -> TimelineSegment {
        TimelineSegment(row: row, start: start, end: max(end, start.addingTimeInterval(Self.minimumWidth)), color: color, legend: legend)
    }

    private func makeSegments() -> [TimelineSegment] {
        var segments: [TimelineSegment] = []
        for piece in report.stopSegments {
            segments.append(segment("Prod", piece.start, piece.end, Palette.stop, "Prod stoppée"))
        }
        for stats in report.machines {
            let row = stats.machine.displayShortName
            for piece in stats.segments {
                segments.append(segment(row, piece.start, piece.end, Palette.down, "Panne"))
            }
            for piece in stats.cleaningSegments {
                segments.append(segment(row, piece.start, piece.end, Palette.cleaning, "Nettoyage"))
            }
        }
        for entry in report.entries where entry.kind.isPersonal {
            let isToilet = entry.kind == .toilet
            segments.append(segment("Perso", entry.start, entry.effectiveEnd(now: now), isToilet ? Palette.toilet : Palette.pause, isToilet ? "Toilettes" : "Pause"))
        }
        return segments
    }

    private func makePoints(setup: Setup) -> [TimelinePoint] {
        report.entries.compactMap { entry in
            let machineRow = setup.machine(entry.machineID)?.displayShortName
            switch entry.kind {
            case .refill:
                guard let machineRow else { return nil }
                return TimelinePoint(id: entry.id, row: machineRow, date: entry.start, color: Palette.refill, shape: .circle, legend: .circle, name: "Remplissage")
            case .pallet:
                guard let machineRow else { return nil }
                return TimelinePoint(id: entry.id, row: machineRow, date: entry.start, color: Palette.pallet, shape: .square, legend: .square, name: "Palette/carton")
            case .jam:
                guard let machineRow else { return nil }
                return TimelinePoint(id: entry.id, row: machineRow, date: entry.start, color: Palette.jam, shape: .triangle, legend: .triangle, name: "Bourrage")
            case .conveyor:
                return TimelinePoint(id: entry.id, row: "Convoyeur", date: entry.start, color: Palette.conveyor, shape: .diamond, legend: .diamond, name: "Convoyeur")
            case .custom, .note:
                return TimelinePoint(id: entry.id, row: "Autres", date: entry.start, color: Palette.custom, shape: .circle, legend: .circle, name: "Actions, notes")
            default:
                return nil
            }
        }
    }

    private func legendItems(segments: [TimelineSegment], points: [TimelinePoint]) -> [LegendItem] {
        var items: [LegendItem] = []
        let bars: [(String, Color)] = [
            ("Prod stoppée", Palette.stop), ("Panne", Palette.down), ("Nettoyage", Palette.cleaning),
            ("Toilettes", Palette.toilet), ("Pause", Palette.pause),
        ]
        for (name, color) in bars where segments.contains(where: { $0.legend == name }) {
            items.append(LegendItem(name, color, .bar))
        }
        var seen = Set<String>()
        for point in points where seen.insert(point.name).inserted {
            items.append(LegendItem(point.name, point.color, point.legend))
        }
        return items
    }
}

/// Le graphique de la frise, à part pour garder la vue lisible par le compilateur.
struct TimelineChart: View {
    let rows: [String]
    let segments: [TimelineSegment]
    let points: [TimelinePoint]
    let stopBands: [DateInterval]
    let domain: ClosedRange<Date>
    let now: Date?
    let scrollable: Bool
    let initialX: Date

    var body: some View {
        if scrollable {
            chart
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: DayTimelineCard.visibleSpan)
                .chartScrollPosition(initialX: initialX)
        } else {
            chart
        }
    }

    private var chart: some View {
        Chart {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                RectangleMark(
                    xStart: .value("Début", domain.lowerBound),
                    xEnd: .value("Fin", domain.upperBound),
                    y: .value("Ligne", row),
                    height: .ratio(1)
                )
                .foregroundStyle(Color.white.opacity(index % 2 == 0 ? 0.035 : 0))
            }
            ForEach(Array(stopBands.enumerated()), id: \.offset) { _, band in
                RectangleMark(
                    xStart: .value("Début", band.start),
                    xEnd: .value("Fin", max(band.end, band.start.addingTimeInterval(DayTimelineCard.minimumWidth)))
                )
                .foregroundStyle(Palette.stop.opacity(0.16))
            }
            ForEach(segments) { segment in
                RectangleMark(
                    xStart: .value("Début", segment.start),
                    xEnd: .value("Fin", segment.end),
                    y: .value("Ligne", segment.row),
                    height: .fixed(14)
                )
                .foregroundStyle(segment.color)
                .cornerRadius(3)
            }
            ForEach(points) { point in
                PointMark(
                    x: .value("Heure", point.date),
                    y: .value("Ligne", point.row)
                )
                .foregroundStyle(point.color)
                .symbol(point.shape)
                .symbolSize(46)
            }
            if let now {
                RuleMark(x: .value("Maintenant", now))
                    .foregroundStyle(Theme.text.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: rows, range: .plotDimension(padding: 0))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine().foregroundStyle(Theme.stroke)
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .chartPlotStyle { plot in
            plot.frame(height: CGFloat(rows.count) * DayTimelineCard.rowHeight)
        }
    }
}

enum LegendShape {
    case bar, circle, square, triangle, diamond

    var symbol: String {
        switch self {
        case .bar: return "capsule.fill"
        case .circle: return "circle.fill"
        case .square: return "square.fill"
        case .triangle: return "triangle.fill"
        case .diamond: return "diamond.fill"
        }
    }
}

struct LegendItem: Identifiable {
    let name: String
    let color: Color
    let shape: LegendShape
    var id: String { name }

    init(_ name: String, _ color: Color, _ shape: LegendShape = .circle) {
        self.name = name
        self.color = color
        self.shape = shape
    }
}

/// Petite légende : une forme par type.
struct Legend: View {
    let items: [LegendItem]

    var body: some View {
        FlowLayout(spacing: 10, lineSpacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 5) {
                    Image(systemName: item.shape.symbol)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(item.color)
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
