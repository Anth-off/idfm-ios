import AuthenticationServices
import LigneCore
import SwiftUI

/// Ce qu'on signale : la ligne, son sens et l'endroit (connus depuis le guidage ou choisis dans Trafic).
struct ReportTarget: Identifiable {
    let id = UUID()
    let line: LineInfo
    var direction: String?
    var stop: String?
}

/// Signaler un retard, un train supprimé ou un trafic interrompu : les voyageurs de la ligne sont prévenus
/// tout de suite, avant l'annonce officielle.
struct ReportSheet: View {
    let target: ReportTarget
    var onSent: (CommunityReport?) -> Void = { _ in }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: CommunityReport.Kind = .delay
    @State private var minutes = 10
    @State private var sending = false
    @State private var error: String?
    @State private var sent = false

    private var account: AccountService { model.account }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    kindPicker
                    if kind == .delay {
                        delayPicker
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    Text("Les voyageurs qui prennent cette ligne sont prévenus tout de suite, avant l'annonce officielle. Le signalement s'efface tout seul au bout de 30 à 60 minutes, ou quand d'autres voyageurs disent que c'est reparti.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.warning)
                    }
                    action
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Signaler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
            .animation(.snappy, value: kind)
            .haptic(.success, trigger: sent) { _, sent in sent }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            LineBadge(line: target.line, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.line.displayName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                if !placeText.isEmpty {
                    Text(placeText)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private var placeText: String {
        [target.direction.flatMap { $0.isEmpty ? nil : String(localized: "vers \(LigneFormat.shortName($0))") },
         target.stop.map { String(localized: "à \(LigneFormat.shortName($0))") }].compactMap { $0 }.joined(separator: " · ")
    }

    private var kindPicker: some View {
        HStack(spacing: 10) {
            ForEach(CommunityReport.Kind.allCases) { option in
                Button {
                    kind = option
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 22, weight: .semibold))
                        Text(option.title)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 86)
                    .foregroundStyle(kind == option ? Theme.background : Theme.text)
                    .background(kind == option ? Theme.warning : Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .accessibilityAddTraits(kind == option ? .isSelected : [])
            }
        }
    }

    private var delayPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Retard estimé").eyebrowStyle()
            HStack(spacing: 8) {
                ForEach([5, 10, 15, 30], id: \.self) { value in
                    Button(value == 30 ? String(localized: "30 min et +") : String(localized: "\(value) min")) { minutes = value }
                        .buttonStyle(ChipButtonStyle(isOn: minutes == value))
                }
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        if !account.isAvailable {
            Text("Les signalements arrivent avec les comptes : cette version n'est pas encore reliée au serveur.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        } else if account.isSignedIn {
            Button {
                Task { await send() }
            } label: {
                // L'avion en papier se change en coche une fois le signalement envoyé.
                HStack(spacing: 8) {
                    if sending {
                        ProgressView().tint(Theme.background)
                    } else {
                        Image(systemName: sent ? "checkmark" : "paperplane")
                            .font(.system(size: 15, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Text(sent ? String(localized: "Merci, c'est signalé") : String(localized: "Signaler"))
                        .contentTransition(.opacity)
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: sent)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(sending || sent)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pour éviter les faux signalements, il faut un compte : un geste avec Apple suffit.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                SignInWithAppleButton(.signIn) { request in
                    account.prepare(request)
                } onCompletion: { result in
                    Task { await account.complete(result) }
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func send() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            let report = try await account.report(line: target.line, direction: target.direction, stop: target.stop, kind: kind, minutes: minutes)
            Statistiques.action("signalement")
            sent = true
            onSent(report)
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        } catch {
            self.error = AccountService.describe(error)
        }
    }
}
