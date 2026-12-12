import Foundation

/// La pertinence d'un lieu pour une recherche, mot à mot, comme une app de cartes : « kart arena » trouve « Kartarena »,
/// « st lazare » « Saint-Lazare », « chatlet » « Châtelet » ; le lieu qui correspond à toute la recherche passe devant
/// celui qui n'en partage qu'un mot, même un peu plus près.
enum PlaceRanking {
    // MARK: Mots

    /// Les petits mots qui ne disent rien du lieu (« Val d'Ornelle » se cherche par « val » et « ornelle »).
    static let stopWords: Set<String> = [
        "de", "du", "des", "d", "la", "le", "les", "l", "a", "au", "aux", "et", "en", "sur", "sous", "un", "une",
        "the", "of", "and",
    ]

    /// Ce qu'on tape devant ou après le nom d'une gare ou d'un arrêt (« gare val fleuri », « métro châtelet ») : une
    /// gare ou un arrêt y répond, même si son nom ne le dit pas.
    static let transitWords: Set<String> = ["gare", "station", "arret", "rer", "metro", "tram", "tramway", "bus", "train", "transilien"]

    /// Abréviations courantes, ramenées au mot entier des deux côtés.
    static let synonyms: [String: String] = [
        "st": "saint", "ste": "sainte", "bd": "boulevard", "bld": "boulevard", "boul": "boulevard",
        "av": "avenue", "ave": "avenue", "pl": "place", "pte": "porte", "fg": "faubourg", "fbg": "faubourg",
        "mt": "mont", "rte": "route", "ctre": "centre", "gd": "grand", "gde": "grande", "chu": "hopital",
    ]

    /// Fins de mot qui ne changent pas le lieu (pluriel, féminin) : « parcs » pour « parc ».
    static let inflections: Set<String> = ["s", "x", "e", "es"]

