import Foundation

/// Textes affichés à l'écran, en français.
public enum LigneFormat {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = NavitiaDate.timeZone
        f.dateFormat = "H:mm"
        return f
    }()

    private static let lock = NSLock()

    /// "8:38"
    public static func time(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return timeFormatter.string(from: date)
    }

    /// Nombre de minutes arrondi au plus proche, jamais négatif.
    public static func minutes(_ seconds: TimeInterval) -> Int {
        max(0, Int((seconds / 60).rounded()))
    }

    /// "34 min", "1 h 05".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = minutes(seconds)
        if total < 60 { return tr("%@ min", total) }
        return String(format: "%d h %02d", total / 60, total % 60)
    }

    /// Temps restant avant un départ : "à quai", "1 min", "12 min".
    public static func countdown(to date: Date, from now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 45 { return tr("à quai") }
        return tr("%@ min", max(1, minutes(seconds)))
    }

    /// "2,55 €" (« €2.55 » en anglais).
    public static func fare(cents: Int) -> String {
        let euros = cents / 100
        let rest = cents % 100
        if L10n.language == "en" { return String(format: "€%d.%02d", euros, rest) }
        return String(format: "%d,%02d €", euros, rest)
    }

    /// "1 arrêt", "4 arrêts"
    public static func stops(_ count: Int) -> String {
        count <= 1 ? tr("%@ arrêt", count) : tr("%@ arrêts", count)
    }

    /// "Tout à pied", "1 correspondance", "2 correspondances"
    public static func transfers(_ count: Int, hasTransit: Bool) -> String {
        if !hasTransit { return tr("Tout à pied") }
        switch count {
        case 0: return tr("Direct")
        case 1: return tr("1 correspondance")
        default: return tr("%@ correspondances", count)
        }
    }

    /// Nom d'arrêt sans la commune : "Havre-Caumartin (Paris)" → "Havre-Caumartin".
    public static func shortName(_ name: String) -> String {
        guard let range = name.range(of: " (", options: .backwards), name.hasSuffix(")") else { return name }
        return String(name[..<range.lowerBound])
    }

    /// Le repère de l'arrêt dans une gare routière, écrit sur son poteau : "Gare Routière (C4)" → "C4". Pas une
    /// commune ("Mairie (Paris)") : une ou deux majuscules et un numéro, ou un numéro et une lettre. `shortName` le
    /// retirait avec la commune : on lisait « Quai », sans savoir lequel des poteaux de la gare routière chercher.
    public static func stopCode(_ name: String) -> String? {
        guard let range = name.range(of: " (", options: .backwards), name.hasSuffix(")") else { return nil }
        let code = name[range.upperBound..<name.index(before: name.endIndex)].trimmingCharacters(in: .whitespaces)
        guard code.range(of: "^([A-Z]{1,2}[0-9]{0,2}|[0-9]{1,2}[A-Z]?)$", options: .regularExpression) != nil else { return nil }
        return code
    }
}

/// Peut-on attraper ce train vu le temps de marche restant ?
public enum Catchability: Equatable, Sendable {
    case tooTight
    case yours(marginMinutes: Int)
    case later

    public static func classify(_ departures: [Departure], readyAt: Date) -> [Catchability] {
        var foundYours = false
        return departures.map { departure in
            let margin = departure.time.timeIntervalSince(readyAt)
            if margin < 0 { return .tooTight }
            if !foundYours {
                foundYours = true
                return .yours(marginMinutes: LigneFormat.minutes(margin))
            }
            return .later
        }
    }
}
