import LigneCore
import SwiftUI

/// Mes trajets et dépenses, comme dans l'app Île-de-France Mobilités : le mois, ce qu'il coûte avec mon
/// titre (et par trajet avec un forfait), ce qu'il aurait coûté avec les autres, et chaque trajet.
/// Les trajets viennent du guidage, et des validations Navigo transmises par l'automatisation Raccourcis.
struct HistoryView: View {
    private var history: TripHistory { TripHistory.shared }
    @AppStorage("history.pass") private var passRaw = TransportPass.libertePlus.rawValue
    @AppStorage("history.reduced") private var reduced = false
    @State private var month = Date()
    /// Le trajet dont on demande le justificatif de retard.
    @State private var certificate: TripRecord?
    /// Le trajet dont on dit où l'on est descendu.
    @State private var alighting: TripRecord?
    @State private var statement: SharedFile?
    @State private var showStats = ScreenshotMode.scene == .stats
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    private var pass: TransportPass { TransportPass(rawValue: passRaw) ?? .libertePlus }
    private let calendar = Expenses.calendar

    var body: some View {
        let trips = history.allTrips
        let summary = Expenses.month(month, trips: trips, pass: pass, reduced: reduced, calendar: calendar)
        // Prix de chaque passage dans sa course : une correspondance ne se paie pas deux fois.
        let prices = Expenses.prices(of: trips, pass: pass, reduced: reduced)
        let monthTrips = trips.filter { calendar.isDate($0.start, equalTo: month, toGranularity: .month) }
        let days = Dictionary(grouping: monthTrips) { calendar.startOfDay(for: $0.start) }
        List {
            Section {
                monthPicker
                summaryCard(summary)
                if !trips.isEmpty {
                    NavigationLink {
                        StatsView(trips: trips, pass: pass, reduced: reduced).statistiques("statistiques_trajets")
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.background)
                                .frame(width: 34, height: 34)
                                .background(Theme.live, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Vos statistiques")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                Text("Collection de lignes, records, rythme…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Theme.surface)
                }
                PassEntry()
                    .listRowBackground(Theme.surface)
            }
            .listRowBackground(Theme.background)
            .listRowSeparator(.hidden)

            if summary.trips > 0 {
                Section {
                    comparison(summary)
                } header: {
                    Text("Avec un autre titre")
                }
                carbon(monthTrips)
            }

            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section {
                    ForEach(days[day] ?? []) { trip in
                        Button {
                            Haptic.tap.play()
                            alighting = trip
                        } label: {
                            TripHistoryRow(trip: trip, price: priceText(prices[trip.id]), isIncluded: prices[trip.id]?.isFree ?? true)
                        }
                        .accessibilityHint("Pour dire où vous êtes descendu")
                        .swipeActions {
                            Button(role: .destructive) { delete(trip) } label: { Label("Supprimer", systemImage: "trash") }
                            if !trip.lines.isEmpty {
                                Button { certificate = trip } label: { Label("Justificatif", systemImage: "doc.badge.clock") }
                                    .tint(Theme.position)
                            }
                        }
                        .contextMenu {
                            Button { alighting = trip } label: { Label("Où suis-je descendu ?", systemImage: "mappin.and.ellipse") }
                            if !trip.lines.isEmpty {
                                Button { certificate = trip } label: { Label("Justificatif de retard", systemImage: "doc.badge.clock") }
                            }
                        }
                    }
                } header: {
                    Text(dayTitle(day))
                }
            }

            if monthTrips.isEmpty {
                emptyState
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            Section {
                EmptyView()
            } footer: {
                Text("Tarifs Île-de-France Mobilités 2026, toutes zones\(reduced ? String(localized: ", tarif réduit (moitié prix)") : ""). Liberté+ : plafonné chaque jour au prix du Navigo Jour (12,30 €). Ce sont des estimations : votre relevé officiel est dans l'app Île-de-France Mobilités.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Mes trajets")
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    let holder = model.account.user?.name ?? UserDefaults.standard.string(forKey: GuidanceSession.senderKey)
                    if let url = MonthlyStatement.pdf(month: month, trips: trips, pass: pass, reduced: reduced, holder: holder) {
                        statement = SharedFile(url: url)
                    }
                } label: {
                    Label("Relevé PDF", systemImage: "doc.text")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 14, weight: .semibold))
                }
                .disabled(monthTrips.isEmpty)
                .accessibilityHint("Le relevé du mois, à transmettre à votre employeur")
            }
            ToolbarItem(placement: .topBarTrailing) { passMenu }
        }
        .navigationDestination(isPresented: $showStats) {
            StatsView(trips: trips, pass: pass, reduced: reduced).statistiques("statistiques_trajets")
        }
        .sheet(item: $certificate) { trip in
            DelayCertificateSheet(trip: trip).statistiques("justificatif")
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $alighting) { trip in
            AlightingSheet(trip: trip, suggestion: trip.likelyExit(among: trips)).statistiques("descente")
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $statement) { file in
            ActivityView(items: [file.url])
                .presentationDetents([.medium, .large])
        }
        .task {
            await history.resolveStations()
            await PassAdviceReminder.reschedule()
        }
    }

    // MARK: Bilan carbone

    @ViewBuilder
    private func carbon(_ trips: [TripRecord]) -> some View {
        let footprint = CarbonFootprint.summary(of: trips)
        if footprint.trips > 0 {
            Section {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "leaf")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.live)
                        .frame(width: 40, height: 40)
                        .background(Theme.liveBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("≈ \(Self.kilograms(footprint.avoided)) de CO₂ évités")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("\(Int(footprint.kilometers.rounded())) km en transport · \(footprint.trips) trajet\(footprint.trips > 1 ? "s" : "") guidé\(footprint.trips > 1 ? "s" : "")")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Bilan carbone")
            } footer: {
                Text("Par rapport au même trajet seul en voiture thermique. Estimation d'après les ordres de grandeur de l'ADEME (impactco2.fr), sur les trajets guidés dont la distance est connue.")
            }
        }
    }

    private static func kilograms(_ value: Double) -> String {
        value >= 10 ? String(localized: "\(Int(value.rounded())) kg") : String(format: String(localized: "%.1f kg"), value).replacingOccurrences(of: ".", with: ",")
    }

    // MARK: Mois et bilan

    private var monthPicker: some View {
        HStack {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 36, height: 36)
            }
            .accessibilityLabel("Mois précédent")
            Spacer()
            Text(monthTitle)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
            Spacer()
            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right").frame(width: 36, height: 36)
            }
            .disabled(calendar.isDate(month, equalTo: Date(), toGranularity: .month))
            .accessibilityLabel("Mois suivant")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
    }

    private func summaryCard(_ summary: MonthlyExpenses) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if summary.trips == 0 {
                Text("Aucun trajet")
                    .font(Theme.display(34))
                    .foregroundStyle(Theme.text)
            } else if pass.isFlatRate, let perTrip = summary.costPerTrip {
                Text(euros(perTrip))
                    .font(Theme.display(44))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                Text("par trajet · \(pass.title) \(euros(summary.spent)) · \(tripsText(summary.trips))")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            } else {
                Text(euros(summary.spent))
                    .font(Theme.display(44))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                Text("\(pass.title) · \(tripsText(summary.trips))")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            }
            if summary.trips > 0 {
                Text(detailText(summary))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func comparison(_ summary: MonthlyExpenses) -> some View {
        let cheapest = summary.cheapest
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(TransportPass.allCases) { candidate in
                HStack {
                    Text(candidate.title)
                        .font(.system(size: 15, weight: candidate == pass ? .bold : .regular))
                        .foregroundStyle(Theme.text)
                    if candidate == cheapest {
                        Text("le moins cher")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.background)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.live, in: Capsule())
                    }
                    Spacer()
                    Text(euros(summary.byPass[candidate] ?? 0))
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(candidate == pass ? Theme.text : Theme.textSecondary)
                }
            }
            if let cheapest, cheapest != pass, let mine = summary.byPass[pass], let best = summary.byPass[cheapest], mine - best >= 1 {
                Text("Avec vos trajets de \(monthName), \(cheapest.title) vous aurait coûté \(euros(mine - best)) de moins.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.warning)
                    .padding(.top, 2)
            }
        }
    }

    /// Rien ce mois-ci : la mascotte fait coucou, dit comment les trajets arrivent ici, et ouvre Raccourcis pour
    /// ajouter aussi ceux faits sans guidage.
    private var emptyState: some View {
        VStack(spacing: 10) {
            EmptyState(mood: .waving,
                       title: calendar.isDate(month, equalTo: Date(), toGranularity: .month)
                           ? Text("Aucun trajet ce mois-ci") : Text("Aucun trajet en \(monthName)"),
                       message: Text("Vos trajets guidés s'ajoutent ici tout seuls, avec leur coût."),
                       mascotSize: 96) {
                if let url = URL(string: "shortcuts://") {
                    Button {
                        Haptic.tap.play()
                        openURL(url)
                    } label: {
                        Label("Ouvrir Raccourcis", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
            }
            Text("Pour vos trajets sans guidage : passe Navigo dans le Wallet de l'iPhone, puis dans Raccourcis › Automatisation › + › Transaction, votre carte Navigo, « Exécuter immédiatement », et l'action « Validation au portique Navigo » de Mon Réseau IDF. À faire une seule fois : ensuite, chaque passage au portique devient un trajet, tout seul.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
    }

    private var passMenu: some View {
        Menu {
            Picker("Mon titre de transport", selection: $passRaw) {
                ForEach(TransportPass.allCases) { pass in
                    Text(pass.title).tag(pass.rawValue)
                }
            }
            Toggle("Tarif réduit", isOn: $reduced)
        } label: {
            Label(pass.title, systemImage: "creditcard")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 14, weight: .semibold))
        }
        .accessibilityLabel("Mon titre de transport : \(pass.title)")
    }

    // MARK: Textes

    /// « 2,04 € », « inclus » (forfait), « correspondance » (rien de plus à payer) ou « +0,40 € » (du bus au RER avec
    /// Liberté+ : la différence).
    private func priceText(_ price: TripPrice?) -> String {
        guard let price, let amount = price.amount else { return String(localized: "inclus") }
        guard price.isConnection else { return euros(amount) }
        return amount < 0.005 ? String(localized: "correspondance") : "+" + euros(amount)
    }

    private func euros(_ value: Double) -> String {
        LigneFormat.fare(cents: Int((value * 100).rounded()))
    }

    private func tripsText(_ n: Int) -> String { n == 1 ? String(localized: "1 trajet") : String(localized: "\(n) trajets") }

    private func detailText(_ summary: MonthlyExpenses) -> String {
        var parts: [String] = []
        if summary.railTrips > 0 { parts.append(String(localized: "\(summary.railTrips) en métro, RER ou train")) }
        if summary.busTrips > 0 { parts.append(String(localized: "\(summary.busTrips) en bus ou tram seulement")) }
        return parts.joined(separator: " · ")
    }

    private var monthTitle: String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "LLLL yyyy"
        return formatter.string(from: month).capitalized
    }

    private var monthName: String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "LLLL"
        return formatter.string(from: month)
    }

    private func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return String(localized: "Aujourd'hui") }
        if calendar.isDateInYesterday(day) { return String(localized: "Hier") }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        let title = formatter.string(from: day)
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: month), next <= Date() {
            Haptic.tap.play()
            month = next
        }
    }

    /// Supprimé tout de suite, avec « Annuler » quelques secondes (pas de question avant).
    private func delete(_ trip: TripRecord) {
        Haptic.confirm.play()
        let removal = withAnimation(.snappy) { history.remove(trip) }
        Toasts.shared.show(String(localized: "Trajet supprimé"), systemImage: "trash") {
            withAnimation(.snappy) { TripHistory.shared.restore(removal) }
        }
    }
}

