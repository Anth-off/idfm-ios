import LigneCore
import SwiftUI

/// Bloc « État du trafic » de l'accueil : pastilles des lignes et alerte la plus grave.
struct TrafficSummary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("État du trafic")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if let updated = model.trafficUpdated {
                    Text(updated, format: .relative(presentation: .named))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }

            switch model.trafficLoad {
            case .failed(let message) where model.statuses.isEmpty:
                Text(message).font(.system(size: 13)).foregroundStyle(Theme.muted)
            case .loading where model.statuses.isEmpty:
                ProgressView().tint(Theme.muted)
            default:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 34, maximum: 40), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(Array(model.statuses.enumerated()), id: \.element.id) { index, status in
                        StatusBadge(status: status)
                            .popIn(index)
                    }
                }
                if let worst = model.worstStatuses.first, let message = worst.messages.first {
                    TrafficAlert(title: worst.line.displayName, message: message)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }
}

struct StatusBadge: View {
    let status: LineStatus

    var body: some View {
        LineBadge(line: status.line, size: 32)
            .overlay(alignment: .topTrailing) {
                if status.level != .normal {
                    Circle()
                        .fill(status.level == .blocked ? Theme.blocked : Theme.warning)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                        .offset(x: 3, y: -3)
                        .phaseAnimator(Effects.shared.reduced ? [1.0] : [1.0, 1.25]) { dot, scale in dot.scaleEffect(scale) } animation: { _ in .easeInOut(duration: 0.9) }
                }
            }
            .accessibilityLabel("\(status.line.displayName) : \(TrafficText.label(status.level))")
    }
}

enum TrafficText {
    static func label(_ level: TrafficLevel) -> String {
        switch level {
        case .normal: return String(localized: "trafic normal")
        case .disrupted: return String(localized: "perturbé")
        case .blocked: return "interrompu"
        }
    }
}

