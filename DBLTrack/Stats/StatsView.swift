import Charts
import DBLCore
import SwiftUI

enum StatsPeriod: String, CaseIterable, Identifiable {
    case week, month, quarter, all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .week: return "7 j"
        case .month: return "30 j"
        case .quarter: return "90 j"
        case .all: return "Tout"
        }
    }

    var days: Int? {
        switch self {
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .all: return nil
        }
    }
}

struct StatsView: View {
    @Environment(AppModel.self) private var model
    @State private var period: StatsPeriod = .week
    @State private var report: PeriodReport?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Période", selection: $period) {
                        ForEach(StatsPeriod.allCases) { period in
                            Text(period.label).tag(period)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let report {
                        if report.days.isEmpty {
                            ContentUnavailableView(
                                "Pas encore de données",
                                systemImage: "chart.bar",
                                description: Text("Note tes actions pendant le poste : les statistiques se construisent toutes seules. Un exemple est disponible dans Réglages.")
                            )
                            .padding(.top, 30)
                        } else {
                            StatsContent(report: report, period: period)
                        }
                    } else {
                        ProgressView().padding(.top, 40)
                    }
                }
                .padding(16)
                .padding(.bottom, 90)
            }
            .scrollIndicators(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Statistiques")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .task(id: "\(period.rawValue)-\(model.revision)") {
                let journal = model.journal
                let calendar = model.calendar
                let days = period.days
                let computed = await Task.detached(priority: .userInitiated) {
                    journal.periodReport(lastDays: days, now: Date(), calendar: calendar)
                }.value
                report = computed
            }
        }
    }
}

struct StatsContent: View {
    let report: PeriodReport
    let period: StatsPeriod

    var body: some View {
        VStack(spacing: 16) {
            StatsKPIs(report: report)
            InsightsSection(report: report)
            ParcelsPeriodCard(report: report)
            ProductionPeriodCard(report: report)
            AvailabilityChartCard(report: report)
            DowntimeChartCard(report: report)
            MachinesPeriodCard(report: report)
            ReasonsCard(report: report)
        }
        VStack(spacing: 16) {
            HoursPeriodCard(report: report)
            ConsumablesPeriodCard(report: report)
            PersonalPeriodCard(report: report)
            RecordsCard(report: report)
            ExportCard(period: period)
        }
    }
}

struct InsightsSection: View {
    let report: PeriodReport

    var body: some View {
        let lines = Insights.period(report)
        if !lines.isEmpty {
            InsightsCard(lines: lines)
        }
    }
}

struct StatsKPIs: View {
    let report: PeriodReport

    var body: some View {
        KPIGrid {
            KPITile(title: "Dispo machines", value: report.availability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.availability))
            KPITile(title: "Prod en marche", value: report.productionAvailability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.productionAvailability))
            KPITile(title: "Prod perdue", value: Fmt.duration(report.stopDuration), tint: Palette.stop)
            KPITile(title: "Arrêt machines", value: Fmt.duration(report.totalStoppedTime), tint: Palette.down)
            KPITile(title: "Pannes", value: "\(report.breakdownCount)", tint: Palette.down)
            KPITile(title: "Bourrages", value: "\(report.jamCount)", tint: Palette.jam)
            KPITile(title: "Convoyeur", value: "\(report.conveyorCount)", tint: Palette.conveyor)
            KPITile(title: "Remplissages", value: "\(report.refillCount)", tint: Palette.refill)
            KPITile(title: "Palettes/cartons", value: "\(report.palletCount)", tint: Palette.pallet)
            KPITile(title: "Temps de poste", value: Fmt.duration(report.activeDuration), tint: Theme.text)
        }
    }
}

// MARK: - Colis

struct ParcelsPeriodCard: View {
    @Environment(AppModel.self) private var model
    let report: PeriodReport

