import Foundation

/// L'info trafic de toutes les lignes, bus compris (serveur, « GET /v1/traffic ») : chaque ligne qu'une perturbation
/// touche, en cours ou dans la semaine, ou qu'une information concerne. Une ligne absente roule normalement.
public struct TrafficFeed: Decodable, Equatable, Sendable {
    public var updatedAt: Date?
    public var lines: [TrafficLine]

    public init(updatedAt: Date?, lines: [TrafficLine]) {
        self.updatedAt = updatedAt
        self.lines = lines
    }

    /// La ligne de l'info trafic qui correspond : même identifiant, ou (métro, RER, train, tram) même numéro.
    /// Pas de rapprochement par numéro pour les bus : plusieurs réseaux ont leur ligne 1.
    public func line(for line: LineInfo) -> TrafficLine? {
        if let id = line.id, let found = lines.first(where: { $0.id == id }) { return found }
        guard line.mode != .bus, line.mode != .other, !line.code.isEmpty else { return nil }
        return lines.first { $0.mode == line.mode && TrafficLine.sameCode($0.code, line.code) }
    }

    /// Ce qui arrive en ce moment sur les lignes de ces modes : interruptions, et incidents récents (pas les
    /// travaux ni les déviations qui durent : ceux-là sont sur la page de la ligne). Les plus graves d'abord.
    public func current(in modes: Set<TransitMode>, now: Date) -> [TrafficLine] {
        lines.filter { modes.contains($0.mode) && $0.isNews(now: now) }.sorted(by: TrafficLine.worstFirst)
    }

    /// Les lignes dont le numéro correspond à la recherche : « 75 », « bus 75 », « N151 », « RER B », « T3a ».
    /// Le numéro exact d'abord (« 7 » avant « 70 »), puis les plus graves.
    public func search(_ query: String) -> [TrafficLine] {
        lines
            .compactMap { line in Self.match(code: line.code, mode: line.mode, query: query).map { (line: line, rank: $0) } }
            .sorted { a, b in a.rank != b.rank ? a.rank < b.rank : TrafficLine.worstFirst(a.line, b.line) }
            .map { $0.line }
    }

    /// Ce numéro de ligne répond-il à la recherche ? 0 : exactement ; 1 : il commence par ; nil : non (ou un autre
    /// mode que celui demandé, « bus 13 » pour le métro 13).
    public static func match(code: String, mode: TransitMode, query: String) -> Int? {
        let words = TrafficLine.fold(query).split(separator: " ").map(String.init)
        guard let wanted = words.last, !wanted.isEmpty else { return nil }
        if let asked = words.dropLast().compactMap(TrafficLine.mode(named:)).first, asked != mode { return nil }
        if TrafficLine.sameCode(code, wanted) { return 0 }
        return TrafficLine.fold(code).hasPrefix(wanted) ? 1 : nil
    }
}

