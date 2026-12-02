import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Statistiques d'utilisation anonymes, pour savoir combien de personnes utilisent l'app et ce qui leur sert : la
// première ouverture, la durée de chaque utilisation, les écrans consultés et les fonctions utilisées. Rattachées à
// un numéro tiré au hasard à l'installation (renouvelé tous les 13 mois), jamais relié au compte : ni position, ni
// recherche. Envoyées par lots au serveur de l'app ; refusables dans les Réglages (tout est alors effacé, sur
// l'iPhone et sur le serveur). Le tableau de bord n'existe que dans la version TestFlight.

/// Un événement : première ouverture, session (avec sa durée), écran consulté, fonction utilisée.
public struct UsageEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case install, session, screen, action
    }

    public let kind: Kind
    public let name: String?
    /// Millisecondes depuis 1970.
    public let at: Int64
    /// Secondes (une session).
    public let duration: Int?

    public init(kind: Kind, name: String? = nil, at: Int64, duration: Int? = nil) {
        self.kind = kind
        self.name = name
        self.at = at
        self.duration = duration
    }
}

/// Ce que l'app envoie au serveur.
public struct UsageBatch: Codable, Sendable, Equatable {
    public let install: String
    public let channel: String
    public let version: String
    public let lang: String
    public let events: [UsageEvent]
}

/// Où l'app garde son numéro d'installation et les événements pas encore envoyés (UserDefaults dans l'app).
public protocol UsageStorage: AnyObject {
    func string(forKey defaultName: String) -> String?
    func double(forKey defaultName: String) -> Double
    func data(forKey defaultName: String) -> Data?
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: UsageStorage {}

/// Les statistiques d'une installation de l'app. À utiliser depuis le fil principal.
@MainActor
public final class UsageStats {
    public struct Configuration: Sendable {
        /// « appstore » (la version publique) ou « testflight » (la version de test).
        public let channel: String
        /// « 1.1 (57) ».
        public let version: String
        /// « fr », « en ».
        public let lang: String

        public init(channel: String, version: String, lang: String) {
            self.channel = channel
            self.version = version
            self.lang = lang
        }
    }

    /// Le numéro d'installation est renouvelé tous les 13 mois (règle de la CNIL pour la mesure d'audience).
    public static let installLifetime: TimeInterval = 395 * 86_400
    public static let maxPending = 300
    static let batchSize = 200

    enum Keys {
        static let enabled = "stats.enabled"
        static let install = "stats.install"
        static let installDate = "stats.installDate"
        static let opened = "stats.opened"
        static let pending = "stats.pending"
    }

    private let configuration: Configuration
    private let storage: UsageStorage
    private let now: () -> Date
    private let send: @Sendable (UsageBatch) async throws -> Void
    private let erase: @Sendable (String) async throws -> Void
    private var sessionStart: Date?
    private var lastScreen: (name: String, at: Date)?
    private var sending = false
    public private(set) var pending: [UsageEvent]

    public init(configuration: Configuration, storage: UsageStorage, now: @escaping () -> Date = Date.init,
                send: @escaping @Sendable (UsageBatch) async throws -> Void,
                erase: @escaping @Sendable (String) async throws -> Void) {
        self.configuration = configuration
        self.storage = storage
        self.now = now
        self.send = send
        self.erase = erase
        pending = storage.data(forKey: Keys.pending).flatMap { try? JSONDecoder().decode([UsageEvent].self, from: $0) } ?? []
    }

    /// Acceptées par défaut (statistiques anonymes) ; refusées dans les Réglages.
    public var isEnabled: Bool { storage.object(forKey: Keys.enabled) as? Bool ?? true }

    /// Le numéro de cette installation (nil avant la première ouverture, ou après un refus).
    public var install: String? { storage.string(forKey: Keys.install) }

    /// Refus : plus rien n'est noté, et tout ce qui vient de cette installation est effacé, ici et sur le serveur.
    public func setEnabled(_ enabled: Bool) {
        storage.set(enabled, forKey: Keys.enabled)
        guard !enabled else { return }
        let install = install
        pending = []
        sessionStart = nil
        lastScreen = nil
        storage.removeObject(forKey: Keys.pending)
        storage.removeObject(forKey: Keys.install)
        storage.removeObject(forKey: Keys.installDate)
        if let install {
            let erase = erase
            Task { try? await erase(install) }
        }
    }

    /// L'app arrive au premier plan : une session commence ; à la toute première ouverture, « install ».
    public func appDidBecomeActive() {
        guard isEnabled else { return }
        let date = now()
        ensureInstall(at: date)
        if sessionStart == nil { sessionStart = date }
    }

    /// L'app passe en arrière-plan : la session se termine (sa durée).
    public func appDidEnterBackground() {
        guard isEnabled, let start = sessionStart else { return }
        sessionStart = nil
        lastScreen = nil
        let seconds = Int(now().timeIntervalSince(start).rounded())
        if seconds >= 1 { record(.session, at: start, duration: min(seconds, 86_400)) }
        save()
    }

    /// Un écran consulté (« carte », « itineraires »…) ; le même écran revu dans les 2 secondes ne compte qu'une fois.
    public func screen(_ name: String) {
        guard isEnabled else { return }
        let date = now()
        if let last = lastScreen, last.name == name, date.timeIntervalSince(last.at) < 2 { return }
        lastScreen = (name, date)
        record(.screen, name: name, at: date)
    }

