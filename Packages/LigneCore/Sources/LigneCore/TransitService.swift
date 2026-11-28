import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct JourneyRequest: Hashable, Sendable {
    public enum TimeMode: String, Sendable { case departure, arrival }

    public var from: Place
    public var to: Place
    public var date: Date?
    public var timeMode: TimeMode
    public var wheelchair: Bool

    public init(from: Place, to: Place, date: Date? = nil, timeMode: TimeMode = .departure, wheelchair: Bool = false) {
        self.from = from
        self.to = to
        self.date = date
        self.timeMode = timeMode
        self.wheelchair = wheelchair
    }
}

public enum TransitError: LocalizedError, Equatable {
    case notConfigured
    case noSolution
    case quota
    case unauthorized
    case server(String)
    case network
    case decoding

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo."
        case .noSolution: return "Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci."
        case .quota: return "Le quota PRIM du jour est atteint. Réessayez dans un moment."
        case .unauthorized: return "Le relais refuse la connexion. Vérifiez le jeton de l'app."
        case .server(let message): return message
        case .network: return "Pas de connexion. Vérifiez le réseau et réessayez."
        case .decoding: return "La réponse de PRIM est illisible. Réessayez plus tard."
        }
    }
}

public protocol TransitService: Sendable {
    var isDemo: Bool { get }
    func places(matching query: String, near: Coordinate?) async throws -> [Place]
    func journeys(_ request: JourneyRequest) async throws -> [Journey]
    func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure]
    /// Prochaines arrivées d'une ligne à un arrêt (pour suivre le retard de la rame à bord).
    func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure]
    /// Voies et missions annoncées à un quai (API SIRI « Prochains passages »).
    func platformHints(stopPointID: String) async throws -> [Departure]
    func lineStatuses() async throws -> [LineStatus]
}

/// Client HTTP vers PRIM : via le relais (`proxy/`, jeton `X-Ligne-Token`)
/// ou en direct (clé dans l'en-tête `apikey`, pour un usage personnel).
public final class PrimClient: TransitService, @unchecked Sendable {
    public static let directBaseURL = URL(string: "https://prim.iledefrance-mobilites.fr/marketplace")!

    public let baseURL: URL
    private let token: String?
    private let authHeader: String
    private let session: URLSession
    private let decoder: JSONDecoder

    public var isDemo: Bool { false }

    public init(baseURL: URL, token: String?, authHeader: String = "X-Ligne-Token", session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token?.isEmpty == true ? nil : token
        self.authHeader = authHeader
        self.session = session
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    public func places(matching query: String, near: Coordinate?) async throws -> [Place] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        var items = [URLQueryItem(name: "q", value: trimmed), URLQueryItem(name: "count", value: "12")]
        if let near { items.append(URLQueryItem(name: "from", value: near.navitiaValue)) }
        let response: NPlacesResponse = try await get("v2/navitia/places", items)
        return (response.places ?? []).map(NavitiaMapper.place)
    }

    public func journeys(_ request: JourneyRequest) async throws -> [Journey] {
        var items = [
            URLQueryItem(name: "from", value: request.from.navitiaValue),
            URLQueryItem(name: "to", value: request.to.navitiaValue),
            URLQueryItem(name: "count", value: "4"),
            URLQueryItem(name: "data_freshness", value: "realtime"),
            URLQueryItem(name: "datetime_represents", value: request.timeMode.rawValue),
        ]
        if let date = request.date { items.append(URLQueryItem(name: "datetime", value: NavitiaDate.format(date))) }
        if request.wheelchair { items.append(URLQueryItem(name: "wheelchair", value: "true")) }
        let response: NJourneysResponse = try await get("v2/navitia/journeys", items)
        if let error = response.error {
            if error.id == "no_solution" || error.id == "date_out_of_bounds" || error.id == "no_origin" || error.id == "no_destination" {
                throw TransitError.noSolution
            }
            throw TransitError.server(error.message ?? "PRIM a renvoyé une erreur.")
        }
        let journeys = (response.journeys ?? []).enumerated().compactMap { NavitiaMapper.journey($0.element, index: $0.offset) }
        let withTransit = journeys.filter(\.isWorthShowing)
        guard !withTransit.isEmpty else { throw TransitError.noSolution }
        return withTransit
    }