/// Une ligne de l'info trafic : son état maintenant, et combien de perturbations sont en cours ou à venir.
public struct TrafficLine: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var code: String
    public var mode: TransitMode
    public var modeName: String
    public var color: String?
    public var textColor: String?
    /// Toute la ligne : interrompue, perturbée, ou normale.
    public var level: TrafficLevel
    /// Des travaux (ou une déviation pour travaux) plutôt qu'un incident.
    public var works: Bool
    /// Début de la perturbation en cours de toute la ligne.
    public var since: Date?
    /// Des arrêts ne sont pas desservis en ce moment, la ligne roule.
    public var partial: Bool
    /// Le titre de la perturbation la plus grave en cours, sans le nom de la ligne.
    public var title: String?
    public var active: Int
    public var upcoming: Int
    public var infos: Int

    public init(id: String, code: String, mode: TransitMode, modeName: String, color: String? = nil, textColor: String? = nil,
                level: TrafficLevel, works: Bool = false, since: Date? = nil, partial: Bool = false, title: String? = nil,
                active: Int = 0, upcoming: Int = 0, infos: Int = 0) {
        self.id = id
        self.code = code
        self.mode = mode
        self.modeName = modeName
        self.color = color
        self.textColor = textColor
        self.level = level
        self.works = works
        self.since = since
        self.partial = partial
        self.title = title
        self.active = active
        self.upcoming = upcoming
        self.infos = infos
    }

    private enum CodingKeys: String, CodingKey {
        case id, code, mode, modeName, color, textColor, level, works, since, partial, title, active, upcoming, infos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        let modeValue = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        mode = TransitMode(rawValue: modeValue) ?? .other
        modeName = try c.decodeIfPresent(String.self, forKey: .modeName) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color)
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor)
        level = TrafficLevel(server: try c.decodeIfPresent(String.self, forKey: .level))
        works = try c.decodeIfPresent(Bool.self, forKey: .works) ?? false
        since = try c.decodeIfPresent(Date.self, forKey: .since)
        partial = try c.decodeIfPresent(Bool.self, forKey: .partial) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
        active = try c.decodeIfPresent(Int.self, forKey: .active) ?? 0
        upcoming = try c.decodeIfPresent(Int.self, forKey: .upcoming) ?? 0
        infos = try c.decodeIfPresent(Int.self, forKey: .infos) ?? 0
    }

    /// La ligne à afficher (pastille aux couleurs officielles ; gris tant que le serveur ne les connaît pas).
    public var line: LineInfo {
        LineInfo(id: id, code: code, mode: mode, modeName: modeName, colorHex: color ?? "8A93A3", textColorHex: textColor ?? "FFFFFF", direction: "")
    }

    /// Au format de l'état des lignes de PRIM (avertissements du guidage).
    public var status: LineStatus {
        LineStatus(line: line, level: level, messages: level == .normal ? [] : title.map { [$0] } ?? [])
    }

    /// Touchée en ce moment : toute la ligne, ou des arrêts.
    public var isAffectedNow: Bool { level != .normal || partial }

    /// Une nouvelle : la ligne est interrompue, ou un incident (pas des travaux) a commencé il y a moins de deux jours.
    public func isNews(now: Date) -> Bool {
        if level == .blocked { return true }
        guard level == .disrupted, !works else { return false }
        return now.timeIntervalSince(since ?? now) < 2 * 86_400
    }

    /// « Trafic interrompu », « Trafic perturbé », « Travaux en cours », « Arrêts non desservis », « Perturbation à
    /// venir », « Information ».
    public var summary: String {
        switch level {
        case .blocked: return tr("Trafic interrompu")
        case .disrupted: return works ? tr("Travaux en cours") : tr("Trafic perturbé")
        case .normal:
            if partial { return tr("Arrêts non desservis") }
            if upcoming > 0 { return upcoming > 1 ? tr("%@ perturbations à venir", upcoming) : tr("Perturbation à venir") }
            if infos > 0 { return tr("Information") }
            return tr("Trafic normal")
        }
    }

    // MARK: Tri et recherche

    /// Les plus graves d'abord ; un incident avant des travaux ; métro, RER, train, tram, puis bus ; par numéro.
    static func worstFirst(_ a: TrafficLine, _ b: TrafficLine) -> Bool {
        if a.level != b.level { return a.level > b.level }
        if a.works != b.works { return !a.works }
        if a.mode != b.mode { return order(a.mode) < order(b.mode) }
        if a.partial != b.partial { return a.partial }
        return a.code.compare(b.code, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }

    private static func order(_ mode: TransitMode) -> Int {
        [TransitMode.metro, .rer, .train, .tram, .cable, .bus, .other].firstIndex(of: mode) ?? 99
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func sameCode(_ a: String, _ b: String) -> Bool { fold(a) == fold(b) }

    static func mode(named word: String) -> TransitMode? {
        switch word {
        case "metro", "m": return .metro
        case "rer": return .rer
        case "train", "transilien", "ligne": return nil
        case "tram", "tramway": return .tram
        case "bus", "noctilien": return .bus
        default: return nil
        }
    }
}

/// Le détail d'une ligne (serveur, « GET /v1/traffic/line ») : ses perturbations, en cours d'abord.
public struct LineTraffic: Decodable, Equatable, Sendable {
    public var updatedAt: Date?
    /// Nil : rien ne concerne la ligne, elle roule normalement.
    public var line: TrafficLine?
    public var disruptions: [TrafficDisruption]

    public init(updatedAt: Date?, line: TrafficLine?, disruptions: [TrafficDisruption]) {
        self.updatedAt = updatedAt
        self.line = line
        self.disruptions = disruptions
    }

    public var current: [TrafficDisruption] { disruptions.filter { $0.isActive && $0.severity != .info } }
    public var upcoming: [TrafficDisruption] { disruptions.filter { !$0.isActive && $0.severity != .info } }
    public var information: [TrafficDisruption] { disruptions.filter { $0.severity == .info } }
}

/// Une perturbation telle que l'annonce Île-de-France Mobilités (la même que sur les comptes des lignes).
public struct TrafficDisruption: Decodable, Equatable, Identifiable, Sendable {
    public enum Severity: String, Sendable {
        case blocked, disrupted, info
    }

    public enum Cause: String, Sendable {
        case works, disruption, information
    }

    public struct Period: Decodable, Equatable, Sendable {
        public var begin: Date
        public var end: Date

        public init(begin: Date, end: Date) {
            self.begin = begin
            self.end = end
        }
    }

    public var id: String
    public var severity: Severity
    public var cause: Cause
    /// Sans le nom de la ligne (« Incident technique - Trafic perturbé »).
    public var title: String
    public var message: String
    public var isActive: Bool
    /// Toute la ligne ; sinon seulement les arrêts nommés.
    public var wholeLine: Bool
    public var stops: [String]
    /// La période en cours puis les suivantes (huit au plus).
    public var periods: [Period]
    public var periodCount: Int
    public var updatedAt: Date?

    public init(id: String, severity: Severity, cause: Cause, title: String, message: String, isActive: Bool, wholeLine: Bool,
                stops: [String] = [], periods: [Period], periodCount: Int? = nil, updatedAt: Date? = nil) {
        self.id = id
        self.severity = severity
        self.cause = cause
        self.title = title
        self.message = message
        self.isActive = isActive
        self.wholeLine = wholeLine
        self.stops = stops
        self.periods = periods
        self.periodCount = periodCount ?? periods.count
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, level, cause, title, fullTitle, message, active, wholeLine, stops, periods, periodCount, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let severityValue = try c.decodeIfPresent(String.self, forKey: .level) ?? ""
        let causeValue = try c.decodeIfPresent(String.self, forKey: .cause) ?? ""
        severity = Severity(rawValue: severityValue) ?? .info
        cause = Cause(rawValue: causeValue) ?? .information
        let short = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        let full = try c.decodeIfPresent(String.self, forKey: .fullTitle) ?? ""
        title = short.isEmpty ? full : short
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        isActive = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        wholeLine = try c.decodeIfPresent(Bool.self, forKey: .wholeLine) ?? true
        stops = try c.decodeIfPresent([String].self, forKey: .stops) ?? []
        periods = try c.decodeIfPresent([Period].self, forKey: .periods) ?? []
        periodCount = try c.decodeIfPresent(Int.self, forKey: .periodCount) ?? periods.count
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// Le niveau pour les couleurs et les pastilles : une information reste « normal », un arrêt fermé n'interrompt
    /// pas la ligne.
    public var level: TrafficLevel {
        switch severity {
        case .blocked: return wholeLine ? .blocked : .disrupted
        case .disrupted: return .disrupted
        case .info: return .normal
        }
    }

    /// Le message sans répéter le titre quand PRIM le met en première ligne.
    public var text: String {
        let lines = message.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let first = lines.first, TrafficLine.fold(first).contains(TrafficLine.fold(title)), !title.isEmpty else { return message }
        return lines.dropFirst().joined(separator: "\n")
    }
}

extension TrafficLevel {
    /// « blocked », « disrupted » ou « normal » (serveur) ; toute autre valeur : normal.
    init(server value: String?) {
        switch value {
        case "blocked": self = .blocked
        case "disrupted": self = .disrupted
        default: self = .normal
        }
    }
}

/// Les textes de l'info trafic : quand une perturbation finit ou commence, ses créneaux.
public enum TrafficFeedText {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var dayFormatters: [String: DateFormatter] = [:]

    /// Jours entre aujourd'hui et cette date, à l'heure de Paris (0 : aujourd'hui, 1 : demain).
    static func dayOffset(_ date: Date, from now: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NavitiaDate.timeZone
        let start = calendar.startOfDay(for: now), day = calendar.startOfDay(for: date)
        return calendar.dateComponents([.day], from: start, to: day).day ?? 0
    }

    /// « sam. 13 déc. » (« Sat 13 Dec » en anglais).
    static func dayName(_ date: Date) -> String {
        let language = L10n.language
        lock.lock()
        defer { lock.unlock() }
        let formatter = dayFormatters[language] ?? {
            let f = DateFormatter()
            f.locale = Locale(identifier: language == "fr" ? "fr_FR" : "en_GB")
            f.timeZone = NavitiaDate.timeZone
            f.setLocalizedDateFormatFromTemplate("EEEdMMM")
            dayFormatters[language] = f
            return f
        }()
        return formatter.string(from: date)
    }

    /// « 22:00 » (aujourd'hui), « demain 5:30 », « sam. 13 déc. 5:30 ».
    public static func moment(_ date: Date, now: Date) -> String {
        let time = LigneFormat.time(date)
        switch dayOffset(date, from: now) {
        case 0: return time
        case 1: return tr("demain %@", time)
        default: return "\(dayName(date)) \(time)"
        }
    }

    /// En cours : « jusqu'à 23:00 », « jusqu'à demain 4:30 » ; à venir : « à partir de 17:00 », « à partir de demain 22:00 ».
    public static func when(_ disruption: TrafficDisruption, now: Date) -> String? {
        if let current = disruption.periods.first(where: { $0.begin <= now && now < $0.end }) {
            return tr("jusqu'à %@", moment(current.end, now: now))
        }
        guard let next = disruption.periods.first(where: { $0.begin > now }) else { return nil }
        return tr("à partir de %@", moment(next.begin, now: now))
    }

    /// Un créneau : « 22:00 → demain 5:30 ».
    public static func range(_ period: TrafficDisruption.Period, now: Date) -> String {
        "\(moment(period.begin, now: now)) → \(moment(period.end, now: now))"
    }

    /// Les arrêts touchés : « Arrêts non desservis : Châtelet, Louvre - Rivoli ».
    public static func stops(_ disruption: TrafficDisruption) -> String? {
        guard !disruption.stops.isEmpty else { return nil }
        let shown = disruption.stops.prefix(12).joined(separator: ", ")
        let more = disruption.stops.count - 12
        let list = more > 0 ? tr("%@ et %@ autres", shown, more) : shown
        return disruption.stops.count == 1 ? tr("Arrêt touché : %@", list) : tr("Arrêts touchés : %@", list)
    }
}

/// Les lignes du voyageur : celles qu'il prend le plus souvent (trajets des trois derniers mois), puis les plus récentes.
public enum MyLines {
    public static func from(_ trips: [TripRecord], now: Date, limit: Int = 8) -> [LineInfo] {
        let since = now.addingTimeInterval(-90 * 86_400)
        var counts: [String: (line: LineInfo, count: Int, last: Date)] = [:]
        for trip in trips where trip.start >= since {
            for line in trip.lines where line.mode != .other && !line.code.isEmpty {
                let key = CommunityReport.lineKey(line)
                let previous = counts[key]
                counts[key] = (previous?.line ?? line, (previous?.count ?? 0) + 1, max(previous?.last ?? .distantPast, trip.start))
            }
        }
        return counts.values
            .sorted { a, b in a.count != b.count ? a.count > b.count : a.last > b.last }
            .prefix(limit)
            .map { $0.line }
    }
}

/// Les liens de l'info trafic vers l'extérieur.
public enum TrafficLinks {
    /// La recherche « en direct » de X (ex-Twitter) sur la ligne : les messages des comptes officiels des lignes et des
    /// voyageurs, les plus récents d'abord.
    public static func liveSearch(for line: LineInfo) -> URL? {
        let code = line.code.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return nil }
        let tag = code.filter { $0.isLetter || $0.isNumber }
        let query: String
        switch line.mode {
        case .metro: query = "#Ligne\(tag) OR \"ligne \(code)\" OR \"métro \(code)\""
        case .rer: query = "#RER\(tag) OR \"RER \(code)\""
        case .train: query = "#Ligne\(tag) OR \"ligne \(code)\" transilien"
        case .tram:
            let name = code.uppercased().hasPrefix("T") ? code : "T\(code)"
            query = "#\(name.filter { $0.isLetter || $0.isNumber }) OR \"tram \(name)\""
        case .bus: query = "\"bus \(code)\" OR \"ligne \(code)\""
        case .cable, .other: query = "\"\(line.displayName)\""
        }
        var components = URLComponents(string: "https://x.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "f", value: "live")]
        return components?.url
    }
}
