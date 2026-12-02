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

/// Onglet Trafic : les signalements des voyageurs, puis chaque ligne et ses messages officiels.
struct TrafficView: View {
    @Environment(AppModel.self) private var model
    @State private var reports: [CommunityReport] = []
    @State private var reporting: ReportTarget?
    @State private var needsAccount = false
    @State private var showProfile = false

    var body: some View {
        List {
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
            section(String(localized: "Métro"), mode: .metro)
            section("RER", mode: .rer)
            section("Transilien", mode: .train)
            section("Tramway", mode: .tram)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Trafic")
        .toolbarBackground(Theme.background, for: .navigationBar)
        .refreshable {
            await model.refreshTraffic()
            reports = await model.account.reports()
        }
        .task {
            if model.statuses.isEmpty { await model.refreshTraffic() }
            // Les signalements changent vite : relus toutes les minutes tant que l'onglet est ouvert.
            while !Task.isCancelled {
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
            if let message = model.trafficLoad.errorMessage, model.statuses.isEmpty {
                ContentUnavailableView("Trafic indisponible", systemImage: "wifi.exclamationmark", description: Text(message))
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, mode: TransitMode) -> some View {
        let items = model.statuses.filter { $0.line.mode == mode }
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { status in
                    HStack(alignment: .top, spacing: 14) {
                        LineBadge(line: status.line, size: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(status.level == .normal ? String(localized: "Trafic normal") : TrafficText.label(status.level).capitalized)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(color(status.level))
                            ForEach(status.messages, id: \.self) { message in
                                Text(message)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Theme.surface)
                    .swipeActions(edge: .trailing) {
                        Button { reporting = ReportTarget(line: status.line) } label: {
                            Label("Signaler", systemImage: "exclamationmark.bubble")
                        }
                        .tint(Theme.warning)
                    }
                    .contextMenu {
                        Button("Signaler un retard ou une suppression", systemImage: "exclamationmark.bubble") {
                            reporting = ReportTarget(line: status.line)
                        }
                    }
                }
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
