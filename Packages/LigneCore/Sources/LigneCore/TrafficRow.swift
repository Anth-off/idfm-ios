import Foundation

/// Ce qu'une ligne affiche (onglet Trafic, accueil, page d'une ligne, guidage), d'après l'info trafic de toutes les
/// lignes et l'état officiel des lignes.
///
/// L'info trafic passe d'abord : le serveur la relit toutes les deux minutes, elle met un incident avant des travaux et
/// voit les tronçons et les arrêts. L'état officiel ne voit que ce qui touche toute la ligne et peut garder de vieux
/// travaux en tête (RER C, le 4 décembre 2026 : « Saint-Michel » affiché pendant une panne de signalisation). Il ne
/// passe devant que si l'info trafic ne dit rien de la ligne en ce moment, ou s'il la dit interrompue et pas elle.
public struct TrafficRow: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case normal, warning, blocked
    }

    /// « Trafic perturbé », « Travaux en cours », « Arrêts non desservis », « Trafic normal »…
    public var headline: String
    /// Ce qui se passe : le titre de la perturbation, ou les messages de l'état officiel.
    public var details: [String]
    public var tone: Tone
    /// Le niveau retenu : des arrêts fermés seulement, ce n'est pas une ligne perturbée.
    public var level: TrafficLevel

    public init(headline: String, details: [String], tone: Tone, level: TrafficLevel) {
        self.headline = headline
        self.details = details
        self.tone = tone
        self.level = level
    }

    /// L'état officiel, s'il passe avant l'info trafic (sinon nil).
    public static func officialFirst(_ status: LineStatus?, _ found: TrafficLine?) -> LineStatus? {
        guard let status, status.level != .normal else { return nil }
        guard let found, found.isAffectedNow else { return status }
        return status.level == .blocked && found.level != .blocked ? status : nil
    }

    public static func describe(_ line: LineInfo, status: LineStatus?, feed: TrafficFeed?) -> TrafficRow {
        describe(status: status, found: feed?.line(for: line))
    }

    /// Avec la ligne de l'info trafic déjà trouvée (la page d'une ligne a la sienne, plus fraîche).
    public static func describe(status: LineStatus?, found: TrafficLine?) -> TrafficRow {
        if let official = officialFirst(status, found) {
            return TrafficRow(headline: official.level == .blocked ? tr("Trafic interrompu") : tr("Trafic perturbé"),
                              details: official.messages, tone: tone(official.level), level: official.level)
        }
        if let found {
            let details = found.title.map { [capitalized($0)] } ?? []
            if found.level != .normal {
                return TrafficRow(headline: found.summary, details: details, tone: found.works ? .warning : tone(found.level), level: found.level)
            }
            if found.partial {
                return TrafficRow(headline: found.summary, details: details, tone: .warning, level: .normal)
            }
            if found.upcoming > 0 {
                return TrafficRow(headline: tr("Trafic normal"), details: [found.summary], tone: .normal, level: .normal)
            }
        }
        return TrafficRow(headline: tr("Trafic normal"), details: status?.messages ?? [], tone: .normal, level: .normal)
    }

    /// L'état officiel des lignes, chacune avec cette priorité (pastilles de l'accueil, badge de l'onglet, plan B).
    public static func merged(_ statuses: [LineStatus], feed: TrafficFeed?) -> [LineStatus] {
        guard let feed else { return statuses }
        // L'état officiel n'a que le métro, le RER, les trains et les trams : les bus (la plupart des lignes) écartés.
        let rail = TrafficFeed(updatedAt: feed.updatedAt, lines: feed.lines.filter { $0.mode != .bus })
        return statuses.map { status in
            let row = describe(status: status, found: rail.line(for: status.line))
            return LineStatus(line: status.line, level: row.level, messages: row.details)
        }
    }

    /// Pendant le guidage : l'état officiel avec cette priorité, puis les autres lignes perturbées en ce moment d'après
    /// l'info trafic (les bus surtout, absents de l'état officiel).
    public static func journeyStatuses(official: [LineStatus], feed: TrafficFeed?) -> [LineStatus] {
        guard let feed else { return official }
        var matched = Set<String>()
        var statuses = official.map { status in
            let found = feed.line(for: status.line)
            if let found { matched.insert(found.id) }
            let row = describe(status: status, found: found)
            return LineStatus(line: status.line, level: row.level, messages: row.details)
        }
        statuses += feed.lines.filter { $0.level != .normal && !matched.contains($0.id) }.map(\.status)
        return statuses
    }

    private static func tone(_ level: TrafficLevel) -> Tone {
        switch level {
        case .normal: return .normal
        case .disrupted: return .warning
        case .blocked: return .blocked
        }
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
