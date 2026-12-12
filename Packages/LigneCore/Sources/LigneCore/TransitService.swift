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
    /// Plan B : lignes à éviter (identifiants Navitia « line:IDFM:C01384 »), interrompues ou perturbées.
    public var avoidLines: [String]
    /// Recherche du voyageur : plus de solutions (d'autres lignes, d'autres arrêts), au prix de deux requêtes de plus.
    /// Les recalculs du guidage s'en passent.
    public var variety: Bool

    public init(from: Place, to: Place, date: Date? = nil, timeMode: TimeMode = .departure, wheelchair: Bool = false,
                avoidLines: [String] = [], variety: Bool = false) {
        self.from = from
        self.to = to
        self.date = date
        self.timeMode = timeMode
        self.wheelchair = wheelchair
        self.avoidLines = avoidLines
        self.variety = variety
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
        case .notConfigured: return tr("Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo.")
        case .noSolution: return tr("Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci.")
        case .quota: return tr("Le service est très demandé en ce moment. Réessayez dans quelques minutes.")
        case .unauthorized: return tr("Le relais refuse la connexion. Vérifiez le jeton de l'app.")
        case .server(let message): return message
        case .network: return tr("Pas de connexion. Vérifiez le réseau et réessayez.")
        case .decoding: return tr("La réponse de PRIM est illisible. Réessayez plus tard.")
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
    /// Prochains passages (ou arrivées) d'une ligne à un quai, pour suivre une rame en temps réel.
    func passages(stopPointID: String, line: LineInfo, arrivals: Bool, count: Int) async throws -> [Departure]
    func lineStatuses() async throws -> [LineStatus]
    /// La voie réelle des sections ferrées de ces étapes, par clé de section (voir RailTrack) ; vide quand le service
    /// n'en connaît pas (démo, PRIM en direct).
    func railTracks(for legs: [Leg]) async -> [String: [Coordinate]]
}

extension TransitService {
    public func railTracks(for legs: [Leg]) async -> [String: [Coordinate]] {
        [:]
    }

    public func passages(stopPointID: String, line: LineInfo, arrivals: Bool, count: Int) async throws -> [Departure] {
        if arrivals, let lineID = line.id {
            return try await self.arrivals(stopPointID: stopPointID, lineID: lineID, count: count)
        }
        return try await departures(stopPointID: stopPointID, lineID: line.id, count: count)
    }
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

    /// Les solutions de PRIM. Recherche du voyageur (`variety`) : 6 solutions, puis les mêmes sans la ligne principale de
    /// la meilleure (deux recherches de plus, en parallèle), pour d'autres lignes et d'autres arrêts ; le tout sans doublon.
    /// PRIM ne donnait que 4 solutions, souvent la même ligne à des heures différentes.
    public func journeys(_ request: JourneyRequest) async throws -> [Journey] {
        let first = try await journeysOnce(request, count: request.variety ? 6 : 4)
        guard request.variety else { return first }
        let avoid = JourneyVariety.linesToAvoid(in: first, alreadyAvoided: request.avoidLines)
        guard !avoid.isEmpty else { return first }
        let more = await withTaskGroup(of: (Int, [Journey]).self) { group in
            for (k, line) in avoid.enumerated() {
                var alternative = request
                alternative.avoidLines = request.avoidLines + [line]
                group.addTask { (k, (try? await self.journeysOnce(alternative, count: 4)) ?? []) }
            }
            var found: [(Int, [Journey])] = []
            for await result in group { found.append(result) }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return JourneyVariety.merge([first] + more)
    }

    private func journeysOnce(_ request: JourneyRequest, count: Int) async throws -> [Journey] {
        var items = [
            URLQueryItem(name: "from", value: request.from.navitiaValue),
            URLQueryItem(name: "to", value: request.to.navitiaValue),
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "data_freshness", value: "realtime"),
            URLQueryItem(name: "datetime_represents", value: request.timeMode.rawValue),
        ]
        if let date = request.date { items.append(URLQueryItem(name: "datetime", value: NavitiaDate.format(date))) }
        if request.wheelchair { items.append(URLQueryItem(name: "wheelchair", value: "true")) }
        for line in request.avoidLines.prefix(6) { items.append(URLQueryItem(name: "forbidden_uris[]", value: line)) }
        let response: NJourneysResponse = try await get("v2/navitia/journeys", items)
        if let error = response.error {
            if error.id == "no_solution" || error.id == "date_out_of_bounds" || error.id == "no_origin" || error.id == "no_destination" {
                throw TransitError.noSolution
            }
            throw TransitError.server(error.message ?? tr("PRIM a renvoyé une erreur."))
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
        let (response, stale): (NDeparturesResponse, Bool) = try await load(path, [
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "data_freshness", value: "realtime"),
        ])
        return Self.marked((response.departures ?? []).compactMap(NavitiaMapper.departure), stale: stale)
    }

