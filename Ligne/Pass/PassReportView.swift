import LigneCore
import SwiftUI

struct PassReportView: View {
    @AppStorage(PassColor.key) private var color = PassColor.blue
    @AppStorage("pass.period") private var period = PassReport.Period.month
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let report = PassReport(trips: TripHistory.shared.allTrips, period: period, now: Date())
        VStack(alignment: .leading, spacing: 16) {
            Text("Bilan de mes trajets").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("networkpass.report")
            Picker("Période", selection: $period) {
                Text("7 jours").tag(PassReport.Period.week)
                Text("30 jours").tag(PassReport.Period.month)
                Text("90 jours").tag(PassReport.Period.quarter)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("networkpass.period")
            if report.current.journeys + report.previous.journeys == 0 {
                Text("Vos statistiques se remplissent à chaque trajet guidé ou validation Navigo.")
                    .foregroundStyle(Theme.textSecondary)
            } else {
                let current = report.current
                let previous = report.previous
                if current.journeys > 0 {
                    departures(current, previous)
                    if !current.lines.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Mes lignes les plus prises").font(.headline)
                            ForEach(current.lines.prefix(3)) { entry in
                                HStack(spacing: 10) {
                                    LineBadge(line: entry.line, size: 28)
                                    Text(entry.line.displayName).font(.subheadline)
                                    Spacer()
                                    Text(verbatim: "\(entry.count) / \(current.journeys)")
                                        .monospacedDigit().foregroundStyle(color.accent)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }.card()
                    }
                }
                Text("Comparaison de deux périodes").font(.headline)
                VStack(spacing: 0) {
                    metric("", String(localized: "Récente"), String(localized: "Précédente"))
                    metric("Période", range(current), range(previous))
                    metric("Trajets", "\(current.journeys)", "\(previous.journeys)")
                    metric("Jours de trajet", "\(current.activeDays)", "\(previous.activeDays)")
                    metric("Jours consécutifs", "\(current.longestStreak)", "\(previous.longestStreak)")
                    metric("Lignes empruntées", "\(current.lines.count)", "\(previous.lines.count)")
                    metric("Avec correspondance", "\(current.connections)", "\(previous.connections)")
                    metric("Temps de trajet", time(current.duration), time(previous.duration))
                    metric("Durée moyenne", time(current.averageDuration), time(previous.averageDuration))
                    metric("Trajet le plus long", time(current.longestJourney), time(previous.longestJourney))
                    metric("Distance", amount(current.distance, "km"), amount(previous.distance, "km"))
                    metric("CO₂ évité", amount(current.avoidedCO2, "kg"), amount(previous.avoidedCO2, "kg"))
                    if current.measuredArrivals + previous.measuredArrivals > 0 {
                        metric("À l’heure ou jusqu’à 5 min de retard", punctuality(current), punctuality(previous))
                    }
                }.card(padding: 13)
                Text("La période récente inclut aujourd’hui. Les durées et distances inconnues sont exclues des calculs. Le CO₂ évité est une estimation.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                rhythm(current, previous)
            }
        }
    }

    private func punctuality(_ summary: PassReport.Summary) -> String {
        guard summary.measuredArrivals > 0 else { return "—" }
        return "\(summary.withinFiveMinutes) / \(summary.measuredArrivals)"
    }

    private func departures(_ current: PassReport.Summary, _ previous: PassReport.Summary) -> some View {
        let delta = current.journeys - previous.journeys
        let maximum = current.byHour.max() ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(current.journeys)").font(.largeTitle.bold()).foregroundStyle(color.accent)
                Text("Trajets").font(.headline)
                Spacer()
                Text(verbatim: (delta > 0 ? "+" : "") + "\(delta)")
                    .monospacedDigit().font(.subheadline.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(color.accent.opacity(0.18), in: Capsule())
            }
            Text("Écart avec la période précédente").font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Divider()
            Text("Heures de départ").font(.headline)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { hour in
                    let count = current.byHour[hour]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(count == maximum ? color.accent : color.accent.opacity(count == 0 ? 0.18 : 0.55))
                        .frame(height: max(3, 64 * CGFloat(count) / CGFloat(maximum)))
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: "\(hour) h"))
                        .accessibilityValue(Text(verbatim: "\(count)"))
                }
            }
            HStack {
                ForEach(0..<4, id: \.self) { index in
                    Text(verbatim: "\(index * 6) h").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
        }.card()
    }

    private func range(_ summary: PassReport.Summary) -> String {
        var format = Date.FormatStyle.dateTime.day().month(.twoDigits).locale(L10n.locale)
        format.timeZone = Expenses.calendar.timeZone
        return summary.start.formatted(format) + " – " + summary.lastDay.formatted(format)
    }

    private func time(_ seconds: TimeInterval?) -> String {
        seconds.map { LigneFormat.duration($0) } ?? "—"
    }

    private func amount(_ value: Double?, _ unit: String) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(L10n.locale).precision(.fractionLength(0...1))) + " " + unit
    }

    private func metric(_ title: LocalizedStringKey, _ current: String, _ previous: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if typeSize.isAccessibilitySize {
                Text(title).bold()
                LabeledContent("Récente", value: current).foregroundStyle(color.accent)
                LabeledContent("Précédente", value: previous).foregroundStyle(Theme.textSecondary)
            } else {
                HStack(spacing: 6) {
                    Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: current).bold().foregroundStyle(color.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(verbatim: previous).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .monospacedDigit()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(.footnote)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    private func rhythm(_ current: PassReport.Summary, _ previous: PassReport.Summary) -> some View {
        let peak = max(1, max(current.byWeekday.max() ?? 0, previous.byWeekday.max() ?? 0))
        var calendar = Expenses.calendar
        calendar.locale = L10n.locale
        let days = calendar.shortWeekdaySymbols
        return VStack(alignment: .leading, spacing: 12) {
            Text("Trajets par jour de la semaine").font(.headline)
            HStack {
                Label("Récente", systemImage: "circle.fill").foregroundStyle(color.accent)
                Label("Précédente", systemImage: "circle.fill").foregroundStyle(Theme.muted)
            }.font(.caption)
            ForEach(0..<7, id: \.self) { index in
                let day = days[(index + 1) % 7]
                HStack {
                    Text(day).frame(minWidth: 42, alignment: .leading)
                    VStack(spacing: 3) {
                        bar(current.byWeekday[index], peak, color.accent)
                        bar(previous.byWeekday[index], peak, Theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }.font(.footnote).card()
    }

    private func bar(_ value: Int, _ peak: Int, _ color: Color) -> some View {
        HStack {
            GeometryReader { proxy in
                Capsule().fill(color).frame(width: proxy.size.width * CGFloat(value) / CGFloat(peak))
            }.frame(height: 7)
            Text(verbatim: "\(value)").monospacedDigit().foregroundStyle(color).frame(minWidth: 26, alignment: .trailing)
        }
    }
}
