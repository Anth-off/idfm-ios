import XCTest
@testable import LigneCore

/// Les demandes de tracés reçues par le faux serveur, lot par lot ; `fail` : le serveur répond en erreur.
private actor TrackCalls {
    var batches: [[String]] = []
    var fail = false

    func record(_ keys: [String]) throws {
        batches.append(keys)
        if fail { throw TransitError.network }
    }

    func failing(_ value: Bool) { fail = value }
}

/// La voie réelle des sections ferrées (serveur de l'app) à la place des lignes droites de PRIM : RER C,
/// Bibliothèque François Mitterrand → Juvisy → Brétigny, où la voie longe la Seine par Choisy-le-Roi.
final class RailTrackTests: XCTestCase {
    let base = Date(timeIntervalSince1970: 1_765_000_000)
    let bfm = Coordinate(latitude: 48.82888, longitude: 2.37776)
    let juvisy = Coordinate(latitude: 48.68971, longitude: 2.38334)
    let bretigny = Coordinate(latitude: 48.60665, longitude: 2.30196)

    /// La voie, simplifiée : par Vitry, Choisy-le-Roi et Athis-Mons, puis vers Brétigny.
    var seine: [Coordinate] {
        [bfm,
         Coordinate(latitude: 48.8050, longitude: 2.3960),
         Coordinate(latitude: 48.7647, longitude: 2.4093),
         Coordinate(latitude: 48.7200, longitude: 2.4050),
         juvisy,
         Coordinate(latitude: 48.6500, longitude: 2.3450),
         bretigny]
    }

    func line(_ mode: TransitMode, id: String? = "line:IDFM:C01727") -> LineInfo {
        LineInfo(id: id, code: "C", mode: mode, modeName: "RER", colorHex: "FFCE00", textColorHex: "000000", direction: "Saint-Martin d'Étampes")
    }

    func leg(_ mode: TransitMode = .rer, id: String? = "line:IDFM:C01727") -> Leg {
        let stops = [
            StopTime(id: "bfm", name: "Bibliothèque François Mitterrand", coordinate: bfm, arrival: base, departure: base),
            StopTime(id: "juvisy", name: "Juvisy", coordinate: juvisy, arrival: base + 600, departure: base + 630),
            StopTime(id: "bretigny", name: "Brétigny", coordinate: bretigny, arrival: base + 1200, departure: base + 1200),
        ]
        return Leg(id: "rer-c", kind: .transit, departure: base, arrival: base + 1200, from: nil, to: nil,
                   line: line(mode, id: id), stops: stops, path: [bfm, juvisy, bretigny])
    }

    func journey(_ legs: [Leg]) -> Journey {
        Journey(id: "j", departure: base, arrival: base + 1200, transfers: 0, walkingDuration: 0, fareCents: nil, status: nil, legs: legs)
    }

    func testSectionsOnlyForRailLinesKnownToIDFM() throws {
        let section = try XCTUnwrap(RailTrack.section(for: leg()))
        XCTAssertEqual(section.line, "C01727")
        XCTAssertEqual(section.stops, [[48.82888, 2.37776], [48.68971, 2.38334], [48.60665, 2.30196]])
        XCTAssertEqual(section.key, "C01727|48.82888,2.37776;48.68971,2.38334;48.60665,2.30196")
        XCTAssertNotNil(RailTrack.section(for: leg(.metro)))
        XCTAssertNotNil(RailTrack.section(for: leg(.tram)))
        XCTAssertNil(RailTrack.section(for: leg(.bus)), "PRIM suit déjà la route des bus")
        XCTAssertNil(RailTrack.section(for: leg(id: nil)), "sans identifiant de ligne d'IDFM")
        var walk = leg()
        walk.kind = .walk
        XCTAssertNil(RailTrack.section(for: walk))
    }

