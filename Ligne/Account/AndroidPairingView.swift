import SwiftUI

/// La demande vient d'Android. Seul l'iPhone déjà connecté peut accepter le jumelage.
struct AndroidPairingView: View {
    private struct Request: Encodable {
        let code: String
    }

    private struct Match: Decodable {
        let checkCode: String
    }

    private struct Decision: Encodable {
        let code: String
        let checkCode: String
        let allow: Bool
    }

    let account: AccountService
    @State private var code = ""
    @State private var match: Match?
    @State private var busy = false
    @State private var message: String?
    @State private var revoke = false
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            if let match {
                Section {
                    Text(verbatim: match.checkCode)
                        .font(.largeTitle.bold().monospacedDigit())
                        .privacySensitive()
                        .frame(maxWidth: .infinity)
                    Text("Ces six chiffres doivent être identiques sur les deux écrans. Ce téléphone pourra accéder à vos trajets, à vos favoris et à votre compte.")
                    Button("Les chiffres correspondent, autoriser") { decide(match, allow: true) }
                    Button("Refuser", role: .destructive) { decide(match, allow: false) }
                } header: {
                    Text("Comparez les deux écrans")
                }
            } else {
                Section {
                    TextField("Code à 8 chiffres", text: $code)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit())
                        .focused($editing)
                        .privacySensitive()
                        .onChange(of: code) { _, value in
                            code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(8))
                        }
                    Button("Vérifier le code") {
                        perform {
                            match = try await account.send("POST", "v1/pair/match", body: Request(code: code))
                        }
                    }
                    .disabled(code.count != 8)
                } header: {
                    Text("Sur votre Android, ouvrez Profil")
                } footer: {
                    Text("Saisissez le code temporaire affiché par votre propre téléphone. Ne validez jamais un code reçu par message.")
                }
            }
            if busy { ProgressView() }
            if let message { Text(verbatim: message) }
            Section {
                Button("Déconnecter tous les Android", role: .destructive) { revoke = true }
            } footer: {
                Text("Votre iPhone reste connecté. Les données déjà enregistrées sur les appareils ne sont pas effacées à distance.")
            }
        }
        .disabled(busy)
        .navigationTitle("Jumeler un Android")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Déconnecter tous les Android du compte ?", isPresented: $revoke, titleVisibility: .visible) {
            Button("Déconnecter", role: .destructive) {
                perform {
                    _ = try await account.sendRaw("DELETE", "v1/pair")
                    reset()
                    message = String(localized: "Les appareils Android ont été déconnectés.")
                }
            }
        }
    }

    private func decide(_ result: Match, allow: Bool) {
        let decision = Decision(code: code, checkCode: result.checkCode, allow: allow)
        perform {
            _ = try await account.sendRaw("POST", "v1/pair/confirm", body: decision)
            reset()
            message = allow ? String(localized: "Jumelage autorisé. Gardez le profil ouvert sur Android pour terminer.")
                            : String(localized: "Jumelage refusé.")
        }
    }

    private func reset() {
        code = ""
        match = nil
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        editing = false
        message = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await action()
            } catch {
                reset()
                message = AccountService.describe(error)
            }
        }
    }
}
