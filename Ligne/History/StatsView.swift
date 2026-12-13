import LigneCore
import SwiftUI

/// Vos statistiques : totaux, collection de lignes, records, rythmes et équivalences.
struct StatsView: View {
    let trips: [TripRecord]
    let pass: TransportPass
    let reduced: Bool
    @State private var period: TravelStats.Period = .month

    private var stats: TravelStats {
        TravelStats.compute(trips: trips, period: period, now: Date(), pass: pass, reduced: reduced)
    }

    var body: some View {
        let stats = stats
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Picker("Période", selection: $period) {
                    ForEach(TravelStats.Period.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                if stats.trips == 0 {
                    EmptyState(mood: .calm, title: Text("Pas encore de trajets"),
                               message: Text("Vos statistiques se remplissent à chaque trajet guidé ou validation Navigo."))
                        .padding(.top, 24)
                } else {
                    totals(stats).staggeredAppear(0)
                    collections(stats).staggeredAppear(1)
                    records(stats).staggeredAppear(2)
                    favorites(stats).staggeredAppear(3)
                    rhythm(stats).staggeredAppear(4)
                    if !stats.funFacts.isEmpty { facts(stats).staggeredAppear(5) }
                }
            }
            .padding(20)
            .animation(.snappy, value: period)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Statistiques")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }

    // MARK: Totaux

    private func totals(_ stats: TravelStats) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            tile("\(stats.trips)", stats.trips > 1 ? "trajets" : "trajet", "tram", Theme.position)
            tile(stats.kilometers >= 1 ? "\(Int(stats.kilometers.rounded()))" : "—", String(localized: "km en transport"), "point.topleft.down.to.point.bottomright.curvepath", Theme.live)
            tile(Self.hours(stats.transitTime), String(localized: "à bord"), "clock", Color(hex: "B48CFF"))
            tile(MonthlyStatement.euros(stats.spent), String(localized: "dépensés"), "eurosign.circle", Theme.warning)
            tile(stats.co2Avoided >= 1 ? String(localized: "\(Int(stats.co2Avoided.rounded())) kg") : String(format: String(localized: "%.1f kg"), stats.co2Avoided).replacingOccurrences(of: ".", with: ","),
                 String(localized: "de CO₂ évités"), "leaf", Theme.live)
            tile("\(stats.activeDays)", stats.activeDays > 1 ? String(localized: "jours en transport") : String(localized: "jour en transport"), "calendar", Theme.position)
        }
    }

    private func tile(_ value: String, _ label: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
            Text(value)
                .font(Theme.display(30))
                .foregroundStyle(Theme.text)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Collections

    private func collections(_ stats: TravelStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle(String(localized: "Votre collection de lignes"))
            collection(String(localized: "Métro"), stats.metro, mode: .metro)
            collection("RER", stats.rer, mode: .rer)
            if stats.tram.count > 0 { collection(String(localized: "Tramway"), stats.tram, mode: .tram) }
        }
        .card(padding: 16, radius: 22)
    }

    private func collection(_ title: String, _ collection: TravelStats.Collection, mode: TransitMode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(collection.isComplete ? String(localized: "Complète !") : "\(collection.count)/\(collection.all.count)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(collection.isComplete ? Theme.live : Theme.muted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 30, maximum: 36), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(Array(collection.all.enumerated()), id: \.element) { index, code in
                    if let line = collection.taken[code] {
                        LineBadge(line: line, size: 30).popIn(index)
                    } else {
                        Text(Self.shortCode(code, mode: mode))
                            .font(.system(size: 12, weight: .heavy).width(.condensed))
                            .foregroundStyle(Theme.faint)
                            .frame(width: 30, height: 30)
                            .overlay(
                                (mode == .metro ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
                                    .stroke(Theme.stroke, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                            )
                            .accessibilityLabel("\(title) \(code) : pas encore prise")
                    }
                }
            }
        }
    }

    private static func shortCode(_ code: String, mode: TransitMode) -> String {
        switch mode {
        case .metro: return code.replacingOccurrences(of: "B", with: "b")
        case .tram: return "T" + code.dropFirst().lowercased()
        default: return code
        }
    }

    // MARK: Records

