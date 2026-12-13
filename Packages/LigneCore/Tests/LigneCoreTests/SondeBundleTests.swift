import Foundation
import ObjectiveC
import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Sonde provisoire (CI macOS) : String(localized:), NSLocalizedString et Text de SwiftUI demandent-ils leurs textes à
/// Bundle.localizedString(forKey:value:table:) ? Rien n'est vérifié ici : le résultat est écrit dans le journal.
final class SondeBundleTests: XCTestCase {
    final class Spy: Bundle, @unchecked Sendable {
        nonisolated(unsafe) static var seen: [String] = []
        override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
            Self.seen.append(key)
            return "FUN(" + key + ")"
        }
    }

    private func makeBundle() throws -> Bundle {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sonde-\(UUID().uuidString).bundle")
        let lproj = dir.appendingPathComponent("fr.lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        try "\"Bonjour %@\" = \"Bonjour %@\";\n\"Salut\" = \"Salut\";\n"
            .write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        let bundle = try XCTUnwrap(Bundle(path: dir.path))
        object_setClass(bundle, Spy.self)
        return bundle
    }

    func testSondeStringLocalized() throws {
        let bundle = try makeBundle()
        Spy.seen = []
        let name = "Léa"
        let interpolated = String(localized: "Bonjour \(name)", bundle: bundle)
        let simple = String(localized: "Salut", bundle: bundle)
        let ns = NSLocalizedString("Salut", bundle: bundle, comment: "")
        print("SONDE-BUNDLE String(localized:) interpolé → \(interpolated) | simple → \(simple) | NSLocalizedString → \(ns) | appels \(Spy.seen)")
    }

    #if canImport(SwiftUI)
    @MainActor func testSondeSwiftUIText() throws {
        let bundle = try makeBundle()
        Spy.seen = []
        let name = "Léa"
        let renderer = ImageRenderer(content: VStack {
            Text("Salut", bundle: bundle)
            Text("Bonjour \(name)", bundle: bundle)
        })
        let image = renderer.cgImage
        print("SONDE-BUNDLE Text SwiftUI → image \(image != nil) | appels \(Spy.seen)")
    }
    #endif
}