/// Un trajet : heure, départ → arrivée, lignes, durée et coût.
struct TripHistoryRow: View {
    let trip: TripRecord
    let price: String
    /// Rien à payer de plus (forfait, correspondance) : le prix en discret.
    var isIncluded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LigneFormat.time(trip.start))
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                if trip.duration >= 60 {
                    Text(LigneFormat.duration(trip.duration))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if trip.lines.isEmpty {
                        Label(trip.isBusOnly ? String(localized: "Validation en bus ou tram") : String(localized: "Validation au portique"), systemImage: "wave.3.right")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(Array(trip.lines.enumerated()), id: \.offset) { _, line in
                                LineBadge(line: line, size: 20)
                            }
                        }
                    }
                    // Le portique ne dit que l'entrée : un toucher pour ajouter la sortie.
                    if trip.source == .navigo && trip.destination.isEmpty {
                        Text("Sortie ?")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.chip, in: Capsule())
                    }
                }
            }
            Spacer(minLength: 8)
            Text(price)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isIncluded ? Theme.faint : Theme.text)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if trip.source == .navigo && trip.destination.isEmpty {
            return trip.origin == "Validation Navigo" ? String(localized: "Validation Navigo") : String(localized: "Entrée à \(LigneFormat.shortName(trip.origin))")
        }
        return "\(LigneFormat.shortName(trip.origin)) → \(LigneFormat.shortName(trip.destination))"
    }
}