    var body: some View {
        if let total = report.parcelTotal {
            let names = report.parcelsByMachine.map(\.machine.name)
            let values = report.parcelDays.flatMap { day in
                day.parcels.map { DayValue(day: day.day, series: $0.machine.name, value: Double($0.quantity)) }
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Colis", trailing: "\(Fmt.number(total)) au total")
                KPIGrid {
                    KPITile(title: "Par poste", value: report.parcelsPerShift.map(Fmt.rate) ?? "—", tint: Palette.running)
                    KPITile(title: "Par h de marche", value: report.parcelsPerRunningHour.map(Fmt.rate) ?? "—", tint: Theme.text)
                    KPITile(title: "Perdus (arrêts)", value: report.parcelsLostEstimate.map(Fmt.number) ?? "0", tint: Palette.stop)
                }
                Chart(values) { value in
                    BarMark(
                        x: .value("Jour", value.day, unit: .day),
                        y: .value("Colis", value.value)
                    )
                    .foregroundStyle(by: .value("Machine", value.series))
                }
                .chartForegroundStyleScale(domain: names, range: names.indices.map { Theme.machineColor($0) })
                .chartLegend(position: .bottom, spacing: 8)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                    }
                }
                .frame(height: 180)
                ForEach(report.parcelsByMachine) { stats in
                    HStack {
                        Text(stats.machine.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text(Fmt.number(stats.quantity))
                            .font(.system(size: 14, weight: .heavy))
                            .monospacedDigit()
                            .foregroundStyle(Palette.running)
                    }
                }
                if let best = report.bestParcelDay, let bestTotal = best.parcelTotal {
                    RecordRow(
                        symbol: "trophy.fill",
                        tint: Palette.running,
                        title: "Meilleur poste : \(Fmt.number(bestTotal)) colis",
                        detail: Fmt.dayTitle(best.day, calendar: model.calendar)
                    )
                }
            }
            .card()
        }
    }
}

// MARK: - Arrêts de prod

struct ProductionPeriodCard: View {
    let report: PeriodReport

    var body: some View {
        let values = report.days.map { DayValue(day: $0.day, series: "Prod perdue", value: Fmt.minutes($0.stopDuration)) }
        let share = report.breakdownCount > 0
            ? Fmt.percent(Double(report.breakdownsStoppingProd) / Double(report.breakdownCount))
            : "—"
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Arrêts de prod", trailing: Fmt.duration(report.stopDuration))
            if report.stopCount == 0 {
                Text("Aucun arrêt de prod noté. Sur l'écran Poste, touche « Prod en marche » quand la ligne s'arrête : l'arrêt se lie tout seul aux pannes en cours.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else {
                KPIGrid {
                    KPITile(title: "Prod en marche", value: report.productionAvailability.map(Fmt.percent) ?? "—", tint: Theme.availabilityColor(report.productionAvailability))
                    KPITile(title: "Arrêts", value: "\(report.stopCount)", tint: Palette.stop)
                    KPITile(title: "Pannes qui stoppent", value: share, tint: Palette.down)
                }
                Chart(values) { value in
                    BarMark(
                        x: .value("Jour", value.day, unit: .day),
                        y: .value("Minutes", value.value)
                    )
                    .foregroundStyle(Palette.stop.gradient)
                    .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                    }
                }
                .frame(height: 150)
                SectionTitle("Prod perdue par cause")
                    .padding(.top, 4)
                ForEach(report.stopCauses) { cause in
                    StopCauseRow(cause: cause, total: report.stopDuration)
                }
            }
        }
        .card()
    }
}

// MARK: - Graphiques par jour

struct DayValue: Identifiable {
    let id = UUID()
    let day: Date
    let series: String
    let value: Double
}

struct AvailabilityChartCard: View {
    let report: PeriodReport

    var body: some View {
        let points = report.days.compactMap { day in
            day.availability.map { DayValue(day: day.day, series: "Dispo", value: $0 * 100) }
        }
        let lowest = points.map(\.value).min() ?? 90
        let lower = max(0, (min(lowest, 95) / 5).rounded(.down) * 5 - 5)
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Disponibilité par poste", trailing: report.availability.map(Fmt.percent))
            Chart(points) { point in
                LineMark(
                    x: .value("Jour", point.day, unit: .day),
                    y: .value("Dispo", point.value)
                )
                .foregroundStyle(Palette.running)
                .interpolationMethod(.monotone)
                PointMark(
                    x: .value("Jour", point.day, unit: .day),
                    y: .value("Dispo", point.value)
                )
                .foregroundStyle(Theme.availabilityColor(point.value / 100))
            }
            .chartYScale(domain: lower...100)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text("\(Int(number))\u{202F}%")
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine().foregroundStyle(Theme.stroke)
                    AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                }
            }
            .frame(height: 180)
        }
        .card()
    }
}

struct DowntimeChartCard: View {
    let report: PeriodReport

    var body: some View {
        let values = report.days.flatMap { day in
            day.machines.filter { $0.downtime > 0 }.map {
                DayValue(day: day.day, series: $0.machine.name, value: Fmt.minutes($0.downtime))
            }
        }
        let names = report.machines.map(\.machine.name)
        let colors = names.indices.map { Theme.machineColor($0) }
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Temps de panne par jour (min)", trailing: Fmt.duration(report.totalDowntime))
            if values.isEmpty {
                Text("Aucune panne sur la période.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else {
                Chart(values) { value in
                    BarMark(
                        x: .value("Jour", value.day, unit: .day),
                        y: .value("Minutes", value.value)
                    )
                    .foregroundStyle(by: .value("Machine", value.series))
                }
                .chartForegroundStyleScale(domain: names, range: colors)
                .chartLegend(position: .bottom, spacing: 8)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                    }
                }
                .frame(height: 200)
            }
        }
        .card()
    }
}

