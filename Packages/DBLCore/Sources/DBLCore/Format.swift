import Foundation

/// Formats français : « 1 h 05 », « 42 min », « 94 % », « Lundi 30 novembre ».
public enum Fmt {
    static let nbsp = "\u{00A0}"
    static let narrowNbsp = "\u{202F}"
    static let locale = Locale(identifier: "fr_FR")

    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)\(nbsp)s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes)\(nbsp)min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)\(nbsp)h" : "\(hours)\(nbsp)h\(nbsp)\(String(format: "%02d", rest))"
    }

    /// « 1 234 » : nombre entier avec espace fine entre les milliers.
    public static func number(_ value: Int) -> String {
        let digits = String(abs(value))
        var groups: [String] = []
        var end = digits.endIndex
        while end > digits.startIndex {
            let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
            groups.insert(String(digits[start..<end]), at: 0)
            end = start
        }
        return (value < 0 ? "-" : "") + groups.joined(separator: narrowNbsp)
    }

    /// « 168 » colis par heure, arrondi.
    public static func rate(_ value: Double) -> String {
        number(Int(value.rounded()))
    }

    /// Minutes arrondies, pour les graphiques et les exports.
    public static func minutes(_ seconds: TimeInterval) -> Double {
        (seconds / 60 * 10).rounded() / 10
    }

    public static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))\(narrowNbsp)%"
    }

    public static func clock(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// « Lundi 30 novembre » (l'année si ce n'est pas celle de `now`).
    public static func dayTitle(_ date: Date, calendar: Calendar, now: Date? = nil) -> String {
        let sameYear = now.map { calendar.component(.year, from: $0) == calendar.component(.year, from: date) } ?? true
        let text = format(date, sameYear ? "EEEE d MMMM" : "EEEE d MMMM yyyy", calendar: calendar)
        return capitalized(text)
    }

    /// « Aujourd'hui », « Hier », sinon le jour complet.
    public static func relativeDay(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if day == today { return "Aujourd'hui" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday { return "Hier" }
        return dayTitle(date, calendar: calendar, now: now)
    }

    /// « lun. 30/11 »
    public static func shortDay(_ date: Date, calendar: Calendar) -> String {
        format(date, "EEE dd/MM", calendar: calendar)
    }

    /// « 30/11/2026 »
    public static func numericDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%02d/%02d/%04d", c.day ?? 0, c.month ?? 0, c.year ?? 0)
    }

    /// « il y a 12 min », « il y a 1 h 05 », « à l'instant ».
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "à l'instant" }
        return "il y a \(duration(seconds))"
    }

    /// 1 → « 1er », 2 → « 2e ».
    public static func ordinal(_ n: Int) -> String {
        n == 1 ? "1er" : "\(n)e"
    }

    public static func plural(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n > 1 ? plural : singular)"
    }

    /// « coiffes » (minuscule, sauf sigles comme « ID Pack »).
    public static func lowercasedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, trimmed.count > 1 else { return trimmed }
        let second = trimmed[trimmed.index(after: trimmed.startIndex)]
        if first.isUppercase && second.isUppercase { return trimmed }
        return first.lowercased() + trimmed.dropFirst()
    }

    /// « de papier », « d'étiquettes ».
    public static func ofNoun(_ name: String) -> String {
        let noun = lowercasedName(name)
        guard let first = noun.lowercased().first else { return "de \(noun)" }
        return "aeiouyhàâéèêëîïôûü".contains(first) ? "d'\(noun)" : "de \(noun)"
    }

    /// 1 = lundi … 7 = dimanche.
    public static func mondayBasedWeekday(_ date: Date, calendar: Calendar) -> Int {
        let weekday = calendar.component(.weekday, from: date) // 1 = dimanche
        return weekday == 1 ? 7 : weekday - 1
    }

    public static func weekdayName(_ mondayBased: Int) -> String {
        let names = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]
        return names[max(1, min(7, mondayBased)) - 1]
    }

    public static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let cached = formatters[pattern] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateFormat = pattern
            formatters[pattern] = formatter
        }
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: date)
    }
}
