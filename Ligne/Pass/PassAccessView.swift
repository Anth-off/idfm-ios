import SwiftUI

struct PassAccessView: View {
    @Environment(AppModel.self) private var model
    @State private var showProfile = false
    @State private var showOwner = false
    @State private var copied = false
    @State private var refreshing = false
    private var access: PassAccess { model.networkPass.access }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if access.isOwner {
                Button { showOwner = true } label: {
                    HStack {
                        Label("Offrir un Pass", systemImage: "gift.fill")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .font(.headline).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("networkpass.owner")
                .sheet(isPresented: $showOwner) {
                    PassOwnerView().id(model.account.sessionID)
                }
                Divider()
            }
            if let status = access.current {
                Label("Mon code de compte", systemImage: "person.crop.circle").font(.headline)
                Text(verbatim: PassAccount.display(status.code))
                    .font(.system(.headline, design: .monospaced)).textSelection(.enabled).privacySensitive()
                Text("Ce code permet au propriétaire de vous offrir le Pass. Il ne donne pas accès à votre compte.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                Button {
                    UIPasteboard.general.string = status.code
                    copied = true
                } label: {
                    Label(copied ? String(localized: "Code copié") : String(localized: "Copier le code"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(minHeight: 44)
                }
                .onChange(of: status.code) { _, _ in copied = false }
            } else if !model.account.isSignedIn {
                Text("Connectez-vous pour recevoir ou retrouver un Pass offert.")
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                Button("Se connecter avec Apple") { showProfile = true }
                    .frame(minHeight: 44)
                    .sheet(isPresented: $showProfile) { ProfileView() }
            } else if !access.unavailable {
                ProgressView()
            }
            if model.account.isSignedIn {
                if access.unavailable {
                    Text("Vérification du Pass impossible. Réessayez une fois en ligne.")
                        .font(.footnote).foregroundStyle(Theme.warningText)
                }
                Button {
                    refreshing = true
                    Task {
                        await access.refresh()
                        refreshing = false
                    }
                } label: {
                    Label("Actualiser mes accès", systemImage: "arrow.clockwise").frame(minHeight: 44)
                }
                .disabled(refreshing || access.saving)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.subheadline.bold()).tint(Color(hex: "9AC6FF")).card()
        .onChange(of: access.isOwner) { _, owner in if !owner { showOwner = false } }
    }
}

private struct PassOwnerView: View {
    struct Action: Identifiable {
        let id = UUID()
        let code: String
        let days: Int?
        let session: UUID
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var days = 30
    @State private var action: Action?
    @State private var notice: String?
    private var normalized: String { PassAccount.normalize(code) }
    private var access: PassAccess { model.networkPass.access }

    var body: some View {
        NavigationStack {
            if access.isOwner {
                Form {
                    Section {
                        TextField("Code de compte", text: $code)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced)).privacySensitive()
                        Picker("Durée", selection: $days) {
                            Text("7 jours").tag(7)
                            Text("30 jours").tag(30)
                            Text("90 jours").tag(90)
                            Text("365 jours").tag(365)
                            Text("À vie").tag(0)
                        }
                        Button("Offrir un Pass") {
                            action = Action(code: normalized, days: days, session: model.account.sessionID)
                        }
                        .disabled(normalized.count != 16 || !normalized.allSatisfy(\.isHexDigit) || normalized == access.current?.code)
                    } header: {
                        Text("Propriétaire")
                    } footer: {
                        Text("La nouvelle durée remplace le cadeau précédent. Les abonnements Apple restent indépendants.")
                    }
                    Section("Pass offerts") {
                        let gifts = access.current?.gifts ?? []
                        if gifts.isEmpty {
                            Text("Aucun Pass offert en cours.").foregroundStyle(.secondary)
                        }
                        ForEach(gifts) { gift in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: PassAccount.display(gift.code))
                                    .font(.system(.subheadline, design: .monospaced)).privacySensitive()
                                if let date = gift.end {
                                    Text(date, format: .dateTime.day().month().year().hour().minute())
                                } else {
                                    Text("À vie")
                                }
                                HStack {
                                    Button("Modifier") { code = gift.code }
                                    Spacer()
                                    Button("Retirer le Pass", role: .destructive) {
                                        action = Action(code: gift.code, days: nil, session: model.account.sessionID)
                                    }
                                }.buttonStyle(.borderless).frame(minHeight: 44)
                            }
                        }
                    }
                }
                .disabled(access.saving)
                .overlay { if access.saving { ProgressView() } }
                .navigationTitle("Offrir un Pass")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
                .confirmationDialog("Confirmer", isPresented: Binding(
                    get: { action != nil }, set: { if !$0 { action = nil } }
                ), titleVisibility: .visible, presenting: action) { item in
                    if item.days == nil {
                        Button("Retirer le Pass", role: .destructive) { submit(item) }
                    } else {
                        Button("Offrir un Pass") { submit(item) }
                    }
                    Button("Annuler", role: .cancel) {}
                } message: { item in
                    Text(verbatim: confirmation(item))
                }
                .alert("Pass Réseau", isPresented: Binding(
                    get: { notice != nil }, set: { if !$0 { notice = nil } }
                )) { Button("OK") {} } message: { Text(notice ?? "") }
            }
        }
        .tint(PassColor.blue.accent)
        .task { await access.refresh() }
    }

    private func confirmation(_ item: Action) -> String {
        var result = PassAccount.display(item.code)
        if let days = item.days {
            let duration = days == 0 ? String(localized: "À vie") : String(localized: "\(days) jours")
            result += " · " + duration
        }
        return result
    }

    private func submit(_ item: Action) {
        Task {
            do {
                try await access.update(code: item.code, days: item.days, session: item.session)
                code = ""
                notice = item.days == nil ? String(localized: "Pass retiré.") : String(localized: "Pass offert.")
            } catch {
                guard model.account.sessionID == item.session else { return }
                notice = AccountService.describe(error)
                await access.refresh()
            }
        }
    }
}