    public func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] {
        let (response, stale): (NArrivalsResponse, Bool) = try await load("v2/navitia/stop_points/\(stopPointID)/lines/\(lineID)/arrivals", [
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "data_freshness", value: "realtime"),
        ])
        return Self.marked((response.arrivals ?? []).compactMap(NavitiaMapper.arrival), stale: stale)
    }

    /// Réponse de secours du relais (PRIM saturé ou injoignable) : des heures de quelques minutes, pas du
    /// temps réel. L'app les traite comme des horaires prévus.
    static func marked(_ passages: [Departure], stale: Bool) -> [Departure] {
        guard stale else { return passages }
        return passages.map { passage in
            var copy = passage
            copy.isRealtime = false
            return copy
        }
    }

    /// L'API « Prochains passages » (un million de requêtes par jour, au lieu de 20 000 pour le Calculateur) :
    /// - métro, tram, navettes : l'app y suit la rame la plus proche de son estimation (les lignes RATP n'y
    ///   donnent que l'heure estimée) ;
    /// - RER et trains : la rame s'y reconnaît à son numéro, écrit comme dans le Calculateur, et à son heure
    ///   prévue (53 trains sur 54 retrouvés à l'identique en heure de pointe, même temps réel).
    /// Bus : le Calculateur, qui identifie la rame (les bus RATP n'ont pas d'heure prévue dans « Prochains
    /// passages »). Sans réponse utile (quai inconnu, service terminé, erreur), le Calculateur prend le relais.
    /// Le relais ne renvoie que la ligne demandée (`LineRef`) : quelques Ko au lieu de 400 dans une grande gare.
    public func passages(stopPointID: String, line: LineInfo, arrivals: Bool, count: Int) async throws -> [Departure] {
        let rail = line.mode == .rer || line.mode == .train
        if line.mode.isFrequent || rail, let lineRef = Siri.lineRef(for: line.id), let ref = Siri.monitoringRef(for: stopPointID),
           let answer: (value: SiriEnvelope, stale: Bool) = try? await load("stop-monitoring", [
               URLQueryItem(name: "MonitoringRef", value: ref), URLQueryItem(name: "LineRef", value: lineRef),
           ]) {
            let found = Siri.passages(answer.value, line: line, arrivals: arrivals)
            // RER, trains : seulement les passages avec leur heure prévue (et tous, pour retrouver notre rame
            // à son numéro même loin dans la liste).
            let usable = rail ? found.filter { $0.baseTime != nil } : Array(found.prefix(count))
            if !usable.isEmpty { return Self.marked(usable, stale: answer.stale) }
        }
        if arrivals, let lineID = line.id {
            return try await self.arrivals(stopPointID: stopPointID, lineID: lineID, count: count)
        }
        return try await departures(stopPointID: stopPointID, lineID: line.id, count: count)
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
        try await load(path, items).value
    }

    /// La réponse décodée, et si c'est la copie de secours du relais (`x-ligne-cache: stale`).
    private func load<T: Decodable>(_ path: String, _ items: [URLQueryItem]) async throws -> (value: T, stale: Bool) {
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
            throw TransitError.server(tr("Le service a répondu %@. Réessayez plus tard.", status))
        }
        let stale = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-ligne-cache") == "stale"
        do {
            return (try decoder.decode(T.self, from: data), stale)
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
