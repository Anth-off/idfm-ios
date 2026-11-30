import Foundation

/// Les textes de LigneCore dans la langue de l'iPhone. La clé est le texte français (langue de référence), avec %@ à
/// la place de chaque valeur insérée ; la traduction peut les réordonner (%1$@, %2$@). Sans traduction : le français.
func tr(_ key: String, _ values: Any...) -> String {
    let format = NSLocalizedString(key, tableName: nil, bundle: .module, value: key, comment: "")
    return L10n.fill(format, values.map { "\($0)" })
}

enum L10n {
    /// Les textes anglais de LigneCore (tests).
    static var englishBundle: Bundle? {
        Bundle.module.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
    }

    /// La traduction dans une langue donnée, quelle que soit celle de l'appareil (tests).
    static func translate(_ key: String, _ values: [String] = [], language: String) -> String {
        guard let path = Bundle.module.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else {
            return fill(key, values)
        }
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
