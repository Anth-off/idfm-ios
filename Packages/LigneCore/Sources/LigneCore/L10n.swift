import Foundation

/// Les textes de LigneCore dans la langue de l'app. La clé est le texte français (langue de référence), avec %@ à
/// la place de chaque valeur insérée ; la traduction peut les réordonner (%1$@, %2$@). Sans traduction : le français.
func tr(_ key: String, _ values: Any...) -> String {
    L10n.text(key, values.map { "\($0)" }, spoken: false)
}

/// Une phrase dite à voix haute : en français fun, une de ses variantes tirée au sort (l'écran, lui, garde la première).
func trSpoken(_ key: String, _ values: Any...) -> String {
    L10n.text(key, values.map { "\($0)" }, spoken: true)
}

/// Un message envoyé à quelqu'un d'autre (SMS aux proches) : dans la langue de l'app, mais jamais en français fun.
func trShared(_ key: String, _ values: Any...) -> String {
    L10n.text(key, values.map { "\($0)" }, spoken: false, fun: false)
}

/// La langue des textes de LigneCore. C'est l'app qui la donne, au lancement (`L10n.use(language:)` avec sa propre
/// langue) : LigneCore parle ainsi toujours la langue du reste de l'écran, et pas celle que le système choisirait
/// pour le seul paquet (un iPhone en portugais puis français afficherait sinon l'app en français et ces textes en
/// anglais). Tant que rien n'est dit : le français.
public enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var selected: (language: String, bundle: Bundle?, fun: Bool) = ("fr", nil, false)
    nonisolated(unsafe) private static var seed = UInt64.random(in: .min ... .max)

    /// La langue « Français fun » de l'app : son dossier de traductions (Ligne/fr-AQ.lproj), que seul le réglage
    /// Langue de l'app choisit. Vérifié par une sonde en CI : iOS ne la prend que demandée ; un iPhone en français
    /// (France, Belgique, Canada, Suisse, Luxembourg) garde le français normal. Réglages iOS l'appelle « français
    /// (Antarctique) ».
    public static let funIdentifier = "fr-AQ"

    /// Français fun : tutoiement, vannes, annonces vocales qui chambrent.
    public static var isFun: Bool {
        lock.lock()
        defer { lock.unlock() }
        return selected.fun
    }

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
        let fun = isFunIdentifier(language)
        let code = String(language.prefix { $0 != "-" && $0 != "_" }).lowercased()
        let bundle = code == "fr" || fun ? nil : lproj(code)
        lock.lock()
        selected = (bundle == nil ? "fr" : code, bundle, fun)
        lock.unlock()
    }

    /// « fr-AQ », « fr_AQ » (ou « fun ») : le français fun.
    public static func isFunIdentifier(_ identifier: String) -> Bool {
        let id = identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        return id == funIdentifier.lowercased() || id == "fun"
    }

    /// Une phrase de l'app dite à voix haute : une de ses variantes fun (séparées par « ‖ »), tirée au sort ; une
    /// phrase sans variante, telle quelle.
    public static func spokenVariant(_ text: String) -> String {
        guard text.contains(FunFrench.separator) else { return text }
        let variants = text.components(separatedBy: FunFrench.separator)
        return variants[pick(variants.count, for: text)]
    }

    /// Toutes les variantes d'une phrase de l'app (séparées par « ‖ ») ; une phrase sans variante : elle seule.
    public static func spokenVariants(_ text: String) -> [String] {
        text.components(separatedBy: FunFrench.separator)
    }

    /// Le tirage au sort des variantes dites à voix haute : toujours le même pour une même phrase tant que la graine
    /// ne change pas, si bien que les annonces préparées en ligne au départ d'un trajet (voix naturelles, pour les
    /// avoir sous terre) sont bien celles qui seront dites. L'app en tire une nouvelle à chaque trajet.
    public static var spokenSeed: UInt64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return seed
        }
        set {
            lock.lock()
            seed = newValue
            lock.unlock()
        }
    }

    /// L'indice de la variante (parmi `count`) de cette phrase, d'après la graine.
    static func pick(_ count: Int, for text: String) -> Int {
        guard count > 1 else { return 0 }
        // FNV-1a, puis un brassage final : une graine voisine donne un tout autre tirage.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ spokenSeed
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        hash = hash &* 0xc4ce_b9fe_1a85_ec53
        hash ^= hash >> 33
        return Int(hash % UInt64(count))
    }

    /// Le texte d'une clé dans la langue choisie, valeurs insérées. `spoken` : une variante fun tirée au sort ;
    /// `fun` faux : jamais le français fun (message pour quelqu'un d'autre).
    static func text(_ key: String, _ values: [String], spoken: Bool, fun allowsFun: Bool = true) -> String {
        if allowsFun, isFun, let fun = FunFrench.texts[key] {
            let variants = fun.components(separatedBy: FunFrench.separator)
            let chosen = spoken ? variants[pick(variants.count, for: ([key] + values).joined(separator: "\u{1F}"))] : variants[0]
            return fill(chosen, values)
        }
        let format = bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
        return fill(format, values)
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