    private func records(_ stats: TravelStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "Vos records"))
            if let longest = stats.longest {
                record("hourglass", String(localized: "Le plus long"), Self.hours(longest.value), route(longest.trip))
            }
            if let farthest = stats.farthest {
                record("ruler", String(localized: "Le plus loin"), String(localized: "\(Int((farthest.value / 1000).rounded())) km"), route(farthest.trip))
            }
            if let earliest = stats.earliest {
                record("sunrise", String(localized: "Le plus matinal"), LigneFormat.time(earliest.trip.start), Self.day(earliest.trip.start))
            }
            if let latest = stats.latest, latest.trip.id != stats.earliest?.trip.id {
                record("moon.stars", String(localized: "Le plus tardif"), LigneFormat.time(latest.trip.start), Self.day(latest.trip.start))
            }
            if let best = stats.bestDay, best.trips > 1 {
                record("flame", String(localized: "Le jour le plus chargé"), String(localized: "\(best.trips) trajets"), Self.day(best.date))
            }
            if stats.longestStreak > 1 {
                record("calendar.badge.checkmark", String(localized: "Jours d'affilée"), String(localized: "\(stats.longestStreak) jours"), String(localized: "en transport sans interruption"))
            }
        }
        .card(padding: 16, radius: 22)
    }

    private func record(_ icon: String, _ title: String, _ value: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .frame(width: 34, height: 34)
                .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 17, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func route(_ trip: TripRecord) -> String {
        trip.destination.isEmpty
            ? (trip.origin == "Validation Navigo" ? String(localized: "Validation Navigo") : LigneFormat.shortName(trip.origin))
            : "\(LigneFormat.shortName(trip.origin)) → \(LigneFormat.shortName(trip.destination))"
    }

    // MARK: Préférés

    private func favorites(_ stats: TravelStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle(String(localized: "Vos préférés"))
            if !stats.lines.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(stats.lines.prefix(8)) { entry in
                            VStack(spacing: 6) {
                                LineBadge(line: entry.line, size: 38)
                                Text("×\(entry.count)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            ForEach(Array(stats.stations.prefix(3).enumerated()), id: \.element.id) { index, station in
                HStack {
                    Text("\(index + 1).")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.faint)
                        .frame(width: 22, alignment: .leading)
                    Text(LigneFormat.shortName(station.name))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer()
                    Text("\(station.count) passage\(station.count > 1 ? "s" : "")")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .card(padding: 16, radius: 22)
    }

    // MARK: Rythme

    private func rhythm(_ stats: TravelStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle(String(localized: "Votre rythme"))
            bars(stats.byWeekday, labels: ["L", "M", "M", "J", "V", "S", "D"], highlight: stats.favoriteWeekday)
            let buckets = Self.hourBuckets(stats.byHour)
            bars(buckets.map(\.1), labels: buckets.map(\.0), highlight: buckets.map(\.1).firstIndex(of: buckets.map(\.1).max() ?? 0))
            if let favorite = stats.favoriteWeekday {
                Text("Votre jour : le \(Self.weekdayName(favorite)).")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
        }
        .card(padding: 16, radius: 22)
    }

    private func bars(_ values: [Int], labels: [String], highlight: Int?) -> some View {
        let maximum = max(1, values.max() ?? 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(values.indices, id: \.self) { index in
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(index == highlight ? Theme.live : Theme.position.opacity(0.6))
                        .frame(height: max(3, 70 * CGFloat(values[index]) / CGFloat(maximum)))
                    Text(labels[index])
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 92, alignment: .bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zip(labels, values).map { "\($0) : \($1)" }.joined(separator: ", "))
    }

    private static func hourBuckets(_ hours: [Int]) -> [(String, Int)] {
        let ranges: [(String, ClosedRange<Int>)] = [(String(localized: "5–8 h"), 5...7), (String(localized: "8–11 h"), 8...10), (String(localized: "11–14 h"), 11...13),
                                                    (String(localized: "14–17 h"), 14...16), (String(localized: "17–20 h"), 17...19), (String(localized: "20 h–5 h"), 20...28)]
        return ranges.map { label, range in (label, range.reduce(0) { $0 + hours[$1 % 24] }) }
    }

    // MARK: Le saviez-vous

    private func facts(_ stats: TravelStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(String(localized: "Le saviez-vous ?"))
            ForEach(stats.funFacts, id: \.self) { fact in
                Label {
                    Text(fact)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .card(padding: 16, radius: 22)
    }

    // MARK: Outils

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Theme.text)
    }

    private static func hours(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? String(localized: "\(minutes / 60) h \(String(format: "%02d", minutes % 60))") : String(localized: "\(minutes) min")
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = Expenses.calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter.string(from: date)
    }

    /// « lundi », « Monday », « lunes »… dans la langue de l'app (0 : lundi).
    private static func weekdayName(_ index: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        let symbols = formatter.standaloneWeekdaySymbols ?? []
        let sundayFirst = (index + 1) % 7
        return symbols.indices.contains(sundayFirst) ? symbols[sundayFirst] : ""
    }
}