// MARK: - Machines et causes

struct MachinesPeriodCard: View {
    let report: PeriodReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Par machine")
            if report.totalDowntime > 0 {
                Chart(report.machines) { stats in
                    BarMark(
                        x: .value("Minutes", Fmt.minutes(stats.downtime)),
                        y: .value("Machine", stats.machine.name)
                    )
                    .foregroundStyle(Palette.down.gradient)
                    .cornerRadius(4)
                    .annotation(position: .trailing) {
                        Text(Fmt.duration(stats.downtime))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(report.machines.count) * 34 + 10)
            }
            ForEach(report.machines) { stats in
                MachinePeriodRow(stats: stats)
            }
        }
        .card()
    }
}

struct MachinePeriodRow: View {
    let stats: MachinePeriodStats

    var body: some View {
        let availability = stats.availability
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(stats.machine.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(availability.map(Fmt.percent) ?? "—")
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.availabilityColor(availability))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raised)
                    Capsule()
                        .fill(Theme.availabilityColor(availability))
                        .frame(width: proxy.size.width * CGFloat(availability ?? 0))
                }
            }
            .frame(height: 6)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
    }

    private var detail: String {
        var parts = [Fmt.plural(stats.breakdowns, "panne", "pannes")]
        if stats.downtime > 0 { parts.append("\(Fmt.duration(stats.downtime)) de panne") }
        if stats.cleaningTime > 0 { parts.append("nettoyage \(Fmt.duration(stats.cleaningTime))") }
        if stats.productionLost > 0 { parts.append("prod perdue \(Fmt.duration(stats.productionLost))") }
        if let mttr = stats.mttr { parts.append("moy. \(Fmt.duration(mttr))") }
        if stats.longest > 0 { parts.append("max \(Fmt.duration(stats.longest))") }
        if stats.jams > 0 { parts.append(Fmt.plural(stats.jams, "bourrage", "bourrages")) }
        return parts.joined(separator: " · ")
    }
}

struct ReasonsCard: View {
    let report: PeriodReport

    var body: some View {
        if !report.reasons.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Causes de panne")
                Chart(report.reasons) { reason in
                    BarMark(
                        x: .value("Pannes", reason.count),
                        y: .value("Cause", reason.reason)
                    )
                    .foregroundStyle(reason.reason == noReasonLabel ? Theme.faint : Palette.down)
                    .cornerRadius(4)
                    .annotation(position: .trailing) {
                        Text("\(reason.count) · \(Fmt.duration(reason.downtime))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(report.reasons.count) * 34 + 10)
            }
            .card()
        }
    }
}

// MARK: - Heures et jours

struct HoursPeriodCard: View {
    let report: PeriodReport

    var body: some View {
        let values = HourlyCard.values(report.hours)
        let weekdays = report.weekdays.filter { $0.days > 0 }
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Incidents par heure", trailing: "\(report.incidentCount) au total")
                HourlyChart(values: values)
                    .frame(height: 190)
                if report.days.count >= 5, weekdays.count >= 2 {
                    SectionTitle("Incidents par poste, selon le jour")
                        .padding(.top, 6)
                    Chart(weekdays) { weekday in
                        BarMark(
                            x: .value("Jour", String(weekday.label.prefix(3))),
                            y: .value("Incidents", weekday.incidentsPerDay)
                        )
                        .foregroundStyle(Palette.conveyor.gradient)
                        .cornerRadius(4)
                    }
                    .frame(height: 150)
                }
            }
            .card()
        }
    }
}

// MARK: - Consommables

struct ConsumablesPeriodCard: View {
    let report: PeriodReport