/// Onglet Trafic : les signalements des voyageurs, mes lignes, chaque ligne de métro, RER, train et tram, puis les bus
/// touchés en ce moment ; une recherche pour toute autre ligne. Chaque ligne ouvre sa page (en cours, à venir).
struct TrafficView: View {
    @Environment(AppModel.self) private var model
    @State private var reports: [CommunityReport] = []
    @State private var reporting: ReportTarget?
    @State private var needsAccount = false
    @State private var showProfile = false
    @State private var query = ""

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        List {
            if isSearching {
                searchResults
            } else {
                overview
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Trafic")
        .toolbarBackground(Theme.background, for: .navigationBar)
        .searchable(text: $query, prompt: Text("Une ligne : bus 75, N151, RER B…"))
        .onSubmit(of: .search) { Statistiques.action("trafic_recherche") }
        .refreshable {
            await model.refreshTraffic()
            await model.refreshTrafficFeed(force: true)
            reports = await model.account.reports()
        }
        .task {
            if model.statuses.isEmpty { await model.refreshTraffic() }
            // Les signalements et l'info trafic changent vite : relus toutes les minutes tant que l'onglet est ouvert.
            while !Task.isCancelled {
                await model.refreshTrafficFeed()
                let fresh = await model.account.reports()
                withAnimation(.snappy) { reports = fresh }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .sheet(item: $reporting) { target in
            ReportSheet(target: target) { report in
                if let report {
                    reports.removeAll { $0.key == report.key }
                    reports.insert(report, at: 0)
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("Compte nécessaire", isPresented: $needsAccount) {
            Button("Se connecter") { showProfile = true }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Pour confirmer ou contester un signalement, connectez-vous avec Apple : cela évite les faux avis.")
        }
        .sheet(isPresented: $showProfile) {
            ProfileView().presentationDragIndicator(.visible).statistiques("profil")
        }
        .overlay {
            if let message = model.trafficLoad.errorMessage, model.statuses.isEmpty, model.trafficFeed == nil, !isSearching {
                ContentUnavailableView("Trafic indisponible", systemImage: "wifi.exclamationmark", description: Text(message))
            }
        }
    }

    // MARK: Vue d'ensemble

    @ViewBuilder
    private var overview: some View {
        if !reports.isEmpty {
            Section {
                ForEach(reports) { report in
                    CommunityReportRow(report: report) { confirm in vote(report, confirm: confirm) }
                        .padding(.vertical, 4)
                        .listRowBackground(Theme.warningBackground)
                }
            } header: {
                Text("Signalé par les voyageurs")
            } footer: {
                Text("Avant l'annonce officielle. Touchez « Moi aussi » si vous le constatez, « C'est reparti » sinon.")
            }
        }
        if model.isDemo {
            Section {
                Text("Mode démo : ces états de ligne sont des exemples.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.warning)
            }
            .listRowBackground(Theme.warningBackground)
        }
        let mine = model.myLines
        if !mine.isEmpty {
            Section {
                ForEach(mine, id: \.self) { line in
                    lineRow(line, status: officialStatus(for: line))
                }
            } header: {
                Text("Mes lignes")
            } footer: {
                Text("Les lignes de vos derniers trajets. Touchez une ligne pour tout voir : en cours, à venir, arrêts fermés.")
            }
        }
        section(String(localized: "Métro"), mode: .metro)
        section("RER", mode: .rer)
        section("Transilien", mode: .train)
        section("Tramway", mode: .tram)
        let buses = Array((model.trafficFeed?.current(in: [.bus, .cable, .other], now: Date()) ?? []).prefix(40))
        if !buses.isEmpty {
            Section {
                ForEach(buses) { item in
                    lineRow(item.line, status: nil)
                }
            } header: {
                Text("Bus en ce moment")
            } footer: {
                Text("Interruptions et incidents du jour. Travaux, déviations et arrêts déplacés : cherchez la ligne pour les voir.")
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, mode: TransitMode) -> some View {
        let items = model.statuses.filter { $0.line.mode == mode }
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { status in
                    lineRow(status.line, status: status)
                }
            }
        }
    }

    // MARK: Recherche

    @ViewBuilder
    private var searchResults: some View {
        let lines = searchLines
        if lines.isEmpty {
            Section {
                Text("Aucune perturbation annoncée pour « \(query.trimmingCharacters(in: .whitespaces)) ». Une ligne absente de l'info trafic roule normalement.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
            }
            .listRowBackground(Theme.surface)
        } else {
            Section("Lignes") {
                ForEach(lines, id: \.self) { line in
                    lineRow(line, status: officialStatus(for: line))
                }
            }
        }
    }

    /// Les lignes de l'état officiel (métro, RER, train, tram) dont le numéro répond, puis celles de l'info trafic.
    private var searchLines: [LineInfo] {
        var lines = model.statuses
            .compactMap { status in TrafficFeed.match(code: status.line.code, mode: status.line.mode, query: query).map { (line: status.line, rank: $0) } }
            .sorted { $0.rank < $1.rank }
            .map { $0.line }
        for found in model.trafficFeed?.search(query) ?? [] where !lines.contains(where: { AppModel.sameLine($0, found.line) }) {
            lines.append(found.line)
        }
        return Array(lines.prefix(30))
    }

    // MARK: Une ligne

    private struct RowInfo {
        let headline: String
        let details: [String]
        let tint: Color
    }

    private func officialStatus(for line: LineInfo) -> LineStatus? {
        model.statuses.first { AppModel.sameLine($0.line, line) }
    }

    /// L'état officiel s'il signale quelque chose, sinon l'info trafic de toutes les lignes (bus, arrêts fermés, à venir).
    private func describe(_ line: LineInfo, status: LineStatus?) -> RowInfo {
        if let status, status.level != .normal {
            return RowInfo(headline: TrafficText.label(status.level).capitalized, details: status.messages, tint: color(status.level))
        }
        if let feed = model.trafficFeed?.line(for: line) {
            if feed.level != .normal {
                return RowInfo(headline: feed.summary, details: feed.title.map { [$0] } ?? [], tint: feed.works ? Theme.warning : color(feed.level))
            }
            if feed.partial {
                return RowInfo(headline: feed.summary, details: feed.title.map { [$0] } ?? [], tint: Theme.warning)
            }
            if feed.upcoming > 0 {
                return RowInfo(headline: String(localized: "Trafic normal"), details: [feed.summary], tint: Theme.live)
            }
        }
        return RowInfo(headline: String(localized: "Trafic normal"), details: status?.messages ?? [], tint: Theme.live)
    }

    private func lineRow(_ line: LineInfo, status: LineStatus?) -> some View {
        let info = describe(line, status: status)
        return NavigationLink {
            LineTrafficView(line: line)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                LineBadge(line: line, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.headline)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(info.tint)
                    ForEach(info.details, id: \.self) { message in
                        Text(message)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(3)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Theme.surface)
        .swipeActions(edge: .trailing) {
            Button { reporting = ReportTarget(line: line) } label: {
                Label("Signaler", systemImage: "exclamationmark.bubble")
            }
            .tint(Theme.warning)
        }
        .contextMenu {
            Button("Signaler un retard ou une suppression", systemImage: "exclamationmark.bubble") {
                reporting = ReportTarget(line: line)
            }
        }
    }

    private func vote(_ report: CommunityReport, confirm: Bool) {
        guard model.account.isSignedIn else {
            needsAccount = true
            return
        }
        Task {
            let updated: CommunityReport? = (try? await model.account.vote(report, confirm: confirm)) ?? nil
            withAnimation(.snappy) {
                if let updated, let index = reports.firstIndex(where: { $0.key == report.key }) {
                    reports[index] = updated
                } else if !confirm {
                    reports.removeAll { $0.key == report.key }
                }
            }
        }
    }

    private func color(_ level: TrafficLevel) -> Color {
        switch level {
        case .normal: return Theme.live
        case .disrupted: return Theme.warning
        case .blocked: return Theme.blocked
        }
    }
}
