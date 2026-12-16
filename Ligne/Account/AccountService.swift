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
    /// Les réponses d'une session fermée ne doivent plus modifier le compte de l'iPhone.
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var loadingAlerts = false

    private enum Keys {
        static let token = "session"
        static let user = "account.user"
        static let lastUserID = "account.lastUserID"
        static let appleUser = "account.appleUser"
        static let habits = "account.habits"
        static let lastSync = "account.lastSync"
        static let deviceToken = "account.deviceToken"
    }

    #if OUTILS || DEBUG
    /// Le jeton de session, pour l'envoi des enregistrements de trajets (version de test).
    static var sessionToken: String? { Keychain.read(account: Keys.token) }
    #endif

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
            message = String(localized: "Connexion avec Apple impossible : \(error.localizedDescription)")
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                message = String(localized: "Apple n'a pas renvoyé votre identité : réessayez.")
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
            sessionID = UUID()
            isSyncing = false
            loadingAlerts = false
            Keychain.save(response.token, account: Keys.token)
            UserDefaults.standard.set(credential.user, forKey: Keys.appleUser)
            // Un autre compte que le dernier : tout ce qui est sur l'iPhone lui est envoyé.
            if UserDefaults.standard.string(forKey: Keys.lastUserID) != response.user.id {
                startLedger()
                UserDefaults.standard.set(response.user.id, forKey: Keys.lastUserID)
            }
            setUser(response.user)
            Statistiques.action(response.created ? "compte_cree" : "connexion")
            message = response.created ? String(localized: "Compte créé : vos lieux, favoris et trajets sont maintenant sauvegardés.") : nil
            await sync()
            await enableNotifications()
        } catch {
            message = Self.describe(error)
        }
    }

    func signOut() async {
        let session = sessionID
        if isSignedIn {
            await unregisterDevice()
            guard session == sessionID else { return }
            _ = try? await sendRaw("POST", "v1/auth/logout")
        }
        guard session == sessionID else { return }
        signOutLocally(message: String(localized: "Vous êtes déconnecté. Vos lieux et vos trajets restent sur cet iPhone."))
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
            signOutLocally(message: String(localized: "Compte supprimé : vos données ont été effacées du serveur. Celles de cet iPhone restent."))
        } catch {
            message = Self.describe(error)
        }
    }

    /// Toutes les données du compte, dans un fichier JSON à partager.
    func exportFile() async -> URL? {
        let session = sessionID
        do {
            let data = try await sendRaw("GET", "v1/me/export")
            guard sessionID == session, isSignedIn else { return nil }
            let url = Self.exportURL
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            guard sessionID == session else { return nil }
            message = Self.describe(error)
            return nil
        }
    }

    private static var exportURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mon-reseau-idf-donnees.json")
    }

    /// Au lancement : l'identifiant Apple a-t-il été retiré de l'app (Réglages › Identifiant Apple) ?
    func checkAppleCredential() {
        guard isSignedIn, let appleUser = UserDefaults.standard.string(forKey: Keys.appleUser) else { return }
        let session = sessionID
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: appleUser) { state, _ in
            guard state == .revoked else { return }
            Task { @MainActor [weak self] in
                guard self?.sessionID == session else { return }
                self?.signOutLocally(message: String(localized: "Votre identifiant Apple n'est plus lié à l'app : reconnectez-vous."))
            }
        }
    }

    private func setUser(_ user: User) {
        self.user = user
        Self.store(user, Keys.user)
    }

    private func signOutLocally(message: String?) {
        sessionID = UUID()
        isSyncing = false
        loadingAlerts = false
        alerts = []
        try? FileManager.default.removeItem(at: Self.exportURL)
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
        let session = sessionID
        isSyncing = true
        defer { if session == sessionID { isSyncing = false } }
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
                guard sessionID == session else { return }
                ledger.sent(chunk)
                receive(page.items, bridge: bridge)
                ledger.cursor = page.cursor
                while page.more {
                    page = try await send("GET", "v1/sync?since=\(ledger.cursor)")
                    guard sessionID == session else { return }
                    receive(page.items, bridge: bridge)
                    ledger.cursor = page.cursor
                }
                saveLedger()
            } while !outgoing.isEmpty
            lastSync = Date()
            UserDefaults.standard.set(lastSync, forKey: Keys.lastSync)
            if let fresh: Habits = try? await send("GET", "v1/habits"), sessionID == session {
                habits = fresh
                Self.store(fresh, Keys.habits)
            }
        } catch AccountError.unauthorized {
            guard sessionID == session else { return }
            signOutLocally(message: String(localized: "Session expirée : reconnectez-vous pour retrouver votre profil."))
        } catch {
            guard sessionID == session, !Task.isCancelled else { return }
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

    // MARK: Notifications et alertes

    /// Les dernières alertes du serveur (perturbations, signalements, travaux, grèves).
    private(set) var alerts: [ServerAlert] = []

    /// Après la connexion : autorisation des notifications, puis jeton de l'iPhone pour le serveur.
    func enableNotifications() async {
        guard isSignedIn, await NotificationService.shared.requestAuthorization() else { return }
        UIApplication.shared.registerForRemoteNotifications()
        if let saved = UserDefaults.standard.string(forKey: Keys.deviceToken) { await sendDevice(saved) }
    }

    /// iOS a donné le jeton de notification de l'iPhone.
    func registerDevice(_ token: Data) async {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(hex, forKey: Keys.deviceToken)
        await sendDevice(hex)
    }

    private struct DeviceRequest: Encodable {
        let token: String
        let environment: String
        let enabled: Bool
    }

    private func sendDevice(_ hex: String) async {
        guard isSignedIn else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        _ = try? await sendRaw("POST", "v1/devices", body: DeviceRequest(token: hex, environment: environment, enabled: true))
    }

    private func unregisterDevice() async {
        guard let saved = UserDefaults.standard.string(forKey: Keys.deviceToken) else { return }
        _ = try? await sendRaw("POST", "v1/devices", body: DeviceRequest(token: saved, environment: "production", enabled: false))
    }

    /// Relève les alertes du serveur ; celles qu'aucune notification n'a encore montrées le sont ici
    /// (secours quand les notifications Apple ne sont pas configurées sur le serveur).
    func relayAlerts() async {
        guard isSignedIn, !loadingAlerts else { return }
        let session = sessionID
        loadingAlerts = true
        defer { if session == sessionID { loadingAlerts = false } }
        guard let data = try? await sendRaw("GET", "v1/alerts"), sessionID == session else { return }
        struct Body: Decodable { let alerts: [ServerAlert] }
        guard let list = try? ServerCoding.decoder().decode(Body.self, from: data).alerts else { return }
        alerts = list
        let fresh = list.filter { !$0.delivered && Date().timeIntervalSince($0.createdAt) < 3 * 3600 }
        guard !fresh.isEmpty else { return }
        for alert in fresh {
            guard sessionID == session else { return }
            await NotificationService.shared.notifyNow(id: "alerte-\(alert.id)", title: alert.title, body: alert.body, minimumInterval: 0)
        }
        guard sessionID == session else { return }
        _ = try? await sendRaw("POST", "v1/alerts/seen", body: ["ids": fresh.map(\.id)])
    }

    // MARK: Signalements des voyageurs

    /// Les signalements en cours sur ces lignes (toutes si la liste est vide), lisibles sans compte.
    func reports(for lines: [LineInfo] = []) async -> [CommunityReport] {
        guard isAvailable else { return [] }
        let keys = Set(lines.map(CommunityReport.lineKey)).sorted().joined(separator: ",")
        var path = "v1/reports"
        if !keys.isEmpty, let encoded = keys.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { path += "?lines=\(encoded)" }
        guard let data = try? await sendRaw("GET", path, authenticated: false, optionalAuth: true) else { return [] }
        struct Body: Decodable { let reports: [CommunityReport] }
        return (try? ServerCoding.decoder().decode(Body.self, from: data).reports) ?? []
    }

    private struct ReportRequest: Encodable {
        let line: LineInfo
        let direction: String?
        let stop: String?
        let kind: String
        let minutes: Int?
    }

    private struct ReportBody: Decodable {
        let report: CommunityReport?
    }

    /// Signale un retard, un train supprimé ou un trafic interrompu (compte nécessaire).
    func report(line: LineInfo, direction: String?, stop: String?, kind: CommunityReport.Kind, minutes: Int?) async throws -> CommunityReport? {
        let request = ReportRequest(line: line, direction: direction, stop: stop, kind: kind.rawValue, minutes: kind == .delay ? minutes : nil)
        let data = try await sendRaw("POST", "v1/reports", body: request)
        return try ServerCoding.decoder().decode(ReportBody.self, from: data).report
    }

    /// « Moi aussi » ou « C'est reparti ».
    func vote(_ report: CommunityReport, confirm: Bool) async throws -> CommunityReport? {
        let data = try await sendRaw("POST", "v1/reports/vote", body: ["key": report.key, "vote": confirm ? "confirm" : "deny"])
        return try ServerCoding.decoder().decode(ReportBody.self, from: data).report
    }

    // MARK: Info trafic de toutes les lignes

    /// L'info trafic de toutes les lignes, bus compris (lisible sans compte) ; nil si le serveur ne répond pas.
    func trafficFeed() async -> TrafficFeed? {
        guard isAvailable, let data = try? await sendRaw("GET", "v1/traffic", authenticated: false) else { return nil }
        return try? ServerCoding.decoder().decode(TrafficFeed.self, from: data)
    }

    /// Les perturbations d'une ligne : en cours, à venir, informations.
    func lineTraffic(id: String) async throws -> LineTraffic {
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        let data = try await sendRaw("GET", "v1/traffic/line?\(components.percentEncodedQuery ?? "")", authenticated: false)
        return try ServerCoding.decoder().decode(LineTraffic.self, from: data)
    }

    // MARK: Où monter dans la rame

    func tip(line: LineInfo, stop: String, direction: String, purpose: String) async -> BoardingTip? {
        guard isAvailable else { return nil }
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "line", value: CommunityReport.lineKey(line)),
            URLQueryItem(name: "stop", value: stop),
            URLQueryItem(name: "direction", value: direction),
        ]
        guard let query = components.percentEncodedQuery,
              let data = try? await sendRaw("GET", "v1/tips?\(query)", authenticated: false) else { return nil }
        struct Body: Decodable { let tips: [BoardingTip] }
        let tips = (try? JSONDecoder().decode(Body.self, from: data).tips) ?? []
        return tips.first { $0.purpose == purpose }
    }

    private struct TipRequest: Encodable {
        let line: LineInfo
        let stop: String
        let direction: String
        let purpose: String
        let position: String
    }

    func sendTip(line: LineInfo, stop: String, direction: String, purpose: String, position: BoardingPosition) async {
        guard isSignedIn else { return }
        _ = try? await sendRaw("POST", "v1/tips", body: TipRequest(line: line, stop: stop, direction: direction, purpose: purpose, position: position.rawValue))
    }

    // MARK: Réseau

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let message: String
        }
        let error: Detail
    }

    /// `optionalAuth` : la connexion est jointe si on l'a (lecture publique personnalisée).
    func sendRaw(_ method: String, _ path: String, body: (any Encodable)? = nil, authenticated: Bool = true,
                 optionalAuth: Bool = false) async throws -> Data {
        guard let baseURL, let url = URL(string: "\(baseURL.absoluteString)/\(path)") else { throw AccountError.unavailable }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            guard let token = Keychain.read(account: Keys.token) else { throw AccountError.unauthorized }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else if optionalAuth, isSignedIn, let token = Keychain.read(account: Keys.token) {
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
            // Le serveur s'explique en français : dans une autre langue, le message de l'app.
            let detail = L10n.language == "fr" ? (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error.message : nil
            throw AccountError.server(detail ?? String(localized: "Le serveur a répondu \(status)."))
        }
        return data
    }

    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil, authenticated: Bool = true) async throws -> T {
        let data = try await sendRaw(method, path, body: body, authenticated: authenticated)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case AccountError.server(let text): return text
        case AccountError.unavailable: return String(localized: "Les comptes ne sont pas encore disponibles dans cette version.")
        case AccountError.unauthorized: return String(localized: "Session expirée : reconnectez-vous.")
        case let error as URLError where error.code == .notConnectedToInternet: return String(localized: "Pas de connexion Internet.")
        default: return String(localized: "Le serveur ne répond pas. Réessayez dans un moment.")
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
        "alerts": AlertSettings.enabledKey,
        "departureReminder": AlertSettings.departureKey,
        "weekendWorks": AlertSettings.weekendKey,
        "strikes": AlertSettings.strikesKey,
    ]

    /// La langue de l'app, pour que le serveur écrive les alertes et leurs notifications dans cette langue. Envoyée,
    /// jamais reçue : chaque iPhone garde la sienne.
    static let languageID = "language"

    static func current() -> [String: String] {
        var result: [String: String] = [:]
        result[languageID] = SyncCoding.json(L10n.language)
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

/// Les alertes que le voyageur veut recevoir (réglages synchronisés avec le serveur).
enum AlertSettings {
    static let enabledKey = "alerts.enabled"
    static let departureKey = "alerts.departure"
    static let weekendKey = "alerts.weekend"
    static let strikesKey = "alerts.strikes"
}