    var body: some View {
        let values = report.days.flatMap { day in
            Dictionary(grouping: day.consumables.filter { $0.refills > 0 }, by: { $0.consumable.name })
                .map { name, stats in DayValue(day: day.day, series: name, value: Double(stats.reduce(0) { $0 + $1.refills })) }
        }
        let active = report.consumables.filter { $0.refills > 0 || $0.pallets > 0 }
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Consommables", trailing: "\(report.refillCount) remplissages · \(report.palletCount) palettes/cartons")
            if values.isEmpty {
                Text("Aucun remplissage sur la période.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else {
                Chart(values) { value in
                    BarMark(
                        x: .value("Jour", value.day, unit: .day),
                        y: .value("Remplissages", value.value)
                    )
                    .foregroundStyle(by: .value("Consommable", value.series))
                }
                .chartLegend(position: .bottom, spacing: 8)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisGridLine().foregroundStyle(Theme.stroke)
                        AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                    }
                }
                .frame(height: 180)
            }
            ForEach(active) { stats in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Label("\(stats.consumable.name) · \(stats.machineName)", systemImage: stats.consumable.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text("×\(stats.refills)")
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundStyle(Palette.refill)
                    }
                    Text(detail(stats))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.top, 4)
            }
        }
        .card()
    }

    private func detail(_ stats: ConsumablePeriodStats) -> String {
        var parts: [String] = []
        if let refill = stats.averageRefillInterval { parts.append("remplissage toutes les \(Fmt.duration(refill))") }
        let unit = stats.consumable.supplyUnit
        if stats.pallets > 0 { parts.append(Fmt.plural(stats.pallets, unit.noun, unit.plural)) }
        if let pallet = stats.averagePalletInterval { parts.append("\(unit.indefinite) tient \(Fmt.duration(pallet))") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

// MARK: - Perso, records, export

struct PersonalPeriodCard: View {
    let report: PeriodReport

    var body: some View {
        let values = report.days.map { DayValue(day: $0.day, series: "Toilettes", value: Double($0.toilet.count)) }
        if report.toilet.count > 0 || report.pause.count > 0 {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Pauses perso")
                KPIGrid {
                    KPITile(title: "Toilettes / poste", value: perDay(report.toilet.count), tint: Palette.toilet)
                    KPITile(title: "Durée moyenne", value: report.toilet.average.map(Fmt.duration) ?? "—", tint: Palette.toilet)
                    KPITile(title: "Pauses / poste", value: perDay(report.pause.count), tint: Palette.pause)
                }
                if report.toilet.count > 0 {
                    Chart(values) { value in
                        BarMark(
                            x: .value("Jour", value.day, unit: .day),
                            y: .value("Toilettes", value.value)
                        )
                        .foregroundStyle(Palette.toilet.gradient)
                        .cornerRadius(3)
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                        }
                    }
                    .frame(height: 130)
                }
            }
            .card()
        }
    }

    private func perDay(_ count: Int) -> String {
        guard report.dayCount > 0 else { return "—" }
        return String(format: "%.1f", Double(count) / Double(report.dayCount)).replacingOccurrences(of: ".", with: ",")
    }
}

struct RecordsCard: View {
    @Environment(AppModel.self) private var model
    let report: PeriodReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Records")
            if let longest = report.longest {
                RecordRow(
                    symbol: "timer",
                    tint: Palette.down,
                    title: "Plus longue panne : \(Fmt.duration(longest.duration))",
                    detail: "\(longest.machineName) · \(Fmt.shortDay(longest.entry.start, calendar: model.calendar)) à \(Fmt.clock(longest.entry.start, calendar: model.calendar))" + (longest.entry.reason.map { " · \($0)" } ?? "")
                )
            }
            if let best = report.bestDay, let availability = best.availability {
                RecordRow(symbol: "trophy.fill", tint: Palette.running, title: "Meilleur poste : \(Fmt.percent(availability))", detail: Fmt.dayTitle(best.day, calendar: model.calendar))
            }
            if let worst = report.worstDay, let availability = worst.availability, worst.day != report.bestDay?.day {
                RecordRow(symbol: "exclamationmark.triangle.fill", tint: Palette.toilet, title: "Poste le plus difficile : \(Fmt.percent(availability))", detail: Fmt.dayTitle(worst.day, calendar: model.calendar))
            }
            if let mttr = report.mttr {
                RecordRow(symbol: "wrench.and.screwdriver.fill", tint: Palette.pause, title: "Réparation moyenne : \(Fmt.duration(mttr))", detail: report.medianRepair.map { "médiane \(Fmt.duration($0))" } ?? "")
            }
            if report.longest == nil, report.bestDay == nil {
                Text("Pas encore assez de postes terminés.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
        }
        .card()
    }
}

struct RecordRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

struct ExportCard: View {
    @Environment(AppModel.self) private var model
    let period: StatsPeriod

    var body: some View {
        let journal = model.journal
        let calendar = model.calendar
        let days = period.days
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Exporter")
            ShareLink(
                item: CSVFile(filename: "DBL-\(period.rawValue).csv") {
                    let now = Date()
                    let today = calendar.startOfDay(for: now)
                    let cutoff = days.flatMap { calendar.date(byAdding: .day, value: -($0 - 1), to: today) } ?? .distantPast
                    let entries = journal.entries.filter { $0.start >= cutoff }
                    return CSVExport.make(entries: entries, setup: journal.setup, calendar: calendar, now: now)
                },
                preview: SharePreview("Journal DBL (CSV)", image: Image(systemName: "tablecells"))
            ) {
                Label("Exporter la période en CSV (Excel)", systemImage: "tablecells")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(BigButtonStyle(tint: Palette.refill))
        }
        .card()
    }
}
