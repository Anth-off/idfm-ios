import Foundation

/// Service hors ligne : un vrai itinéraire PRIM enregistré (Oberkampf → La Défense),
/// recalé sur l'heure actuelle. Sert quand aucun relais n'est configuré, et pour les aperçus.
public final class DemoService: TransitService, @unchecked Sendable {
    public var isDemo: Bool { true }

    private let recorded: [Journey]
    private let now: () -> Date
    private let disruption: String

    /// `disruption` : le message de la ligne perturbée (le RER A), « Exemple de message… » sauf pour les captures
    /// de l'App Store.
    public init(now: @escaping () -> Date = Date.init,
                disruption: String = "Exemple de message : ralentissements entre Nation et Auber.") {
        self.now = now
        self.disruption = disruption
        self.recorded = DemoService.loadRecordedJourneys()
    }

    public static let oberkampf = Place(
        id: "stop_area:IDFM:71803", name: "Oberkampf", label: "Oberkampf (Paris)", kind: .stopArea,
        coordinate: Coordinate(latitude: 48.864228, longitude: 2.369553)
    )

    public static let laDefense = Place(
        id: "2.238400;48.892400", name: "La Défense · Grande Arche", label: "14 Place Carpeaux (Puteaux)", kind: .address,
        coordinate: Coordinate(latitude: 48.8924, longitude: 2.2384)
    )

    static let catalog: [Place] = [
        oberkampf,
        laDefense,
        Place(id: "2.347000;48.858000", name: "Châtelet", label: "Châtelet (Paris)", kind: .stopArea, coordinate: Coordinate(latitude: 48.858, longitude: 2.347)),
        Place(id: "2.374400;48.844300", name: "Gare de Lyon", label: "Gare de Lyon (Paris)", kind: .stopArea, coordinate: Coordinate(latitude: 48.8443, longitude: 2.3744)),
        Place(id: "2.363600;48.867400", name: "République", label: "République (Paris)", kind: .stopArea, coordinate: Coordinate(latitude: 48.8674, longitude: 2.3636)),
        Place(id: "2.368718;48.863135", name: "12 Rue Oberkampf", label: "12 Rue Oberkampf (Paris)", kind: .address, coordinate: Coordinate(latitude: 48.863135, longitude: 2.368718)),
    ]

    public func places(matching query: String, near: Coordinate?) async throws -> [Place] {
        let needle = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard needle.count >= 2 else { return [] }
        return Self.catalog.filter {
            $0.label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).contains(needle)
        }
    }

    /// Renvoie toujours les itinéraires enregistrés, décalés pour partir dans 2 minutes.
    public func journeys(_ request: JourneyRequest) async throws -> [Journey] {
        guard let first = recorded.first else { throw TransitError.noSolution }
        let start = (request.date ?? now()).addingTimeInterval(120)
        let offset = start.timeIntervalSince(first.departure)
        try? await Task.sleep(nanoseconds: 400_000_000)
        return recorded.filter(\.isWorthShowing).map { $0.shifted(by: offset) }
    }

    /// Passages fictifs toutes les 4 minutes sur la ligne demandée.
    public func departures(stopPointID: String, lineID: String?, count: Int) async throws -> [Departure] {
        let leg = recorded.flatMap(\.transitLegs).first { $0.boardingStop?.id == stopPointID }
            ?? recorded.flatMap(\.transitLegs).first { $0.line?.id == lineID }
        guard let line = leg?.line else { return [] }
        let base = now().addingTimeInterval(90)
        let branches = line.mode == .rer
            ? ["Saint-Germain-en-Laye", "Cergy-le-Haut", "Poissy"]
            : [line.shortDirection]
        return (0..<count).map { i in
            Departure(
                time: base.addingTimeInterval(Double(i) * 240),
                baseTime: nil,
                direction: branches[i % branches.count],
                line: line,
                stopPointID: stopPointID,
                isRealtime: i < 2
            )
        }
    }

    /// En démo, pas de retard simulé : la rame arrive à l'heure prévue.
    public func arrivals(stopPointID: String, lineID: String, count: Int) async throws -> [Departure] {
        []
    }

    /// En démo, aucune voie n'est inventée : l'app affiche « Quai direction … ».
    public func platformHints(stopPointID: String) async throws -> [Departure] {
        []
    }

    public func lineStatuses() async throws -> [LineStatus] {
        let metro: [(String, String, String)] = [
            ("1", "FFBE00", "000000"), ("2", "0055C8", "FFFFFF"), ("3", "6E6E00", "FFFFFF"), ("3B", "82C8E6", "000000"),
            ("4", "A0006E", "FFFFFF"), ("5", "FF5A00", "000000"), ("6", "82DC73", "000000"), ("7", "FF82B4", "000000"),
            ("7B", "82DC73", "000000"), ("8", "D282BE", "000000"), ("9", "D2D200", "000000"), ("10", "DC9600", "000000"),
            ("11", "6E491E", "FFFFFF"), ("12", "00643C", "FFFFFF"), ("13", "82C8E6", "000000"), ("14", "640082", "FFFFFF"),
        ]
        let rer: [(String, String, String)] = [
            ("A", "FF1400", "FFFFFF"), ("B", "3C91DC", "FFFFFF"), ("C", "FFBE00", "000000"), ("D", "00643C", "FFFFFF"), ("E", "A0006E", "FFFFFF"),
        ]
        func status(_ item: (String, String, String), mode: TransitMode) -> LineStatus {
            let info = LineInfo(id: nil, code: item.0, mode: mode, modeName: mode == .metro ? "Métro" : "RER", colorHex: item.1, textColorHex: item.2, direction: "")
            if mode == .rer && item.0 == "A" {
                return LineStatus(line: info, level: .disrupted, messages: [self.disruption])
            }
            return LineStatus(line: info, level: .normal, messages: [])
        }
        return metro.map { status($0, mode: .metro) } + rer.map { status($0, mode: .rer) }
    }

    static func loadRecordedJourneys() -> [Journey] {
        guard let url = Bundle.module.url(forResource: "demo-journeys", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decodeJourneys(data)) ?? []
    }

    static func decodeJourneys(_ data: Data) throws -> [Journey] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(NJourneysResponse.self, from: data)
        return (response.journeys ?? []).enumerated().compactMap { NavitiaMapper.journey($0.element, index: $0.offset) }
    }
}
