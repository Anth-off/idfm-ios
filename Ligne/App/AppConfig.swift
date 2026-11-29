import Foundation

/// Réglages lus dans Info.plist, eux-mêmes remplis par Config/*.xcconfig au moment du build.
struct AppConfig {
    enum Source {
        /// Relais Cloudflare : la clé PRIM reste sur le serveur (recommandé pour une app publique).
        case proxy(URL, token: String?)
        /// Clé PRIM intégrée à l'app : simple, réservé à un usage personnel (TestFlight interne).
        case direct(key: String)
        /// Trajet enregistré, sans réseau.
        case demo
    }

    let proxyURL: URL?
    let proxyToken: String?
    let primKey: String?
    /// Serveur des comptes (sans « https:// ») ; nil tant qu'il n'est pas configuré.
    var accountHost: String? = nil

    var source: Source {
        if let proxyURL { return .proxy(proxyURL, token: proxyToken) }
        if let primKey { return .direct(key: primKey) }
        return .demo
    }

    var hasLiveData: Bool { proxyURL != nil || primKey != nil }

    static func load(bundle: Bundle = .main) -> AppConfig {
        let host = clean(bundle.object(forInfoDictionaryKey: "LigneProxyHost") as? String)
        let token = clean(bundle.object(forInfoDictionaryKey: "LigneProxyToken") as? String)
        let key = clean(bundle.object(forInfoDictionaryKey: "LignePrimKey") as? String)
        let url = host.flatMap { URL(string: "https://\($0)") }
        let accountHost = clean(bundle.object(forInfoDictionaryKey: "LigneAccountHost") as? String)
        return AppConfig(proxyURL: url, proxyToken: token, primKey: key, accountHost: accountHost)
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }
}
