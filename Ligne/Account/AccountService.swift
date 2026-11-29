import AuthenticationServices
import CryptoKit
import Foundation
import LigneCore
import Observation
import Security
import UIKit

/// Ce que la synchronisation lit et écrit dans l'app : le contenu actuel d'un élément, l'application d'un
/// élément venu du serveur, tout ce qui existe sur l'iPhone (premier envoi) et les réglages choisis.
@MainActor
struct SyncBridge {
    var data: @MainActor (SyncKind, String) -> String?
    var apply: @MainActor (SyncItem) -> Void
    var allKeys: @MainActor () -> [(SyncKind, String)]
    var settings: @MainActor () -> [String: String]
}

/// Le compte (« Se connecter avec Apple ») et la synchronisation du profil avec le serveur :
/// lieux, favoris, réglages, trajets et validations, et les habitudes qu'en tire le serveur.
/// Sans compte, rien ne change : tout reste sur l'iPhone.
@Observable
@MainActor
final class AccountService {
    struct User: Codable, Equatable {
        let id: String
        var name: String?
        var email: String?
        var createdAt: String?
    }

    enum AccountError: Error {
        case unavailable
        case unauthorized
        case server(String)
    }

    /// Adresse du serveur (nil : comptes pas encore disponibles dans cette version).
    let baseURL: URL?
    private(set) var user: User?
    private(set) var habits: Habits?
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    /// Connexion ou suppression en cours.
    private(set) var isWorking = false
    /// Dernier message à montrer (erreur, confirmation).
    var message: String?

    @ObservationIgnored var bridge: SyncBridge?
    /// Vrai pendant qu'on applique des éléments venus du serveur : ce ne sont pas des modifications locales.
    @ObservationIgnored private(set) var isApplyingRemote = false
    @ObservationIgnored private var ledger: SyncLedger
    @ObservationIgnored private var pendingNonce: String?
    @ObservationIgnored private var scheduled: Task<Void, Never>?

    private enum Keys {
        static let token = "session"
        static let user = "account.user"
        static let lastUserID = "account.lastUserID"
        static let appleUser = "account.appleUser"
        static let habits = "account.habits"
        static let lastSync = "account.lastSync"
    }