    /// Une fonction utilisée (« recherche », « guidage_debut »…).
    public func action(_ name: String) {
        guard isEnabled else { return }
        record(.action, name: name, at: now())
    }

    /// Envoie les événements en attente (200 au plus à la fois) ; en cas d'échec, ils restent pour la fois suivante.
    @discardableResult
    public func flush() async -> Bool {
        guard isEnabled, !sending, !pending.isEmpty, let install else { return false }
        sending = true
        defer { sending = false }
        let events = Array(pending.prefix(Self.batchSize))
        let batch = UsageBatch(install: install, channel: configuration.channel, version: configuration.version,
                               lang: configuration.lang, events: events)
        do {
            try await send(batch)
        } catch {
            save()
            return false
        }
        // De nouveaux événements ont pu arriver pendant l'envoi ; un refus entre-temps a déjà tout vidé.
        if pending.starts(with: events) { pending.removeFirst(events.count) }
        save()
        return true
    }

    private func ensureInstall(at date: Date) {
        let created = storage.double(forKey: Keys.installDate)
        if install != nil, created > 0, date.timeIntervalSince1970 - created < Self.installLifetime { return }
        storage.set(UUID().uuidString.lowercased(), forKey: Keys.install)
        storage.set(date.timeIntervalSince1970, forKey: Keys.installDate)
        // Seule la toute première ouverture compte comme une installation (pas le renouvellement du numéro).
        if storage.object(forKey: Keys.opened) == nil {
            storage.set(true, forKey: Keys.opened)
            record(.install, at: date)
        }
        save()
    }

    private func record(_ kind: UsageEvent.Kind, name: String? = nil, at date: Date, duration: Int? = nil) {
        pending.append(UsageEvent(kind: kind, name: name, at: Int64((date.timeIntervalSince1970 * 1000).rounded()), duration: duration))
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
    }

    private func save() {
        if pending.isEmpty {
            storage.removeObject(forKey: Keys.pending)
        } else if let data = try? JSONEncoder().encode(pending) {
            storage.set(data, forKey: Keys.pending)
        }
    }
}

/// Le tableau de bord (version TestFlight) : ce que renvoie le serveur, des nombres seulement.
public struct UsageDashboard: Decodable, Sendable {
    public struct Totals: Decodable, Sendable {
        public let installs: Int
        public let installsToday: Int
        public let installs7: Int
        public let active1: Int
        public let active7: Int
        public let active30: Int
    }

    public struct Sessions: Decodable, Sendable {
        public let count: Int
        public let avgSeconds: Int?
        public let medianSeconds: Int?
        public let perUser: Double?
    }

    public struct Retention: Decodable, Sendable {
        public let cohort: Int
        public let returned: Double?
        public let day1: Double?
        public let day1Cohort: Int
        public let day7: Double?
        public let day7Cohort: Int
    }

    public struct Day: Decodable, Sendable, Identifiable {
        public let day: String
        public let installs: Int
        public let active: Int
        public let sessions: Int
        public let avgSeconds: Int?
        public var id: String { day }
    }

    public struct Count: Decodable, Sendable, Identifiable {
        public let name: String
        public let count: Int
        public let users: Int
        public var id: String { name }
    }

    public struct Split: Decodable, Sendable, Identifiable {
        public let value: String
        public let users: Int
        public var id: String { value }
    }

    public struct Accounts: Decodable, Sendable {
        public struct Day: Decodable, Sendable, Identifiable {
            public let day: String
            public let created: Int
            public var id: String { day }
        }

        public let total: Int
        public let new7: Int
        public let days: [Day]
    }

    public let channel: String
    public let today: String
    public let totals: Totals
    public let sessions7: Sessions
    public let retention: Retention
    public let days: [Day]
    public let screens: [Count]
    public let actions: [Count]
    public let versions: [Split]
    public let languages: [Split]
    public let accounts: Accounts
}

/// Le serveur de l'app, pour les statistiques.
public final class UsageClient: @unchecked Sendable {
    public let baseURL: URL
    private let token: String?
    private let session: URLSession

    public init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token?.isEmpty == true ? nil : token
        self.session = session
    }

    public func send(_ batch: UsageBatch) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/stats"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        request.httpBody = try JSONEncoder().encode(batch)
        try await check(request)
    }

    /// Refus des statistiques : le serveur efface tout ce qui vient de cette installation.
    public func erase(install: String) async throws {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/stats"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "install", value: install)]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "DELETE"
        if let token { request.setValue(token, forHTTPHeaderField: "X-Ligne-Token") }
        try await check(request)
    }

    /// Le tableau de bord, avec la clé d'administration (version TestFlight).
    public func dashboard(adminKey: String, channel: String) async throws -> UsageDashboard {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/admin/stats"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "channel", value: channel)]
        guard let url = components?.url else { throw TransitError.server(tr("Tableau de bord indisponible")) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(adminKey, forHTTPHeaderField: "X-Ligne-Admin")
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TransitError.server(tr("Tableau de bord indisponible"))
        }
        return try JSONDecoder().decode(UsageDashboard.self, from: data)
    }

    private func check(_ request: URLRequest) async throws {
        let (_, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TransitError.server(tr("Statistiques non envoyées"))
        }
    }
}
