import Foundation
import MapboxMaps

/// La carte en relief (Mapbox) : son jeton public, posé dans l'Info.plist par la configuration (`LIGNE_MAPBOX_TOKEN`).
/// Sans jeton (version de développement), l'onglet Carte garde la carte d'Apple Plans.
enum MapboxConfig {
    static let token: String = {
        let value = (Bundle.main.object(forInfoDictionaryKey: "MBXAccessToken") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("pk.") ? value : ""
    }()

    static var isAvailable: Bool { !token.isEmpty }

    private static var prepared = false

    /// Avant la première carte : le jeton, et aucune mesure d'usage envoyée à Mapbox (rien n'est demandé à
    /// l'utilisateur, rien ne sort de l'iPhone hors des tuiles de la carte).
    @MainActor
    static func prepare() {
        guard isAvailable, !prepared else { return }
        prepared = true
        UserDefaults.standard.set(false, forKey: "MGLMapboxMetricsEnabled")
        MapboxOptions.accessToken = token
    }
}