    private static var ledgerURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("synchronisation.json")
    }

    init(host: String?) {
        baseURL = host.flatMap { URL(string: "https://\($0)") }
        ledger = (try? Data(contentsOf: Self.ledgerURL)).flatMap { try? JSONDecoder().decode(SyncLedger.self, from: $0) } ?? SyncLedger()
        if Keychain.read(account: Keys.token) != nil {
            user = Self.load(User.self, Keys.user)
            habits = Self.load(Habits.self, Keys.habits)
            lastSync = UserDefaults.standard.object(forKey: Keys.lastSync) as? Date
        }
    }

    var isAvailable: Bool { baseURL != nil }
    var isSignedIn: Bool { user != nil }
    var privacyURL: URL? { baseURL?.appendingPathComponent("confidentialite") }

    // MARK: Connexion

    /// Prépare la demande à Apple : un nonce aléatoire, dont le jeton d'identité portera l'empreinte.
    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonce()
        pendingNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)
    }

    func complete(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .failure(let error):
            if let error = error as? ASAuthorizationError, error.code == .canceled { return }
            message = "Connexion avec Apple impossible : \(error.localizedDescription)"
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                message = "Apple n'a pas renvoyé votre identité : réessayez."
                return
            }
            await signIn(identityToken: identityToken, credential: credential)
        }
    }

    private struct AuthRequest: Encodable {
        struct Name: Encodable {
            let givenName: String?
            let familyName: String?
        }
        let identityToken: String
        let nonce: String?
        let authorizationCode: String?
        let name: Name
        let device: String
    }

    private struct AuthResponse: Decodable {
        let token: String
        let user: User
        let created: Bool
    }

    private func signIn(identityToken: String, credential: ASAuthorizationAppleIDCredential) async {
        isWorking = true
        defer { isWorking = false }
        let body = AuthRequest(
            identityToken: identityToken,
            nonce: pendingNonce,
            authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) },
            name: .init(givenName: credential.fullName?.givenName, familyName: credential.fullName?.familyName),
            device: UIDevice.current.model
        )
        do {
            let response: AuthResponse = try await send("POST", "v1/auth/apple", body: body, authenticated: false)
            Keychain.save(response.token, account: Keys.token)
            UserDefaults.standard.set(credential.user, forKey: Keys.appleUser)
            // Un autre compte que le dernier : tout ce qui est sur l'iPhone lui est envoyé.
            if UserDefaults.standard.string(forKey: Keys.lastUserID) != response.user.id {
                startLedger()
                UserDefaults.standard.set(response.user.id, forKey: Keys.lastUserID)
            }
            setUser(response.user)
            message = response.created ? "Compte créé : vos lieux, favoris et trajets sont maintenant sauvegardés." : nil
            await sync()
        } catch {
            message = Self.describe(error)
        }
    }

    func signOut() async {
        if isSignedIn { _ = try? await sendRaw("POST", "v1/auth/logout") }
        signOutLocally(message: "Vous êtes déconnecté. Vos lieux et vos trajets restent sur cet iPhone.")
    }

    /// Supprime le compte et toutes ses données sur le serveur (ce qui est sur l'iPhone reste).
    func deleteAccount() async {
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await sendRaw("DELETE", "v1/me")
            UserDefaults.standard.removeObject(forKey: Keys.lastUserID)
            ledger = SyncLedger()
            saveLedger()
            signOutLocally(message: "Compte supprimé : vos données ont été effacées du serveur. Celles de cet iPhone restent.")
        } catch {
            message = Self.describe(error)
        }
    }

    /// Toutes les données du compte, dans un fichier JSON à partager.
    func exportFile() async -> URL? {
        do {
            let data = try await sendRaw("GET", "v1/me/export")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mon-reseau-idf-donnees.json")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            message = Self.describe(error)
            return nil
        }
    }

    /// Au lancement : l'identifiant Apple a-t-il été retiré de l'app (Réglages › Identifiant Apple) ?
    func checkAppleCredential() {
        guard isSignedIn, let appleUser = UserDefaults.standard.string(forKey: Keys.appleUser) else { return }
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: appleUser) { state, _ in
            guard state == .revoked else { return }
            Task { @MainActor [weak self] in
                self?.signOutLocally(message: "Votre identifiant Apple n'est plus lié à l'app : reconnectez-vous.")
            }
        }
    }

    private func setUser(_ user: User) {
        self.user = user
        Self.store(user, Keys.user)
    }

    private func signOutLocally(message: String?) {
        scheduled?.cancel()
        Keychain.delete(account: Keys.token)
        user = nil
        habits = nil
        lastSync = nil
        for key in [Keys.user, Keys.habits, Keys.lastSync, Keys.appleUser] { UserDefaults.standard.removeObject(forKey: key) }
        self.message = message
    }

    // MARK: Synchronisation

    /// Une modification faite sur l'iPhone : notée, puis envoyée quelques secondes plus tard (groupée).
    func noteChange(_ kind: SyncKind, _ id: String) {
        guard !isApplyingRemote else { return }
        ledger.touch(kind, id, at: SyncCoding.milliseconds())
        saveLedger()
        guard isSignedIn else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    private struct SyncRequest: Encodable {
        let since: Int
        let items: [SyncItem]
    }

    private struct SyncResponse: Decodable {
        let items: [SyncItem]
        let cursor: Int
        let more: Bool
    }

    /// Envoie les modifications de l'iPhone et reçoit celles des autres appareils (la plus récente gagne).
    func sync() async {
        guard isSignedIn, !isSyncing, let bridge else { return }
        isSyncing = true
        defer { isSyncing = false }
        let now = SyncCoding.milliseconds()
        for (id, json) in bridge.settings() { ledger.observe(.setting, id, json: json, at: now) }
        var outgoing = ledger.pending.sorted().compactMap { key -> SyncItem? in
            guard let parts = SyncLedger.split(key) else { return nil }
            return ledger.outgoing(key, data: bridge.data(parts.kind, parts.id), now: now)
        }
        do {
            repeat {
                let chunk = Array(outgoing.prefix(500))
                outgoing.removeFirst(chunk.count)
                var page: SyncResponse = try await send("POST", "v1/sync", body: SyncRequest(since: ledger.cursor, items: chunk))
                ledger.sent(chunk)
                receive(page.items, bridge: bridge)
                ledger.cursor = page.cursor
                while page.more {
                    page = try await send("GET", "v1/sync?since=\(ledger.cursor)")
                    receive(page.items, bridge: bridge)
                    ledger.cursor = page.cursor
                }
                saveLedger()
            } while !outgoing.isEmpty
            lastSync = Date()
            UserDefaults.standard.set(lastSync, forKey: Keys.lastSync)
            if let fresh: Habits = try? await send("GET", "v1/habits") {
                habits = fresh
                Self.store(fresh, Keys.habits)
            }
        } catch AccountError.unauthorized {
            signOutLocally(message: "Session expirée : reconnectez-vous pour retrouver votre profil.")
        } catch {
            message = Self.describe(error)
        }
    }

    private func receive(_ items: [SyncItem], bridge: SyncBridge) {
        isApplyingRemote = true
        defer { isApplyingRemote = false }
        for item in items where ledger.accepts(item) {
            bridge.apply(item)
            ledger.applied(item)
        }
    }

    /// Premier envoi vers un compte : tout ce qui existe sur l'iPhone est à envoyer.
    private func startLedger() {
        ledger = SyncLedger()
        let now = SyncCoding.milliseconds()
        for (kind, id) in bridge?.allKeys() ?? [] { ledger.touch(kind, id, at: now) }
        for (id, json) in bridge?.settings() ?? [:] { ledger.observe(.setting, id, json: json, at: now) }
        saveLedger()
    }

    private func saveLedger() {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: Self.ledgerURL, options: .atomic)
    }

    // MARK: Réseau

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let message: String
        }
        let error: Detail
    }

    private func sendRaw(_ method: String, _ path: String, body: (any Encodable)? = nil, authenticated: Bool = true) async throws -> Data {
        guard let baseURL, let url = URL(string: "\(baseURL.absoluteString)/\(path)") else { throw AccountError.unavailable }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            guard let token = Keychain.read(account: Keys.token) else { throw AccountError.unauthorized }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && authenticated { throw AccountError.unauthorized }
        guard (200..<300).contains(status) else {
            let detail = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw AccountError.server(detail?.error.message ?? "Le serveur a répondu \(status).")
        }
        return data
    }

    private func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil, authenticated: Bool = true) async throws -> T {
        let data = try await sendRaw(method, path, body: body, authenticated: authenticated)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case AccountError.server(let text): return text
        case AccountError.unavailable: return "Les comptes ne sont pas encore disponibles dans cette version."
        case AccountError.unauthorized: return "Session expirée : reconnectez-vous."
        case let error as URLError where error.code == .notConnectedToInternet: return "Pas de connexion Internet."
        default: return "Le serveur ne répond pas. Réessayez dans un moment."
        }
    }

    // MARK: Outils

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func store<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

/// Les réglages suivis d'un appareil à l'autre : seulement ceux que l'utilisateur a choisis.
enum SettingsSync {
    private static let keys: [String: String] = [
        "pass": "history.pass",
        "reduced": "history.reduced",
        "senderName": GuidanceSession.senderKey,
    ]

    static func current() -> [String: String] {
        var result: [String: String] = [:]
        for (id, key) in keys {
            guard let value = UserDefaults.standard.object(forKey: key) else { continue }
            if let text = value as? String {
                result[id] = SyncCoding.json(text)
            } else if let flag = value as? Bool {
                result[id] = flag ? "true" : "false"
            }
        }
        return result
    }

    static func apply(id: String, json: String?) {
        guard let key = keys[id] else { return }
        guard let json else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        if json == "true" || json == "false" {
            UserDefaults.standard.set(json == "true", forKey: key)
        } else if let text = SyncCoding.decode(String.self, from: json) {
            UserDefaults.standard.set(text, forKey: key)
        }
    }
}