    public func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure] {
        let path: String
        if let lineID {
            path = "v2/navitia/stop_points/\(stopPointID)/lines/\(lineID)/departures"
        } else {
            path = "v2/navitia/stop_areas/\(stopPointID)/departures"
        }
        let response: NDeparturesResponse = try await get(path, [
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "data_freshness", value: "realtime"),
        ])
        return (response.departures ?? []).compactMap(NavitiaMapper.departure)
    }

    public func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] {
        let response: NArrivalsResponse = try await get("v2/navitia/stop_points/\(stopPointID)/lines/\(lineID)/arrivals", [
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "data_freshness", value: "realtime"),
        ])
        return (response.arrivals ?? []).compactMap(NavitiaMapper.arrival)
    }

    public func platformHints(stopPointID: String) async throws -> [Departure] {
        guard let ref = Siri.monitoringRef(for: stopPointID) else { return [] }
        let envelope: SiriEnvelope = try await get("stop-monitoring", [URLQueryItem(name: "MonitoringRef", value: ref)])
        return Siri.departures(envelope)
    }

    public func lineStatuses() async throws -> [LineStatus] {
        async let metro: NLinesResponse = get("v2/navitia/physical_modes/physical_mode:Metro/lines", Self.linesQuery)
        async let rer: NLinesResponse = get("v2/navitia/physical_modes/physical_mode:RapidTransit/lines", Self.linesQuery)
        async let tram: NLinesResponse = get("v2/navitia/physical_modes/physical_mode:Tramway/lines", Self.linesQuery)
        async let train: NLinesResponse = get("v2/navitia/physical_modes/physical_mode:LocalTrain/lines", Self.linesQuery)
        let (m, r) = try await (metro, rer)
        // Trams et Transilien en plus : une erreur sur ces deux-là ne bloque pas l'onglet.
        let t = try? await tram
        let l = try? await train
        var statuses = NavitiaMapper.statuses(m, mode: .metro) + NavitiaMapper.statuses(r, mode: .rer)
        if let t { statuses += NavitiaMapper.statuses(t, mode: .tram) }
        if let l { statuses += NavitiaMapper.statuses(l, mode: .train) }
        return LineOrdering.sorted(statuses)
    }

    private static let linesQuery = [
        URLQueryItem(name: "depth", value: "0"),
        URLQueryItem(name: "count", value: "50"),
    ]

    private func get<T: Decodable>(_ path: String, _ items: [URLQueryItem]) async throws -> T {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw TransitError.notConfigured
        }
        components.queryItems = items
        // `;` sépare longitude et latitude : on le garde lisible mais on encode `+`.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw TransitError.notConfigured }

        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue(token, forHTTPHeaderField: authHeader) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TransitError.network
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300, 404:
            // Navitia répond 404 avec un objet `error` quand il n'y a pas de solution.
            break
        case 401: throw TransitError.unauthorized
        case 429: throw TransitError.quota
        default:
            if let message = try? JSONDecoder().decode(ProxyError.self, from: data).message {
                throw TransitError.server(message)
            }
            throw TransitError.server("Le service a répondu \(status). Réessayez plus tard.")
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            if status == 404 { throw TransitError.noSolution }
            throw TransitError.decoding
        }
    }

    private struct ProxyError: Decodable { let message: String? }
}

public enum LineOrdering {
    /// Métro puis RER, dans l'ordre des numéros (3, 3B, 4…), puis les lettres.
    public static func sorted(_ statuses: [LineStatus]) -> [LineStatus] {
        statuses.sorted { a, b in
            if a.line.mode != b.line.mode { return rank(a.line.mode) < rank(b.line.mode) }
            return a.line.code.compare(b.line.code, options: .numeric) == .orderedAscending
        }
    }

    private static func rank(_ mode: TransitMode) -> Int {
        switch mode {
        case .metro: return 0
        case .rer: return 1
        case .train: return 2
        case .tram: return 3
        default: return 4
        }
    }
}
