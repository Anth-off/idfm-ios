import Foundation
import LigneCore
import Observation
import UIKit

/// « Une nouvelle version est disponible » : la version App Store regarde, à l'ouverture et au retour dans l'app
/// (au plus toutes les 6 heures), quelle version Apple publie. Plus récente que celle installée : la fenêtre de mise à
/// jour s'affiche ; « Plus tard » la repousse d'un jour, une version plus récente encore se propose aussitôt.
/// La version TestFlight (outils de debug) ne demande rien : ses mises à jour passent par TestFlight.
@MainActor
@Observable
final class AppUpdate {
    /// La version publiée à proposer (nil : à jour, ou reportée).
    private(set) var available: AppRelease.StoreListing?

    @ObservationIgnored private var checking = false
    private static let checkedAtKey = "update.checkedAt"
    private static let snoozedVersionKey = "update.snoozedVersion"
    private static let snoozedUntilKey = "update.snoozedUntil"
    /// La dernière version publiée lue sur l'App Store (gardée pour la proposer sans réseau au lancement suivant).
    private static let lastListingKey = "update.lastListing"

    /// La fiche de l'app, si iTunes Lookup ne répond pas.
    static let fallbackStoreURL = URL(string: "https://apps.apple.com/app/id6840288924")!

    nonisolated static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// La vérification ne se fait que dans la version publiée sur l'App Store.
    nonisolated static var isEnabled: Bool {
        #if OUTILS || DEBUG
        return false
        #else
        return !ScreenshotMode.isActive
        #endif
    }

    init() {
        if Self.isEnabled, let data = UserDefaults.standard.data(forKey: Self.lastListingKey), let listing = AppRelease.listing(from: data) {
            evaluate(listing)
        }
    }

    /// Demande à l'App Store la version publiée (au plus toutes les 6 heures, sauf `force`).
    func check(force: Bool = false) async {
        guard Self.isEnabled, !checking else { return }
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: Self.checkedAtKey) as? Date
        if !force, let last, Date().timeIntervalSince(last) < 6 * 3600 { return }
        guard let bundleID = Bundle.main.bundleIdentifier, let url = AppRelease.lookupURL(bundleID: bundleID) else { return }
        checking = true
        defer { checking = false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let result = try? await URLSession.shared.data(for: request) else { return }
        let (data, response) = result
        guard (response as? HTTPURLResponse)?.statusCode == 200, let listing = AppRelease.listing(from: data) else { return }
        defaults.set(Date(), forKey: Self.checkedAtKey)
        defaults.set(data, forKey: Self.lastListingKey)
        evaluate(listing)
    }

    private func evaluate(_ listing: AppRelease.StoreListing) {
        let defaults = UserDefaults.standard
        let offer = AppRelease.shouldOfferUpdate(
            listing: listing,
            installed: Self.installedVersion,
            systemVersion: UIDevice.current.systemVersion,
            snoozedVersion: defaults.string(forKey: Self.snoozedVersionKey),
            snoozedUntil: defaults.object(forKey: Self.snoozedUntilKey) as? Date,
            now: Date()
        )
        available = offer ? listing : nil
    }

    /// « Plus tard » : plus rien pour cette version jusqu'à demain.
    func snooze() {
        guard let listing = available else { return }
        UserDefaults.standard.set(listing.version, forKey: Self.snoozedVersionKey)
        UserDefaults.standard.set(Date().addingTimeInterval(24 * 3600), forKey: Self.snoozedUntilKey)
        Statistiques.action("maj_plus_tard")
        available = nil
    }

    /// « Mettre à jour » : la fiche de l'app dans l'App Store. La fenêtre reviendra si l'app n'est pas mise à jour.
    func openStore() {
        let url = available?.trackViewUrl ?? Self.fallbackStoreURL
        Statistiques.action("maj_app_store")
        UIApplication.shared.open(url)
        available = nil
    }
}
