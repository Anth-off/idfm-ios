import Foundation

/// Réglages lus dans Info.plist, eux-mêmes remplis par Config/*.xcconfig au moment du build.
struct AppConfig {
    let proxyURL: URL?
    let proxyToken: String?

    var hasProxy: Bool { proxyURL != nil }

    static func load(bundle: Bundle = .main) -> AppConfig {
        let host = clean(bundle.object(forInfoDictionaryKey: "LigneProxyHost") as? String)
        let token = clean(bundle.object(forInfoDictionaryKey: "LigneProxyToken") as? String)
        let url = host.flatMap { URL(string: "https://\($0)") }
        return AppConfig(proxyURL: url, proxyToken: token)
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }
}
