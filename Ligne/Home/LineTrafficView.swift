import LigneCore
import SwiftUI

/// La page d'une ligne : ses perturbations en cours, à venir, et ses informations, d'après l'info trafic officielle
/// d'Île-de-France Mobilités (la même que sur les comptes des lignes), avec de quoi signaler un problème et voir ce
/// qu'en disent les voyageurs.
struct LineTrafficView: View {
    let line: LineInfo

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var detail: LineTraffic?
    @State private var load: LoadState = .idle
    @State private var reporting: ReportTarget?

    var body: some View {
        List {
            header
            if load.isLoading && detail == nil {
                Section {
                    HStack {
                        Spacer()
                        ProgressView().tint(Theme.muted)
                        Spacer()
                    }
                }
                .listRowBackground(Color.clear)
            }
            if let detail, !detail.disruptions.isEmpty {
                disruptions(String(localized: "En cours"), detail.current)
                disruptions(String(localized: "À venir"), detail.upcoming)
                disruptions(String(localized: "Informations"), detail.information)
            } else {
                fallback
            }
            if isQuiet {
                Section {
                    Label("Aucune perturbation annoncée sur cette ligne.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.live)
                }
                .listRowBackground(Theme.surface)
            }
            actions
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(line.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(item: $reporting) { target in
            ReportSheet(target: target)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .statistiques("trafic_ligne")
    }

    // MARK: En-tête

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                LineBadge(line: line, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.displayName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(headline)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(headlineColor)
                    if let updated = detail?.updatedAt {
                        Text("Mis à jour \(updated, format: .relative(presentation: .named))")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .listRowBackground(Theme.surface)
    }

    /// L'état officiel de la ligne (métro, RER, train, tram), s'il est connu.
    private var officialStatus: LineStatus? {
        model.statuses.first { AppModel.sameLine($0.line, line) }
    }

    /// Une fois le détail chargé, lui seul fait foi (le résumé de l'onglet peut avoir une minute de retard).
    private var feedLine: TrafficLine? {
        if let detail { return detail.line }
        return model.trafficFeed?.line(for: line)
    }

    /// Même priorité que l'onglet Trafic : l'info trafic d'abord, l'état officiel s'il est seul à signaler quelque
    /// chose ou s'il dit la ligne interrompue (voir TrafficRow).
    private var row: TrafficRow {
        TrafficRow.describe(status: officialStatus, found: feedLine)
    }

    /// Rien en ce moment, des perturbations à venir : « Perturbation à venir », en gris (la page les détaille).
    private var onlyUpcoming: Bool {
        guard let feed = feedLine, TrafficRow.officialFirst(officialStatus, feed) == nil else { return false }
        return !feed.isAffectedNow && feed.upcoming > 0
    }

    private var headline: String {
        if onlyUpcoming, let feed = feedLine { return feed.summary }
        return row.headline
    }

    private var headlineColor: Color {
        onlyUpcoming ? Theme.muted : TrafficView.tint(row.tone)
    }

    /// Rien d'annoncé : ni perturbation, ni information, ni message officiel.
    private var isQuiet: Bool {
        guard load == .loaded else { return false }
        if let detail, !detail.disruptions.isEmpty { return false }
        if let status = officialStatus, status.level != .normal || !status.messages.isEmpty { return false }
        return true
    }

    // MARK: Perturbations

    @ViewBuilder
    private func disruptions(_ title: String, _ items: [TrafficDisruption]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    DisruptionRow(disruption: item)
                }
            }
        }
    }

    /// Sans l'info trafic du serveur (mode démo, serveur injoignable, rien encore pour cette ligne) : le message
    /// officiel de l'état des lignes.
    @ViewBuilder
    private var fallback: some View {
        if detail == nil, let message = load.errorMessage {
            Section {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
            .listRowBackground(Theme.surface)
        }
        if let status = officialStatus, !status.messages.isEmpty {
            Section("Message officiel") {
                ForEach(status.messages, id: \.self) { message in
                    Text(message)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .listRowBackground(Theme.surface)
        }
    }

    // MARK: Actions

    private var actions: some View {
        Section {
            Button {
                reporting = ReportTarget(line: line)
            } label: {
                Label("Signaler un retard ou une suppression", systemImage: "exclamationmark.bubble")
            }
            if let url = TrafficLinks.liveSearch(for: line) {
                Button {
                    Statistiques.action("trafic_x")
                    openURL(url)
                } label: {
                    Label("Ce qu'en disent les voyageurs sur X", systemImage: "bubble.left.and.bubble.right")
                }
            }
        } footer: {
            Text("Info trafic officielle d'Île-de-France Mobilités, la même que sur les comptes des lignes, relue toutes les deux minutes.")
        }
        .listRowBackground(Theme.surface)
    }

    private func reload() async {
        guard let id = line.id ?? model.trafficFeed?.line(for: line)?.id, !model.isDemo else {
            load = .loaded
            return
        }
        if detail == nil { load = .loading }
        do {
            let fresh = try await model.account.lineTraffic(id: id)
            withAnimation(.snappy) { detail = fresh }
            load = .loaded
        } catch {
            load = .failed(AccountService.describe(error))
        }
    }
}

/// Une perturbation : titre, quand elle finit (ou commence), les arrêts touchés, le message complet (touché : déplié).
private struct DisruptionRow: View {
    let disruption: TrafficDisruption
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                Text(disruption.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let when = TrafficFeedText.when(disruption, now: Date()) {
                Text(when.prefix(1).uppercased() + when.dropFirst())
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
            }
            if let stops = TrafficFeedText.stops(disruption) {
                Text(stops)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !disruption.text.isEmpty {
                Text(disruption.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(expanded ? nil : 4)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
            }
            if disruption.periods.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(disruption.periods.prefix(4)), id: \.begin) { period in
                        Text(TrafficFeedText.range(period, now: Date()))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                    if disruption.periodCount > 4 {
                        Text("et \(disruption.periodCount - 4) autres créneaux")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Theme.surface)
    }

    private var tint: Color {
        switch disruption.level {
        case .blocked: return Theme.blocked
        case .disrupted: return Theme.warning
        case .normal: return Theme.muted
        }
    }

    private var icon: String {
        switch disruption.cause {
        case .works: return "hammer.fill"
        case .disruption: return disruption.level == .blocked ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
        case .information: return "info.circle.fill"
        }
    }
}
