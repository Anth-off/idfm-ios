import XCTest
@testable import LigneCore

final class AppReleaseTests: XCTestCase {
    func testVersionsCompareNumberByNumber() {
        XCTAssertTrue(AppRelease.isNewer("1.2", than: "1.1"))
        XCTAssertTrue(AppRelease.isNewer("1.10", than: "1.9"), "pas un ordre alphabétique")
        XCTAssertTrue(AppRelease.isNewer("2.0", than: "1.12.3"))
        XCTAssertTrue(AppRelease.isNewer("1.2.1", than: "1.2"))
        XCTAssertFalse(AppRelease.isNewer("1.2", than: "1.2.0"), "1.2 et 1.2.0 sont la même version")
        XCTAssertFalse(AppRelease.isNewer("1.1", than: "1.2"))
        XCTAssertFalse(AppRelease.isNewer("1.2", than: "1.2"))
        XCTAssertEqual(AppRelease.components("1.2 beta"), [1, 2])
    }

    func testWhatsNewOnlyOnceAfterAnUpdate() {
        // Mise à jour vers 1.2, jamais vues : montrées.
        XCTAssertTrue(AppRelease.shouldShowWhatsNew(current: "1.2", notesVersion: "1.2", lastSeen: nil, welcomeSeen: true))
        XCTAssertTrue(AppRelease.shouldShowWhatsNew(current: "1.2", notesVersion: "1.2", lastSeen: "1.1", welcomeSeen: true))
        // Déjà vues, ou première installation (la présentation passe avant) : non.
        XCTAssertFalse(AppRelease.shouldShowWhatsNew(current: "1.2", notesVersion: "1.2", lastSeen: "1.2", welcomeSeen: true))
        XCTAssertFalse(AppRelease.shouldShowWhatsNew(current: "1.2", notesVersion: "1.2", lastSeen: nil, welcomeSeen: false))
        // Une version sans nouveautés écrites : rien.
        XCTAssertFalse(AppRelease.shouldShowWhatsNew(current: "1.3", notesVersion: "1.2", lastSeen: "1.2", welcomeSeen: true))
    }

    func testReadsTheAppStoreListing() throws {
        let json = """
        {"resultCount":1,"results":[{"trackId":6840288924,"version":"1.3","trackViewUrl":"https://apps.apple.com/fr/app/mon-reseau-idf/id6840288924",
         "releaseNotes":"Améliorations et corrections.","minimumOsVersion":"17.0","bundleId":"com.anthoff.ligne"}]}
        """
        let listing = try XCTUnwrap(AppRelease.listing(from: Data(json.utf8)))
        XCTAssertEqual(listing.version, "1.3")
        XCTAssertEqual(listing.trackViewUrl?.host, "apps.apple.com")
        XCTAssertEqual(listing.releaseNotes, "Améliorations et corrections.")
        XCTAssertEqual(listing.minimumOsVersion, "17.0")
        XCTAssertNil(AppRelease.listing(from: Data(#"{"resultCount":0,"results":[]}"#.utf8)), "app pas encore publiée")
        XCTAssertNil(AppRelease.listing(from: Data("pas du JSON".utf8)))
        XCTAssertEqual(AppRelease.lookupURL(bundleID: "com.anthoff.ligne")?.absoluteString,
                       "https://itunes.apple.com/lookup?bundleId=com.anthoff.ligne&country=fr")
    }

    func testOffersTheUpdateWhenTheStoreIsAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = AppRelease.StoreListing(version: "1.3", minimumOsVersion: "17.0")
        func offer(installed: String = "1.2", system: String = "18.2", snoozed: String? = nil, until: Date? = nil) -> Bool {
            AppRelease.shouldOfferUpdate(listing: store, installed: installed, systemVersion: system,
                                         snoozedVersion: snoozed, snoozedUntil: until, now: now)
        }
        XCTAssertTrue(offer())
        XCTAssertFalse(offer(installed: "1.3"), "déjà à jour")
        XCTAssertFalse(offer(installed: "1.4"), "version de test plus récente que l'App Store")
        XCTAssertFalse(offer(system: "16.7"), "iOS trop ancien pour cette version")
        XCTAssertFalse(offer(snoozed: "1.3", until: now.addingTimeInterval(3600)), "« Plus tard » : pas avant demain")
        XCTAssertTrue(offer(snoozed: "1.3", until: now.addingTimeInterval(-1)), "le lendemain : de nouveau")
        XCTAssertTrue(offer(snoozed: "1.2.9", until: now.addingTimeInterval(3600)), "une nouvelle version se propose aussitôt")
    }
}
