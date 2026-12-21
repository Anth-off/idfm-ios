import AuthenticationServices
import LigneCore
import SwiftUI

/// Le profil : connexion avec Apple, habitudes (trajets fréquents, lignes, derniers mois), lieux et favoris,
/// et la gestion du compte (synchroniser, exporter, se déconnecter, supprimer).
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var exportURL: URL?
    @State private var exporting = false

    private var account: AccountService { model.account }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                }
                .listRowBackground(Theme.surface)

                if let message = account.message {
                    Section {
                        Label(message, systemImage: "info.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .listRowBackground(Theme.surface)
                }

                if !account.isAvailable {
                    unavailable
                } else if !account.isSignedIn {
                    signIn
                } else {
                    habitsSections
                    placesSection
                    accountSection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Profil")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .refreshable { await account.sync() }
            .task { if account.isSignedIn { await account.sync() } }
            .onChange(of: account.isSignedIn) { _, connected in
                if !connected { exportURL = nil }
            }
            .confirmationDialog("Supprimer votre compte ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer mon compte", role: .destructive) {
                    Task { await account.deleteAccount() }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Vos lieux, favoris, réglages et trajets sont effacés du serveur, tout de suite et pour de bon. Ce qui est sur cet iPhone reste.")
            }
            .animation(.snappy, value: account.isSignedIn)
            .animation(.snappy, value: account.message)
        }
    }

    // MARK: En-tête

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Theme.position, Color(hex: "B48CFF")], startPoint: .topLeading, endPoint: .bottomTrailing))
                if let initials {
                    Text(initials)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: "person")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.user?.name ?? (account.isSignedIn ? String(localized: "Votre profil") : String(localized: "Pas encore de compte")))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Theme.text)
                if let email = account.user?.email {
                    Text(email)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                syncStatus
            }
        }
        .padding(.vertical, 6)
    }

    private var initials: String? {
        guard let name = account.user?.name, !name.isEmpty else { return nil }
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? nil : String(letters).uppercased()
    }

    @ViewBuilder
    private var syncStatus: some View {
        if account.isSyncing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Synchronisation…")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.muted)
        } else if let lastSync = account.lastSync {
            Label("Synchronisé à \(LigneFormat.time(lastSync))", systemImage: "checkmark.icloud")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.live)
        } else if !account.isSignedIn {
            Text("Tout reste sur cet iPhone")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
        }
    }

    // MARK: Sans compte

    private var unavailable: some View {
        Section {
            Text("Les comptes arrivent bientôt : cette version n'est pas encore reliée au serveur. Vos lieux, favoris et trajets restent sur cet iPhone en attendant.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
        }
        .listRowBackground(Theme.surface)
    }

    private var signIn: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                benefit("mappin.and.ellipse", Theme.position, String(localized: "Vos lieux et vos favoris"), String(localized: "Maison, travail et lieux préférés, sur tous vos appareils."))
                benefit("clock.arrow.circlepath", Theme.live, String(localized: "Vos trajets sauvegardés"), String(localized: "L'historique et les dépenses ne se perdent plus en changeant d'iPhone."))
                benefit("chart.bar", Theme.warning, String(localized: "Vos habitudes"), String(localized: "Trajets fréquents, heure habituelle de départ, lignes les plus prises."))
                SignInWithAppleButton(.signIn) { request in
                    account.prepare(request)
                } onCompletion: { result in
                    Task { await account.complete(result) }
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .disabled(account.isWorking)
                .opacity(account.isWorking ? 0.6 : 1)
                .overlay {
                    if account.isWorking { ProgressView().tint(Theme.background) }
                }
                .padding(.top, 4)
            }
            .padding(.vertical, 8)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Apple ne nous transmet que l'adresse e-mail que vous choisissez de partager (elle peut rester masquée). Vous pouvez supprimer votre compte à tout moment.")
                if let url = account.privacyURL {
                    Link("Politique de confidentialité", destination: url)
                }
            }
        }
        .listRowBackground(Theme.surface)
    }

    private func benefit(_ icon: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Habitudes

    @ViewBuilder
    private var habitsSections: some View {
        if let habits = account.habits, habits.tripCount >= 2 {
            if !habits.routes.isEmpty {
                Section("Vos trajets fréquents") {
                    ForEach(habits.routes) { route in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(LigneFormat.shortName(route.origin)) → \(LigneFormat.shortName(route.destination))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text(routeDetail(route))
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.muted)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(Theme.surface)
            }
            let lines = habits.lines.compactMap { entry in entry.line.map { ($0, entry.count) } }
            if !lines.isEmpty {
                Section("Vos lignes") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, entry in
                                VStack(spacing: 6) {
                                    LineBadge(line: entry.0, size: 34)
                                    Text("×\(entry.1)")
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.muted)
                                }
                                .popIn(index)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                }
                .listRowBackground(Theme.surface)
            }
            Section {
                MonthBars(months: habits.months)
                    .frame(height: 120)
                    .padding(.vertical, 6)
            } header: {
                Text("Ces derniers mois")
            } footer: {
                Text("\(habits.tripCount) trajet\(habits.tripCount > 1 ? "s" : "") enregistré\(habits.tripCount > 1 ? "s" : "")\(habits.stations.first.map { String(localized: " · vous validez le plus souvent à \(LigneFormat.shortName($0.name))") } ?? "").")
            }
            .listRowBackground(Theme.surface)
        } else {
            Section("Vos habitudes") {
                Text("Elles apparaîtront ici après quelques trajets guidés ou validations Navigo : trajets fréquents, heure habituelle de départ, lignes les plus prises.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            }
            .listRowBackground(Theme.surface)
        }
    }

    private func routeDetail(_ route: Habits.Route) -> String {
        var parts = [String(localized: "\(route.count) trajets")]
        if let time = route.usualDeparture {
            let hour = L10n.language == "fr" ? time.replacingOccurrences(of: ":", with: " h ") : time
            parts.append(route.onWeekdays
                ? String(localized: "souvent vers \(hour) en semaine")
                : String(localized: "souvent vers \(hour) le week-end"))
        }
        if let minutes = route.averageMinutes { parts.append(String(localized: "\(minutes) min")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Lieux

    private var placesSection: some View {
        Section {
            placeRow("house", "Maison", model.home?.label)
            placeRow("briefcase", "Travail", model.work?.label)
            ForEach(model.favorites) { favorite in
                placeRow("star", favorite.name, favorite.place.label)
            }
        } header: {
            Text("Vos lieux")
        } footer: {
            Text("Ajoutez ou modifiez-les depuis l'accueil (appui long sur un lieu).")
        }
        .listRowBackground(Theme.surface)
    }

    private func placeRow(_ icon: String, _ title: String, _ value: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 30, height: 30)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Text(value.map { LigneFormat.shortName($0) } ?? "—")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
    }

    // MARK: Compte

    private var accountSection: some View {
        Section {
            NavigationLink {
                AndroidPairingView(account: account)
            } label: {
                Label("Jumeler un Android", systemImage: "iphone.gen3.radiowaves.left.and.right")
            }
            Button {
                Task { await account.sync() }
            } label: {
                Label("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(account.isSyncing)
            if let exportURL {
                ShareLink(item: exportURL) {
                    Label("Partager l'export de mes données", systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    exporting = true
                    Task {
                        exportURL = await account.exportFile()
                        exporting = false
                    }
                } label: {
                    Label(exporting ? String(localized: "Préparation…") : String(localized: "Exporter mes données"), systemImage: "doc.text")
                }
                .disabled(exporting)
            }
            Button {
                Task { await account.signOut() }
            } label: {
                Label("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right")
            }
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Supprimer mon compte", systemImage: "trash")
            }
            .disabled(account.isWorking)
        } header: {
            Text("Compte")
        } footer: {
            if let url = account.privacyURL {
                Link("Politique de confidentialité", destination: url)
            }
        }
        .tint(Theme.text)
        .listRowBackground(Theme.surface)
    }
}

/// Les trajets des derniers mois, en barres.
struct MonthBars: View {
    let months: [Habits.Month]
    @State private var revealed = false

    var body: some View {
        let maximum = max(1, months.map(\.trips).max() ?? 1)
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(months) { month in
                VStack(spacing: 6) {
                    Text("\(month.trips)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(month.trips > 0 ? Theme.textSecondary : Theme.faint)
                    GeometryReader { proxy in
                        VStack {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(month.id == months.last?.id ? Theme.live : Theme.position.opacity(0.75))
                                .frame(height: max(4, proxy.size.height * CGFloat(month.trips) / CGFloat(maximum) * (revealed ? 1 : 0.02)))
                        }
                    }
                    Text(label(month.month))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .onAppear { withAnimation(.spring(response: 0.8, dampingFraction: 0.8)) { revealed = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(months.map { String(localized: "\(label($0.month)) : \($0.trips) trajets") }.joined(separator: ", "))
    }

    private func label(_ month: String) -> String {
        // Les mois abrégés dans la langue de l'app (« févr. », « Feb »).
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "fr")
        let names = calendar.shortMonthSymbols
        guard let number = Int(month.suffix(2)), (1...12).contains(number), names.count == 12 else { return month }
        return names[number - 1]
    }
}
