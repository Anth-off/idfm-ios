#if OUTILS || DEBUG
import Charts
import LigneCore
import SwiftUI

/// Le tableau de bord des statistiques d'utilisation (version TestFlight seulement, avec la clé d'administration du
/// serveur) : combien de personnes utilisent l'app, combien de temps, ce qu'elles consultent, si elles reviennent.
/// Des nombres seulement : le serveur ne renvoie jamais le numéro d'une installation.
struct StatistiquesView: View {
    @State private var channel = "appstore"
    @State private var dashboard: UsageDashboard?
    @State private var error: String?
    @State private var loading = false
    @State private var updatedAt: Date?

    private static let adminKey: String? = {
        let value = (Bundle.main.object(forInfoDictionaryKey: "LigneAdminToken") as? String)?.trimmingCharacters(in: .whitespaces)
        guard let value, !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }()

    var body: some View {
        List {
            Section {
                Picker("Utilisateurs", selection: $channel) {
                    Text("App Store").tag("appstore")
                    Text("TestFlight (tests)").tag("testflight")
                }
                .pickerStyle(.segmented)
            } footer: {
                if let updatedAt {
                    Text("Mis à jour à \(updatedAt.formatted(date: .omitted, time: .shortened)). Tirez vers le bas pour actualiser.")
                }
            }

            if Self.adminKey == nil {
                Section {
                    Text("Clé d'administration absente : seule la version TestFlight envoyée par le workflow la contient.")
                        .foregroundStyle(Theme.muted)
                }
            } else if let error, dashboard == nil {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
            } else if let dashboard {
                content(dashboard)
            } else if loading {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("Statistiques de l'app")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: channel) { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder
    private func content(_ d: UsageDashboard) -> some View {
        Section {
            row("Nouveaux aujourd'hui", "\(d.totals.installsToday)")
            row("Nouveaux, 7 derniers jours", "\(d.totals.installs7)")
            row("Installations depuis le début", "\(d.totals.installs)")
            row("Actifs aujourd'hui", "\(d.totals.active1)")
            row("Actifs, 7 derniers jours", "\(d.totals.active7)")
            row("Actifs, 30 derniers jours", "\(d.totals.active30)")
        } header: {
            Text("Utilisateurs")
        } footer: {
            Text("Nouveau : première ouverture de l'app. Actif : l'a ouverte au moins une fois sur la période.")
        }

        Section {
            Chart(d.days) { day in
                BarMark(x: .value("Jour", Self.date(day.day), unit: .day), y: .value("Actifs", day.active))
                    .foregroundStyle(Theme.position.opacity(0.75))
                if day.installs > 0 {
                    PointMark(x: .value("Jour", Self.date(day.day), unit: .day), y: .value("Nouveaux", day.installs))
                        .foregroundStyle(Theme.live)
                        .symbolSize(60)
                }
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
            .frame(height: 180)
            .padding(.vertical, 6)
        } header: {
            Text("30 derniers jours")
        } footer: {
            Text("Barres : utilisateurs actifs chaque jour. Points verts : nouveaux.")
        }

        Section {
            row("Ouvertures", "\(d.sessions7.count)")
            row("Durée moyenne", Self.duration(d.sessions7.avgSeconds))
            row("Durée médiane", Self.duration(d.sessions7.medianSeconds))
            row("Ouvertures par utilisateur", d.sessions7.perUser.map { String(format: "%.1f", $0).replacingOccurrences(of: ".", with: ",") } ?? "–")
        } header: {
            Text("Utilisation, 7 derniers jours")
        } footer: {
            Text("Médiane : la moitié des utilisations dure moins, l'autre moitié plus.")
        }

        Section {
            row("Reviennent un autre jour", Self.percent(d.retention.returned, of: d.retention.cohort))
            row("Le lendemain", Self.percent(d.retention.day1, of: d.retention.day1Cohort))
            row("Une semaine après ou plus", Self.percent(d.retention.day7, of: d.retention.day7Cohort))
        } header: {
            Text("Fidélité")
        } footer: {
            Text("Parmi les nouveaux des 30 derniers jours (hors aujourd'hui).")
        }

        counts("Écrans consultés, 7 derniers jours", d.screens)
        counts("Fonctions utilisées, 7 derniers jours", d.actions)

        if !d.versions.isEmpty || !d.languages.isEmpty {
            Section {
                ForEach(d.versions) { row("Version \($0.value)", "\($0.users)") }
                ForEach(d.languages) { row(Self.languages[$0.value] ?? $0.value, "\($0.users)") }
            } header: {
                Text("Versions (7 jours) et langues (30 jours)")
            }
        }

        Section {
            row("Comptes", "\(d.accounts.total)")
            row("Créés, 7 derniers jours", "\(d.accounts.new7)")
        } header: {
            Text("Comptes « Se connecter avec Apple »")
        } footer: {
            Text("La connexion est facultative : la plupart des utilisateurs n'ont pas de compte.")
        }
    }

    @ViewBuilder
    private func counts(_ title: String, _ items: [UsageDashboard.Count]) -> some View {
        Section {
            if items.isEmpty {
                Text("Rien pour l'instant").foregroundStyle(Theme.muted)
            }
            ForEach(items) { item in
                HStack {
                    Text(Self.names[item.name] ?? item.name)
                    Spacer()
                    Text("\(item.count)")
                        .monospacedDigit()
                    Text("· \(item.users) pers.")
                        .foregroundStyle(Theme.muted)
                        .monospacedDigit()
                }
            }
        } header: {
            Text(title)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).monospacedDigit().foregroundStyle(Theme.text)
        }
    }

    private func load() async {
        guard let key = Self.adminKey else { return }
        let config = AppConfig.load()
        guard let host = config.accountHost, let url = URL(string: "https://\(host)") else {
            error = "Serveur non configuré dans cette version."
            return
        }
        loading = true
        defer { loading = false }
        do {
            dashboard = try await UsageClient(baseURL: url, token: config.proxyToken).dashboard(adminKey: key, channel: channel)
            error = nil
            updatedAt = Date()
        } catch {
            self.error = "Tableau de bord indisponible pour l'instant (le serveur est-il à jour ?)."
        }
    }

    // MARK: Mise en forme

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func date(_ day: String) -> Date {
        dayParser.date(from: day) ?? Date()
    }

    private static func duration(_ seconds: Int?) -> String {
        guard let seconds else { return "–" }
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60, rest = seconds % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    private static func percent(_ value: Double?, of cohort: Int) -> String {
        guard let value, cohort > 0 else { return "–" }
        return "\(Int((value * 100).rounded())) % (sur \(cohort))"
    }

    private static let languages = [
        "fr": "En français", "en": "En anglais", "es": "En espagnol", "de": "En allemand", "it": "En italien",
    ]

    /// Les noms courts envoyés par l'app (Statistiques.screen / action), en clair.
    private static let names: [String: String] = [
        "trajet": "Onglet Trajet", "carte": "Onglet Carte", "mes_trajets": "Onglet Mes trajets", "trafic": "Onglet Trafic",
        "reglages": "Onglet Réglages", "itineraires": "Itinéraires", "detail_trajet": "Détail d'un trajet", "guidage": "Guidage",
        "correspondance": "Correspondance", "recherche_lieu": "Recherche d'un lieu", "profil": "Profil",
        "statistiques_trajets": "Statistiques des trajets", "vehicule": "Véhicule sur la carte", "alerte_securite": "Alerte 3117",
        "justificatif": "Justificatif de retard", "descente": "Où suis-je descendu", "recherche": "Recherches d'itinéraire", "guidage_debut": "Guidages démarrés",
        "guidage_arrivee": "Guidages jusqu'à l'arrivée", "plan_b": "Plan B (ligne évitée)", "plan_b_alerte": "Plan B depuis une alerte",
        "partage_trajet": "Trajets partagés", "affluence": "Affluence signalée", "signalement": "Signalements",
        "connexion": "Connexions", "compte_cree": "Comptes créés", "rentre_ce_soir": "« Je rentre ce soir »",
        "nouveautes": "Nouveautés de la version", "mise_a_jour": "Fenêtre « Nouvelle version »",
        "maj_app_store": "Mise à jour ouverte dans l'App Store", "maj_plus_tard": "Mise à jour reportée",
        "trafic_ligne": "Page trafic d'une ligne", "trafic_x": "Messages sur X ouverts", "trafic_recherche": "Recherche d'une ligne (trafic)",
    ]
}
#endif