    func testDecodesTheServersCompactTrack() {
        // Comme le serveur (encodeTrack) : le premier point en cent-millièmes de degré, puis les écarts.
        let points = RailTrack.decode([237776, 4882888, 1000, -2000, -500, 300])
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points[0].latitude, 48.82888, accuracy: 1e-9)
        XCTAssertEqual(points[0].longitude, 2.37776, accuracy: 1e-9)
        XCTAssertEqual(points[1].latitude, 48.80888, accuracy: 1e-9)
        XCTAssertEqual(points[1].longitude, 2.38776, accuracy: 1e-9)
        XCTAssertEqual(points[2].latitude, 48.81188, accuracy: 1e-9)
        XCTAssertEqual(points[2].longitude, 2.38276, accuracy: 1e-9)
    }

    func testTheRealTrackReplacesTheStraightLines() throws {
        let key = try XCTUnwrap(RailTrack.section(for: leg())?.key)
        let updated = RailTrack.applying([key: seine], to: journey([leg()]))
        XCTAssertEqual(updated.legs[0].path, seine)

        // Pas la voie de cette section : loin d'une gare, à l'envers, ou un immense détour.
        let shifted = seine.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude + 0.03) }
        XCTAssertFalse(RailTrack.fits(shifted, leg: leg()), "à 2 km des gares")
        XCTAssertFalse(RailTrack.fits(Array(seine.reversed()), leg: leg()), "dans l'autre sens")
        let detour = [bfm, Coordinate(latitude: 48.75, longitude: 2.9), juvisy, bretigny]
        XCTAssertFalse(RailTrack.fits(detour, leg: leg()), "un détour par Melun")
        XCTAssertEqual(RailTrack.applying([key: shifted], to: journey([leg()])).legs[0].path, [bfm, juvisy, bretigny],
                       "le tracé de PRIM reste")

        // La rame glisse sur la vraie voie : à mi-chemin de Juvisy, elle longe la Seine, loin de la ligne droite.
        let p = TripTracker.progress(for: updated, at: base + 300)
        let position = try XCTUnwrap(p.position)
        XCTAssertLessThan(PolylineMath.distance(from: position, to: seine), 30)
        XCTAssertGreaterThan(PolylineMath.distance(from: position, to: [bfm, juvisy]), 1000)
    }

    func testTracksAreAskedOnceInBatchesAndThePauseFollowsAFailure() async throws {
        let calls = TrackCalls()
        let cache = RailTrackCache()
        let seine = self.seine
        let sections = (0..<14).map { RailTrack.Section(line: "C0\(1000 + $0)", stops: [[48.8, 2.3], [48.7, 2.4]]) }
        let fetch: @Sendable ([RailTrack.Section]) async throws -> [[Coordinate]?] = { batch in
            try await calls.record(batch.map(\.key))
            return batch.map { $0.line == "C01000" ? nil : seine }
        }
        let now = Date()
        let first = await cache.tracks(for: sections + sections, now: now, fetch: fetch)
        XCTAssertEqual(first.count, 13, "une section sans voie connue")
        var batches = await calls.batches
        XCTAssertEqual(batches.map(\.count).sorted(), [2, 12], "par lots de 12, chaque section une fois")
        XCTAssertEqual(Set(batches.flatMap { $0 }).count, 14)

        // Déjà connues (même sans voie) : rien n'est redemandé.
        let again = await cache.tracks(for: sections, now: now, fetch: fetch)
        XCTAssertEqual(again.count, 13)
        batches = await calls.batches
        XCTAssertEqual(batches.count, 2)

        // Après un échec, une minute sans demander : le trajet s'affiche tout de suite, avec le tracé de PRIM.
        await calls.failing(true)
        let other = [RailTrack.Section(line: "C02000", stops: [[48.8, 2.3], [48.7, 2.4]])]
        let failed = await cache.tracks(for: other, now: now, fetch: fetch)
        XCTAssertTrue(failed.isEmpty)
        _ = await cache.tracks(for: other, now: now.addingTimeInterval(30), fetch: fetch)
        batches = await calls.batches
        XCTAssertEqual(batches.count, 3, "en pause")
        await calls.failing(false)
        let later = await cache.tracks(for: other, now: now.addingTimeInterval(61), fetch: fetch)
        XCTAssertEqual(later.count, 1)
    }
}
