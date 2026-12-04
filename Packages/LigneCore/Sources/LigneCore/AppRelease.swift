import Foundation

/// Les versions de l'app : comparer deux numéros (« 1.10 » est plus récent que « 1.9 »), savoir quand montrer les
/// nouveautés, et lire la version publiée sur l'App Store (API publique « iTunes Lookup » d'Apple, sans clé).
public enum AppRelease {
    /// « 1.2.3 » → [1, 2, 3] ; une partie non numérique vaut 0 (« 1.2 beta » → [1, 2]).
    public static func components(_ version: String) -> [Int] {
        version.trimmingCharacters(in: .whitespaces)
            .split(separator: ".")
            .map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
    }

    /// Vrai si `candidate` est plus récent que `installed` : 1.10 > 1.9, et 1.2 = 1.2.0.
    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let a = components(candidate), b = components(installed)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Les nouveautés se montrent une fois, après une mise à jour vers une version qui en a (`notesVersion`) ; jamais à
    /// la première installation, qui a sa présentation.
    public static func shouldShowWhatsNew(current: String, notesVersion: String, lastSeen: String?, welcomeSeen: Bool) -> Bool {
        guard welcomeSeen else { return false }
        guard components(current) == components(notesVersion) else { return false }
        return lastSeen.map { components($0) != components(notesVersion) } ?? true
    }

    /// La fiche de l'app sur l'App Store, d'après la réponse d'iTunes Lookup.
    public struct StoreListing: Decodable, Equatable, Sendable, Identifiable {
        /// « 1.2 » : la version publiée.
        public let version: String
        /// L'adresse de la fiche (s'ouvre dans l'app App Store).
        public let trackViewUrl: URL?
        /// Les notes de version écrites dans App Store Connect.
        public let releaseNotes: String?
        /// L'iOS minimum demandé par cette version.
        public let minimumOsVersion: String?

        public var id: String { version }

        public init(version: String, trackViewUrl: URL? = nil, releaseNotes: String? = nil, minimumOsVersion: String? = nil) {
            self.version = version
            self.trackViewUrl = trackViewUrl
            self.releaseNotes = releaseNotes
            self.minimumOsVersion = minimumOsVersion
        }
    }

    private struct LookupResponse: Decodable {
        let resultCount: Int?
        let results: [StoreListing]
    }

    /// La version publiée, d'après la réponse d'iTunes Lookup (nil : app introuvable, réponse illisible).
    public static func listing(from data: Data) -> StoreListing? {
        guard let response = try? JSONDecoder().decode(LookupResponse.self, from: data),
              let listing = response.results.first,
              !components(listing.version).isEmpty else { return nil }
        return listing
    }

    /// L'adresse d'iTunes Lookup pour cette app, en France (là où l'app est publiée en premier).
    public static func lookupURL(bundleID: String, country: String = "fr") -> URL? {
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        parts?.queryItems = [URLQueryItem(name: "bundleId", value: bundleID), URLQueryItem(name: "country", value: country)]
        return parts?.url
    }

    /// Faut-il proposer la mise à jour ? La version publiée est plus récente que celle installée, l'iPhone peut
    /// l'installer, et le voyageur ne l'a pas reportée (« Plus tard ») pour cette même version il y a moins d'un jour.
    public static func shouldOfferUpdate(listing: StoreListing, installed: String, systemVersion: String,
                                         snoozedVersion: String?, snoozedUntil: Date?, now: Date) -> Bool {
        guard isNewer(listing.version, than: installed) else { return false }
        if let minimum = listing.minimumOsVersion, isNewer(minimum, than: systemVersion) { return false }
        if let snoozedVersion, components(snoozedVersion) == components(listing.version),
           let snoozedUntil, now < snoozedUntil { return false }
        return true
    }
}
