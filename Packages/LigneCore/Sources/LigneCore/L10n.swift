import Foundation

/// Les textes de LigneCore dans la langue de l'app. La clé est le texte français (langue de référence), avec %@ à
/// la place de chaque valeur insérée ; la traduction peut les réordonner (%1$@, %2$@). Sans traduction : le français.
func tr(_ key: String, _ values: Any...) -> String {
    let format = L10n.bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    return L10n.fill(format, values.map { "\($0)" })
}

/// La langue des textes de LigneCore. C'est l'app qui la donne, au lancement (`L10n.use(language:)` avec sa propre
/// langue) : LigneCore parle ainsi toujours la langue du reste de l'écran, et pas celle que le système choisirait
/// pour le seul paquet (un iPhone en portugais puis français afficherait sinon l'app en français et ces textes en
/// anglais). Tant que rien n'est dit : le français.
public enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var selected: (language: String, bundle: Bundle?) = ("fr", nil)

    /// « fr », « en », « es », « de » ou « it ».
    public static var language: String {
        lock.lock()
        defer { lock.unlock() }
        return selected.language
    }

    /// La langue avec sa région, pour la voix des annonces et les dates (« fr-FR », « en-GB », « es-ES »…).
    public static var regionalIdentifier: String {
        switch language {
        case "en": return "en-GB"
        case "es": return "es-ES"
        case "de": return "de-DE"
        case "it": return "it-IT"
        default: return "fr-FR"
        }
    }

    /// Le format des dates (noms des jours et des mois) de la langue de l'app.
    public static var locale: Locale { Locale(identifier: regionalIdentifier) }

    /// « en », « en-GB », « es_ES »… : la langue traduite (anglais, espagnol, allemand, italien) ; toute langue
    /// sans traduction : le français.
    public static func use(language: String) {
        let code = String(language.prefix { $0 != "-" && $0 != "_" }).lowercased()
        let bundle = code == "fr" ? nil : lproj(code)
        lock.lock()
        selected = (bundle == nil ? "fr" : code, bundle)
        lock.unlock()
    }

    /// Les traductions de la langue choisie (nil : le français, les clés elles-mêmes).
    static var bundle: Bundle? {
        lock.lock()
        defer { lock.unlock() }
        return selected.bundle
    }

    static func lproj(_ code: String) -> Bundle? {
        Bundle.module.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    /// La traduction dans une langue donnée, quelle que soit celle choisie (tests).
    static func translate(_ key: String, _ values: [String] = [], language: String) -> String {
        guard let bundle = lproj(language) else { return fill(key, values) }
        return fill(bundle.localizedString(forKey: key, value: key, table: nil), values)
    }

    /// Remplace %@ (dans l'ordre), %n$@ (la n-ième valeur) et %% (le signe %).
    static func fill(_ format: String, _ values: [String]) -> String {
        guard format.contains("%") else { return format }
        var result = ""
        var next = 0
        var index = format.startIndex
        while index < format.endIndex {
            let character = format[index]
            guard character == "%" else {
                result.append(character)
                index = format.index(after: index)
                continue
            }
            let rest = format[format.index(after: index)...]
            if rest.hasPrefix("%") {
                result.append("%")
                index = format.index(index, offsetBy: 2)
            } else if rest.hasPrefix("@") {
                result += next < values.count ? values[next] : ""
                next += 1
                index = format.index(index, offsetBy: 2)
            } else if let dollar = rest.firstIndex(of: "$"), let position = Int(rest[rest.startIndex..<dollar]),
                      format[format.index(after: dollar)...].hasPrefix("@") {
                result += position >= 1 && position <= values.count ? values[position - 1] : ""
                index = format.index(dollar, offsetBy: 2)
            } else {
                result.append(character)
                index = format.index(after: index)
            }
        }
        return result
    }
}
