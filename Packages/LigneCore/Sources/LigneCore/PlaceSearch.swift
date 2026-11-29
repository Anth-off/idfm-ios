import Foundation

/// Résultats d'une recherche de lieu, comme dans une app de cartes : gares et arrêts (PRIM),
/// lieux (commerces, centres commerciaux, restaurants… de Plans d'Apple et de PRIM), adresses.
public struct PlaceResults: Equatable, Sendable {
    public enum Section: String, CaseIterable, Sendable {
        case stations, places, addresses

        public var title: String {
            switch self {
            case .stations: return "Gares et arrêts"
            case .places: return "Lieux"
            case .addresses: return "Adresses et villes"
            }
        }
    }

    public var stations: [Place] = []
    public var places: [Place] = []
    public var addresses: [Place] = []
    /// Ordre d'affichage des sections, selon ce qu'on cherche.
    public var order: [Section] = Section.allCases

    public init() {}

    public var isEmpty: Bool { stations.isEmpty && places.isEmpty && addresses.isEmpty }

    public func items(_ section: Section) -> [Place] {
        switch section {
        case .stations: return stations
        case .places: return places
        case .addresses: return addresses
        }
    }
}

public enum PlaceSearch {
    public static let parisCenter = Coordinate(latitude: 48.8566, longitude: 2.3522)

    /// L'Île-de-France à grands traits : au-delà, PRIM ne fait pas d'itinéraire.
    public static func isInIleDeFrance(_ c: Coordinate) -> Bool {
        (48.10...49.25).contains(c.latitude) && (1.40...3.60).contains(c.longitude)
    }

    /// Fusionne les résultats de PRIM (`transit` : gares, adresses, quelques lieux) et de Plans
    /// (`nearby` : commerces, centres commerciaux, adresses). Les lieux sont classés du plus proche au
    /// plus loin de `around` (vous, ou l'endroit autour duquel on cherche) : « Monoprix »,
    /// « pharmacie » ou « centre commercial » donnent d'abord les plus proches.
    public static func merge(query: String, transit: [Place], nearby: [Place], around: Coordinate?) -> PlaceResults {
        var results = PlaceResults()
        results.stations = Array(transit.filter { $0.kind == .stopArea || $0.kind == .stopPoint }.prefix(4))

        // Une gare que Plans connaît aussi : celle de PRIM, qui mène aux bons quais.
        var places = nearby.filter { $0.kind == .poi }
        places.removeAll { place in results.stations.contains { isSame(place, $0, within: 300) } }
        for place in transit where place.kind == .poi && !places.contains(where: { isSame($0, place, within: 150) }) {
            places.append(place)
        }
        if let around {
            places = places.enumerated().sorted { a, b in
                let da = distance(a.element, from: around) ?? .infinity
                let db = distance(b.element, from: around) ?? .infinity
                return da != db ? da < db : a.offset < b.offset
            }.map(\.element)
        }
        results.places = Array(places.prefix(15))

        var addresses = transit.filter { $0.kind == .address || $0.kind == .city || $0.kind == .other }
        for address in nearby where address.kind == .address && !addresses.contains(where: { isSame($0, address, within: 60) }) {
            addresses.append(address)
        }
        results.addresses = Array(addresses.prefix(6))
        results.order = order(for: query, stations: results.stations)
        return results
    }

    /// Un numéro : une adresse. Le nom d'une gare : la gare d'abord. Sinon, les lieux.
    static func order(for query: String, stations: [Place]) -> [PlaceResults.Section] {
        let q = fold(query)
        if q.first?.isNumber == true { return [.addresses, .places, .stations] }
        if let first = stations.first.map({ fold($0.name) }), !q.isEmpty, first.hasPrefix(q) || q.hasPrefix(first) {
            return [.stations, .places, .addresses]
        }
        return [.places, .stations, .addresses]
    }

    public static func distance(_ place: Place, from point: Coordinate?) -> Double? {
        guard let point, let c = place.coordinate else { return nil }
        return c.distance(to: point)
    }

    /// Même lieu sous deux noms proches (« Gare de Lyon » et « Gare de Lyon (Paris) »), à `within` mètres près.
    static func isSame(_ a: Place, _ b: Place, within meters: Double) -> Bool {
        guard let ca = a.coordinate, let cb = b.coordinate, ca.distance(to: cb) <= meters else { return false }
        let na = fold(a.name), nb = fold(b.name)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb || na.contains(nb) || nb.contains(na)
    }

    /// Sans accents, sans majuscules, sans la ville entre parenthèses.
    static func fold(_ text: String) -> String {
        let short = text.range(of: " (").map { String(text[..<$0.lowerBound]) } ?? text
        return short.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Journey {
    /// Un lieu choisi dans Plans (commerce, centre commercial…) part à PRIM par ses coordonnées, et PRIM
    /// le nomme d'après l'adresse la plus proche. Le trajet garde le nom choisi (« Westfield Les 4 Temps »).
    public func naming(origin: Place?, destination: Place?) -> Journey {
        var copy = self
        if let destination, destination.isFromMaps, let last = copy.legs.indices.last {
            var to = copy.legs[last].to ?? destination
            to.name = destination.name
            to.label = destination.label
            to.category = destination.category
            copy.legs[last].to = to
        }
        if let origin, origin.isFromMaps, !copy.legs.isEmpty {
            var from = copy.legs[0].from ?? origin
            from.name = origin.name
            from.label = origin.label
            from.category = origin.category
            copy.legs[0].from = from
        }
        return copy
    }
}