    /// Les mots d'un texte : sans accents, majuscules ni ponctuation (« Val d’Ornelle » → val, d, ornelle).
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "fr_FR"))
        var words: [String] = []
        var current = ""
        func flush() {
            guard !current.isEmpty else { return }
            words.append(synonyms[current] ?? current)
            current = ""
        }
        for scalar in folded.unicodeScalars {
            switch scalar {
            case "œ", "Œ": current += "oe"
            case "æ", "Æ": current += "ae"
            case "ß": current += "ss"
            default:
                if CharacterSet.alphanumerics.contains(scalar) {
                    current.unicodeScalars.append(scalar)
                } else {
                    flush()
                    if scalar == "&" { words.append("et") }
                }
            }
        }
        flush()
        return words
    }

    /// Les mots qui comptent ; tous s'il n'y a que des petits mots.
    static func contentWords(_ words: [String]) -> [String] {
        let content = words.filter { !stopWords.contains($0) }
        return content.isEmpty ? words : content
    }

    // MARK: Mot à mot

    /// À quel point un mot de la recherche se retrouve dans un mot du lieu, de 0 à 1. `typing` : le dernier mot,
    /// peut-être pas fini (« monop » pour « Monoprix ») ; avant lui, un mot est fini : « kart » n'est pas « Karting ».
    static func wordScore(_ q: String, _ w: String, typing: Bool) -> Double {
        if q == w { return 1 }
        guard !q.isEmpty, !w.isEmpty else { return 0 }
        if q.allSatisfy(\.isNumber) {
            // Un numéro : le même (« 12 », « 12bis »), ou le début d'un numéro en cours de frappe.
            if w.hasPrefix(q), w.dropFirst(q.count).allSatisfy(\.isLetter) { return 0.85 }
            return typing && w.hasPrefix(q) ? 0.5 : 0
        }
        if w.allSatisfy(\.isNumber) { return 0 }
        if w.hasPrefix(q) {
            if typing { return 0.9 }
            return inflections.contains(String(w.dropFirst(q.count))) ? 0.85 : 0.4
        }
        if w.count >= 3, q.hasPrefix(w), inflections.contains(String(q.dropFirst(w.count))) { return 0.85 }
        if q.count >= 4, w.count >= 3 {
            // Une faute de frappe (« chatlet ») : presque le mot ; deux fautes, ou un mot court, un peu moins.
            let limit = q.count >= 8 ? 2 : 1
            let distance = editDistance(q, w, limit: limit)
            if distance <= limit { return distance <= 1 && q.count >= 5 ? 0.85 : 0.75 }
            // Une faute dans le début d'un mot pas encore fini (« monporix » pour « Monoprix »).
            if typing, w.count > q.count, editDistance(q, String(w.prefix(q.count)), limit: 1) <= 1 { return 0.7 }
        }
        return 0
    }

    /// Distance d'édition (insertions, suppressions, remplacements, deux lettres inversées), arrêtée au-delà de `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > limit { return limit + 1 }
        if x.isEmpty || y.isEmpty { return max(x.count, y.count) }
        var before = [Int](repeating: 0, count: y.count + 1)
        var previous = Array(0...y.count)
        var row = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            row[0] = i
            var best = row[0]
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { value = min(value, before[j - 2] + 1) }
                row[j] = value
                best = min(best, value)
            }
            if best > limit { return limit + 1 }
            (before, previous, row) = (previous, row, before)
        }
        return previous[y.count]
    }

    /// Pour chaque mot de la recherche, son meilleur score dans le lieu ; pour chaque mot du lieu, à quel point la
    /// recherche l'explique. Les mots collés comptent : « kart arena » ↔ « Kartarena », « kartarena » ↔ « Kart Arena ».
    static func match(_ query: [String], _ name: [String], lastIsTyping: Bool) -> (query: [Double], name: [Double]) {
        var q = [Double](repeating: 0, count: query.count)
        var n = [Double](repeating: 0, count: name.count)
        for (i, word) in query.enumerated() {
            let typing = lastIsTyping && i == query.count - 1
            for (k, candidate) in name.enumerated() {
                let s = wordScore(word, candidate, typing: typing)
                q[i] = max(q[i], s)
                n[k] = max(n[k], s)
            }
        }
        // Plusieurs mots de la recherche pour un mot du lieu.
        for i in query.indices {
            var joined = query[i]
            for j in (i + 1)..<min(query.count, i + 4) {
                joined += query[j]
                let typing = lastIsTyping && j == query.count - 1
                for (k, candidate) in name.enumerated() {
                    let s = joinedScore(joined, candidate, typing: typing)
                    guard s > 0 else { continue }
                    for t in i...j { q[t] = max(q[t], s) }
                    n[k] = max(n[k], s)
                }
            }
        }
        // Un mot de la recherche pour plusieurs mots du lieu.
        for k in name.indices {
            var joined = name[k]
            for l in (k + 1)..<min(name.count, k + 4) {
                joined += name[l]
                for (i, word) in query.enumerated() where word.count > name[k].count {
                    let typing = lastIsTyping && i == query.count - 1
                    let s = word == joined ? 1 : (typing && joined.hasPrefix(word) ? 0.9 : (word.count >= 8 && editDistance(word, joined, limit: 1) <= 1 ? 0.85 : 0))
                    guard s > 0 else { continue }
                    q[i] = max(q[i], s)
                    for t in k...l { n[t] = max(n[t], s) }
                }
            }
        }
        return (q, n)
    }

    private static func joinedScore(_ joined: String, _ candidate: String, typing: Bool) -> Double {
        if joined == candidate { return 1 }
        if typing, candidate.hasPrefix(joined) { return 0.9 }
        // Une faute dans des mots collés assez longs (« kart arene » pour « Kartarena ») : comme dans un seul mot.
        if joined.count >= 8, editDistance(joined, candidate, limit: 1) <= 1 { return 0.85 }
        return 0
    }
}

/// Une recherche découpée en mots.
struct SearchQuery {
    /// Les mots qui comptent.
    let words: [String]
    /// Un dernier petit mot en cours de frappe, qui peut commencer un vrai mot (« gare de l » → Lyon, l'Est).
    let trailing: String?
    /// Le premier mot qui nomme le lieu : « val » dans « gare val fleuri ».
    let lead: Int
    /// Les mots qui disent seulement « une gare, un arrêt » (« gare », « rer »…), à côté d'un vrai nom.
    let transit: [Bool]

    init(_ text: String) {
        let all = PlaceRanking.words(text)
        let content = all.filter { !PlaceRanking.stopWords.contains($0) }
        if content.isEmpty {
            words = all
            trailing = nil
        } else {
            words = content
            trailing = all.last.flatMap { PlaceRanking.stopWords.contains($0) ? $0 : nil }
        }
        let kinds = words.map { PlaceRanking.transitWords.contains($0) }
        transit = kinds.contains(false) ? kinds : kinds.map { _ in false }
        lead = transit.firstIndex(of: false) ?? 0
    }

    var isEmpty: Bool { words.isEmpty }
}
