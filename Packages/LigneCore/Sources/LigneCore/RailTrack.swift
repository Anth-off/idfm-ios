import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Le tracé réel des sections en métro, RER, train, tram et câble : la voie de la ligne d'un arrêt desservi au
/// suivant, d'après les tracés d'Île-de-France Mobilités (serveur de l'app, « POST /v1/tracks »).
///
/// Le calculateur d'itinéraires (PRIM) ne donne souvent, pour un RER ou un train, qu'une ligne droite d'une gare à la
/// suivante : 15 km de Bibliothèque François Mitterrand à Juvisy, quand la voie longe la Seine jusqu'à 3,3 km de là
/// (RER C, 7 décembre). La ligne dessinée passait à côté des voies, la rame filait tout droit à travers la ville, et
/// le GPS, pourtant juste, semblait loin de la ligne. Les bus n'en ont pas besoin : PRIM suit déjà leur route.
public enum RailTrack {
    /// Une section à demander : la ligne (« C01727 ») et ses arrêts desservis, dans l'ordre ([lat, lon], au mètre).
    public struct Section: Hashable, Sendable, Encodable {
        public let line: String
        public let stops: [[Double]]

        public init(line: String, stops: [[Double]]) {
            self.line = line
            self.stops = stops
        }

        /// La même ligne et les mêmes arrêts : le même tracé (quelle que soit l'heure du passage).
        public var key: String {
            line + "|" + stops.map { "\($0[0]),\($0[1])" }.joined(separator: ";")
        }
    }

    /// Les modes dont la voie est demandée.
    static let modes: Set<TransitMode> = [.metro, .rer, .train, .tram, .cable]
    /// Au plus ce nombre d'arrêts par section, et de sections par demande (comme le serveur).
    static let maxStops = 80
    static let batchSize = 12
    /// Un arrêt à plus de cette distance du tracé reçu (m) : ce n'est pas la voie de cette section.
    static let stopReach = 300.0

    /// La section à demander pour cette étape ; nil pour la marche, les bus, ou une ligne sans identifiant d'IDFM.
    public static func section(for leg: Leg) -> Section? {
        guard leg.kind == .transit, let mode = leg.line?.mode, modes.contains(mode),
              let line = CrowdCorrection.lineCode(leg.line?.id) else { return nil }
        let stops = leg.stops.compactMap(\.coordinate)
        guard stops.count >= 2, stops.count == leg.stops.count, stops.count <= maxStops else { return nil }
        return Section(line: line, stops: stops.map { [rounded($0.latitude), rounded($0.longitude)] })
    }

    /// Les points d'une trajectoire compacte du serveur (« g ») : longitudes et latitudes en cent-millièmes de degré,
    /// chaque valeur relative à la précédente.
    public static func decode(_ geometry: [Int]) -> [Coordinate] {
        var points: [Coordinate] = []
        points.reserveCapacity(geometry.count / 2)
        var lon = 0
        var lat = 0
        var index = 0
        while index + 1 < geometry.count {
            lon += geometry[index]
            lat += geometry[index + 1]
            points.append(Coordinate(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5))
            index += 2
        }
        return points
    }

    /// Le tracé reçu est bien la voie de cette section : il passe près de chaque arrêt, dans l'ordre, sans grand
    /// détour (au plus deux fois le chemin d'arrêt en arrêt à vol d'oiseau, plus 2 km).
    public static func fits(_ track: [Coordinate], leg: Leg) -> Bool {
        guard track.count >= 2 else { return false }
        let stops = leg.stops.compactMap(\.coordinate)
        guard stops.count >= 2 else { return false }
        let cumulative = PolylineMath.cumulative(track)
        guard let length = cumulative.last, length > 0 else { return false }
        var straight = 0.0
        for i in 1..<stops.count { straight += stops[i - 1].distance(to: stops[i]) }
        guard length <= straight * 2 + 2000 else { return false }
        var previous = -Double.infinity
        for stop in stops {
            let along = PolylineMath.project(stop, onto: track, cumulative: cumulative)
            guard let point = PolylineMath.point(on: track, cumulative: cumulative, at: along),
                  point.distance(to: stop) <= stopReach, along >= previous - 50 else { return false }
            previous = max(previous, along)
        }
        return true
    }

    /// Le trajet avec la voie réelle de chaque section dont le tracé est connu (`tracks`, par clé de section).
    public static func applying(_ tracks: [String: [Coordinate]], to journey: Journey) -> Journey {
        guard !tracks.isEmpty else { return journey }
        var copy = journey
        for index in copy.legs.indices {
            guard let key = section(for: copy.legs[index])?.key, let track = tracks[key], track.count >= 2,
                  copy.legs[index].path != track, fits(track, leg: copy.legs[index]) else { continue }
            copy.legs[index].path = track
        }
        return copy
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 1e5).rounded() / 1e5
    }
}

/// Les tracés déjà reçus, gardés tant que l'app tourne (les mêmes lignes et les mêmes gares reviennent à chaque
/// recherche et à chaque recalcul) ; une section sans tracé n'est pas redemandée. Les lots partent ensemble : la
/// recherche n'attend jamais plus qu'une demande. Après un échec, le serveur n'est plus interrogé pendant une
/// minute : le trajet s'affiche aussitôt, avec le tracé de PRIM.
actor RailTrackCache {
    private var known: [String: [Coordinate]] = [:]
    private var pausedUntil = Date.distantPast

    func tracks(for sections: [RailTrack.Section], now: Date,
                fetch: @escaping @Sendable ([RailTrack.Section]) async throws -> [[Coordinate]?]) async -> [String: [Coordinate]] {
        var unique: [RailTrack.Section] = []
        var seen = Set<String>()
        for section in sections where seen.insert(section.key).inserted { unique.append(section) }
        let missing = unique.filter { known[$0.key] == nil }
        if !missing.isEmpty, now >= pausedUntil {
            let batches = stride(from: 0, to: missing.count, by: RailTrack.batchSize).map {
                Array(missing[$0..<min(missing.count, $0 + RailTrack.batchSize)])
            }
            typealias Reply = (batch: [RailTrack.Section], results: [[Coordinate]?]?)
            let replies = await withTaskGroup(of: Reply.self, returning: [Reply].self) { group in
                for batch in batches {
                    group.addTask { (batch, try? await fetch(batch)) }
                }
                var all: [Reply] = []
                for await reply in group { all.append(reply) }
                return all
            }
            for (batch, results) in replies {
                guard let results else {
                    pausedUntil = now.addingTimeInterval(60)
                    continue
                }
                for (section, track) in zip(batch, results) { known[section.key] = track ?? [] }
            }
            if known.count > 500 { known = known.filter { seen.contains($0.key) } }
        }
        var found: [String: [Coordinate]] = [:]
        for section in unique {
            if let track = known[section.key], track.count >= 2 { found[section.key] = track }
        }
        return found
    }
}
