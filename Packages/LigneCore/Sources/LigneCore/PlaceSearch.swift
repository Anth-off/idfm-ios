import Foundation

/// Résultats d'une recherche de lieu, comme dans une app de cartes : un seul classement des gares et arrêts (PRIM),
/// des lieux (Plans d'Apple et PRIM) et des adresses, du plus pertinent au moins pertinent. Une enseigne ou une
/// catégorie (« Monoprix », « pharmacie ») donne les plus proches d'abord.
public struct PlaceResults: Equatable, Sendable {
    public enum Group: String, Sendable {
        /// Le lieu qui correspond nettement mieux que les autres à la recherche.
        case best
        /// Des lieux de même nom ou de même catégorie, du plus proche au plus loin.
        case nearest
        /// Des lieux à peu près aussi pertinents les uns que les autres.
        case results
        /// Ce qui vient après le meilleur résultat ou les plus proches.
        case others
        /// Rien ne correspond vraiment : ce qui s'en approche le plus.
        case approximate
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var group: Group
        public var places: [Place]
        /// Pour `nearest` : le lieu nommé dans la recherche autour duquel les autres sont classés (« monoprix bastille »).
        public var near: Place?
        public var id: String { group.rawValue }

        public init(group: Group, places: [Place], near: Place? = nil) {
            self.group = group
            self.places = places
            self.near = near
        }
    }

    public var sections: [Section] = []

    public init() {}

    public var isEmpty: Bool { sections.allSatisfy { $0.places.isEmpty } }
    /// Tous les lieux, dans l'ordre d'affichage.
    public var places: [Place] { sections.flatMap(\.places) }
    public func section(_ group: Group) -> Section? { sections.first { $0.group == group } }
}

public enum PlaceSearch {
    public static let parisCenter = Coordinate(latitude: 48.8566, longitude: 2.3522)

    /// L'Île-de-France à grands traits : au-delà, PRIM ne fait pas d'itinéraire.
    public static func isInIleDeFrance(_ c: Coordinate) -> Bool {
        (48.10...49.25).contains(c.latitude) && (1.40...3.60).contains(c.longitude)
    }

    /// Ce qu'on cherche par son nom commun : Plans d'Apple trouve les lieux eux-mêmes (« Westfield Les 4 Temps » pour
    /// « centre commercial »), sans que leur nom contienne la recherche. Les plus proches d'abord.
    static let categories: [[String]] = [
        ["centre", "commercial"], ["supermarche"], ["hypermarche"], ["epicerie"], ["superette"], ["pharmacie"],
        ["restaurant"], ["cafe"], ["bar"], ["boulangerie"], ["patisserie"], ["hopital"], ["clinique"], ["urgences"],
        ["medecin"], ["dentiste"], ["parc"], ["jardin"], ["musee"], ["cinema"], ["hotel"], ["salle", "sport"],
        ["piscine"], ["banque"], ["distributeur"], ["poste"], ["police"], ["commissariat"], ["parking"],
        ["station", "service"], ["essence"], ["magasin"], ["boutique"], ["fast", "food"], ["pizzeria"], ["laverie"],
        ["coiffeur"], ["librairie"], ["bibliotheque"], ["theatre"], ["stade"], ["ecole"], ["universite"],
        ["shopping"], ["mall"], ["supermarket"], ["pharmacy"], ["hospital"], ["museum"],
    ]

    /// Fusionne et classe les résultats de PRIM (`transit` : gares, arrêts, adresses, villes, quelques lieux), de Plans
    /// (`nearby` : commerces, centres commerciaux, adresses) et les lieux déjà choisis (`saved` : récents, favoris).
    /// `around` : vous, ou l'endroit autour duquel on cherche ; les distances se comptent depuis là.
    public static func merge(query: String, transit: [Place], nearby: [Place], around: Coordinate?, saved: [Place] = []) -> PlaceResults {
        let search = SearchQuery(query)
        guard !search.isEmpty else { return PlaceResults() }
        var candidates = collect(transit: transit, nearby: nearby, saved: saved, query: search)
        guard !candidates.isEmpty else { return PlaceResults() }
        score(&candidates, query: search)
        for k in candidates.indices {
            candidates[k].key = candidates[k].baseKey - distancePenalty(candidates[k].place, from: around)
        }

        let strong = candidates.filter { $0.tier == .strong }
        let good = candidates.filter { $0.tier == .good }
        let main = sorted(strong.isEmpty ? good : strong)

        if let category = categorySections(candidates, main: main, query: search, around: around) {
            return category
        }

        var results = PlaceResults()
        guard !main.isEmpty else {
            // Rien ne répond à toute la recherche : ce qui s'en approche, puis ce que Plans a compris sans que le nom le
            // dise (un sigle, un surnom), dans son ordre. Plutôt que rien.
            let partial = candidates.filter { $0.tier == .partial }
            let near = sorted(partial.isEmpty ? candidates.filter { $0.tier == .weak } : partial)
            let understood = candidates.filter { $0.source == .maps && $0.coverage == 0 }
            let places = (near + understood).prefix(8).map(\.place)
            if !places.isEmpty { results.sections = [.init(group: .approximate, places: places)] }
            return results
        }
        // Après le meilleur : les autres qui répondent à toute la recherche ; sans eux, ceux qui y répondent en partie.
        let extra = strong.isEmpty ? sorted(candidates.filter { $0.tier == .partial }).prefix(5).map { $0 } : []

        if let chain = chainSections(main, query: search, candidates: candidates, around: around) {
            results.sections = chain
            if !extra.isEmpty {
                if let k = results.sections.firstIndex(where: { $0.group == .others }) {
                    results.sections[k].places += extra.map(\.place)
                } else {
                    results.sections.append(.init(group: .others, places: extra.map(\.place)))
                }
            }
            return results
        }

        let rest = Array(main.dropFirst().prefix(14)) + extra
        if main.count >= 2, main[0].tier == .strong, main[0].key - main[1].key >= 0.05 || main[0].exact && !main[1].exact {
            results.sections = [.init(group: .best, places: [main[0].place])]
            if !rest.isEmpty { results.sections.append(.init(group: .others, places: rest.map(\.place))) }
        } else if extra.isEmpty {
            results.sections = [.init(group: .results, places: main.prefix(15).map(\.place))]
        } else {
            results.sections = [.init(group: .results, places: main.prefix(15).map(\.place)),
                                .init(group: .others, places: extra.map(\.place))]
        }
        return results
    }

    /// Le premier mot de la recherche se retrouve dans ce nom (« kart arena » dans « Kartarena ») : pour savoir s'il
    /// faut chercher plus loin.
    public static func nameMatches(_ name: String, query: String) -> Bool {
        let search = SearchQuery(query)
        guard !search.isEmpty else { return false }
        let words = PlaceRanking.contentWords(PlaceRanking.words(splitName(name).name))
        return PlaceRanking.match(search.words, words, lastIsTyping: search.trailing == nil).query[search.lead] >= 0.85
    }

    public static func distance(_ place: Place, from point: Coordinate?) -> Double? {
        guard let point, let c = place.coordinate else { return nil }
        return c.distance(to: point)
    }

    // MARK: Mots mis en valeur

    /// Un morceau du nom d'un lieu, mis en valeur s'il répond à la recherche.
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var matched: Bool

        public init(_ text: String, matched: Bool) {
            self.text = text
            self.matched = matched
        }
    }

    /// Le nom découpé en morceaux, les mots trouvés mis en valeur (« **Kartarena** », « Parking relais **Val Fleuri** »… au mot près).
    public static func highlights(in name: String, query: String) -> [Segment] {
        let search = SearchQuery(query)
        var segments: [Segment] = []
        func append(_ text: String, _ matched: Bool) {
            guard !text.isEmpty else { return }
            if let last = segments.last, last.matched == matched {
                segments[segments.count - 1].text += text
            } else {
                segments.append(Segment(text, matched: matched))
            }
        }
        var word = "", separator = ""
        func flushWord() {
            guard !word.isEmpty else { return }
            append(separator, false)
            separator = ""
            append(word, !search.isEmpty && isFound(word, in: search))
            word = ""
        }
        for character in name {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                flushWord()
                separator.append(character)
            }
        }
        flushWord()
        append(separator, false)
        return segments
    }

    private static func isFound(_ word: String, in search: SearchQuery) -> Bool {
        let words = PlaceRanking.words(word)
        guard let folded = words.first, !PlaceRanking.stopWords.contains(folded) || words.count > 1 else {
            // Un petit mot (« de », « l' ») : seulement s'il est le mot en cours de frappe.
            guard let trailing = search.trailing, let folded = words.first else { return false }
            return folded.hasPrefix(trailing)
        }
        let typing = search.trailing == nil
        let (query, _) = PlaceRanking.match(search.words, PlaceRanking.contentWords(words), lastIsTyping: typing)
        if query.contains(where: { $0 >= 0.7 }) { return true }
        // Plusieurs mots de la recherche collés dans ce mot (« kart arena » → « Kartarena »).
        return PlaceRanking.match(search.words, [words.joined()], lastIsTyping: typing).query.contains { $0 >= 0.7 }
    }

    // MARK: Candidats

    struct Candidate {
        enum Source { case transit, maps, saved }
        enum Tier: Int { case strong, good, partial, weak, none }

        var place: Place
        var source: Source
        /// Place dans sa source, de 0 (premier) à 1 (dernier) : l'avis de PRIM ou de Plans sur la pertinence.
        var rank: Double
        var saved = false
        /// Par mot de la recherche : son meilleur score dans le nom seul, puis dans tout ce qu'on sait du lieu.
        var inName: [Double] = []
        var found: [Double] = []
        /// À quel point la recherche explique le nom (« Kartarena » : tout ; « Parking relais Val Fleuri » : en partie).
        var nameCoverage = 0.0
        var trailing = 0.0
        var coverage = 0.0
        var relevance = 0.0
        var exact = false
        var tier: Tier = .none
        var baseKey = 0.0
        var key = 0.0
        /// Le premier mot qui nomme le lieu, dans le nom seul.
        var first = 0.0
    }

    /// Les candidats sans doublon : une gare que Plans connaît aussi reste celle de PRIM (elle mène aux bons quais),
    /// un commerce reste celui de Plans (nom et catégorie plus justes).
    private static func collect(transit: [Place], nearby: [Place], saved: [Place], query: SearchQuery) -> [Candidate] {
        var list: [Candidate] = []
        let stations = transit.filter { $0.kind == .stopArea }
        for (k, place) in transit.enumerated() {
            if place.kind == .stopPoint, stations.contains(where: { isSame(place, $0, within: 300) }) { continue }
            if list.contains(where: { $0.place.id == place.id }) { continue }
            list.append(Candidate(place: place, source: .transit, rank: rank(k, of: transit.count)))
        }
        for (k, place) in nearby.enumerated() {
            if list.contains(where: { $0.place.id == place.id }) { continue }
            let duplicate = list.contains { other in
                switch other.place.kind {
                case .stopArea, .stopPoint: return isSame(place, other.place, within: 300)
                case .address: return place.kind == .address && isSame(place, other.place, within: 60)
                default: return false
                }
            }
            if duplicate { continue }
            // Un lieu de PRIM que Plans connaît aussi : celui de Plans.
            list.removeAll { $0.source == .transit && $0.place.kind == .poi && isSame($0.place, place, within: 150) }
            list.append(Candidate(place: place, source: .maps, rank: rank(k, of: nearby.count)))
        }
        for place in saved {
            if let k = list.firstIndex(where: { $0.place.id == place.id || isSame($0.place, place, within: 150) }) {
                list[k].saved = true
            } else {
                var candidate = Candidate(place: place, source: .saved, rank: 0)
                candidate.saved = true
                list.append(candidate)
            }
        }
        return list
    }

    private static func rank(_ index: Int, of count: Int) -> Double {
        count > 1 ? Double(index) / Double(count - 1) : 0
    }

    private static func score(_ candidates: inout [Candidate], query: SearchQuery) {
        let typing = query.trailing == nil
        for k in candidates.indices {
            let (name, extra) = splitName(candidates[k].place.name)
            let nameWords = PlaceRanking.contentWords(PlaceRanking.words(name))
            let labelWords = PlaceRanking.contentWords(PlaceRanking.words(candidates[k].place.label + " " + extra))
            let inName = PlaceRanking.match(query.words, nameWords, lastIsTyping: typing)
            let inLabel = PlaceRanking.match(query.words, labelWords, lastIsTyping: typing).query
            candidates[k].inName = inName.query
            candidates[k].first = inName.query[query.lead]
            candidates[k].found = zip(inName.query, inLabel).map { max($0, 0.9 * $1) }
            if [.stopArea, .stopPoint].contains(candidates[k].place.kind) {
                for i in query.words.indices where query.transit[i] { candidates[k].found[i] = max(candidates[k].found[i], 0.9) }
            }
            candidates[k].nameCoverage = inName.name.isEmpty ? 0 : inName.name.reduce(0, +) / Double(inName.name.count)
            if let trailing = query.trailing {
                candidates[k].trailing = PlaceRanking.words(name).map { $0 == trailing ? 1 : ($0.hasPrefix(trailing) ? 0.9 : 0) }.max() ?? 0
            }
        }
        // Le quartier : « val fleuri » n'est pas dans l'adresse de Kartarena, mais les lieux voisins s'appellent
        // « … Val Fleuri ». Seulement pour un lieu dont le nom répond déjà au début de la recherche.
        let named = candidates
        for k in candidates.indices where candidates[k].first >= 0.85 {
            guard let here = candidates[k].place.coordinate else { continue }
            let neighbours = named.filter { other in
                other.place.id != candidates[k].place.id && (other.place.coordinate.map { $0.distance(to: here) <= 2_500 } ?? false)
            }
            for i in query.words.indices where candidates[k].found[i] < 0.5 {
                let around = neighbours.filter { $0.inName[i] >= 0.85 }
                guard !around.isEmpty else { continue }
                candidates[k].found[i] = 0.8
                // Le petit mot en cours de frappe après ce mot du quartier (« kart arena val d » : le « d » de « Val d'Ornelle »).
                if i == query.words.count - 1, candidates[k].trailing == 0, around.contains(where: { $0.trailing > 0 }) {
                    candidates[k].trailing = 0.8
                }
            }
        }
        let withTrailing = candidates.contains { $0.trailing > 0 }
        let count = Double(query.words.count) + (withTrailing ? 1 : 0)
        for k in candidates.indices {
            var c = candidates[k]
            c.coverage = (c.found.reduce(0, +) + (withTrailing ? c.trailing : 0)) / count
            c.relevance = 0.55 * c.coverage + 0.3 * c.nameCoverage + 0.15 * c.first
            c.exact = c.nameCoverage >= 0.95 && c.coverage >= 0.85 && c.first >= 0.85
            c.tier = c.coverage >= 0.85 && c.first >= 0.85 ? .strong
                : (c.coverage >= 0.85 || (c.first >= 0.85 && c.coverage >= 0.5)) ? .good
                : c.coverage >= 0.5 ? .partial
                : c.coverage > 0 ? .weak : .none
            c.baseKey = c.relevance + (c.exact ? 0.05 : 0) + (c.saved ? 0.04 : 0) + 0.03 * (1 - c.rank)
            candidates[k] = c
        }
    }

    /// Un peu moins haut, un peu plus loin : 1 km ≈ −0,05, 25 km ≈ −0,24.
    private static func distancePenalty(_ place: Place, from point: Coordinate?) -> Double {
        guard let d = distance(place, from: point) else { return 0 }
        return 0.05 * log2(1 + d / 1_000)
    }

    private static func sorted(_ list: [Candidate]) -> [Candidate] {
        list.enumerated().sorted { a, b in
            a.element.key != b.element.key ? a.element.key > b.element.key : a.offset < b.offset
        }.map(\.element)
    }

    // MARK: Enseignes et catégories

    /// Trois lieux ou plus dont le nom commence par la recherche (« Monoprix ») : du plus proche au plus loin, de vous
    /// ou du lieu nommé à la fin de la recherche (« monoprix bastille » : près de Bastille).
    private static func chainSections(_ main: [Candidate], query: SearchQuery, candidates: [Candidate], around: Coordinate?) -> [PlaceResults.Section]? {
        let names = main.map { PlaceRanking.contentWords(PlaceRanking.words(splitName($0.place.name).name)).joined() }
        for size in stride(from: query.words.count, through: 1, by: -1) {
            let prefix = query.words.prefix(size).joined()
            let chain = main.indices.filter { main[$0].place.kind == .poi && names[$0].hasPrefix(prefix) }
            guard chain.count >= 3 else { continue }
            let near = anchor(for: Array(query.words.dropFirst(size)), candidates: candidates, excluding: chain.map { main[$0].place.id })
            let origin = near?.coordinate ?? around
            let members = chain.map { main[$0] }
            let ordered = origin == nil ? members : members.enumerated().sorted { a, b in
                let da = distance(a.element.place, from: origin) ?? .infinity
                let db = distance(b.element.place, from: origin) ?? .infinity
                return da != db ? da < db : a.offset < b.offset
            }.map(\.element)
            // Sans point de départ (ni vous ni un lieu nommé), l'ordre de pertinence : pas « les plus proches ».
            var sections = [PlaceResults.Section(group: origin == nil ? .results : .nearest, places: ordered.prefix(15).map(\.place), near: near)]
            let rest = main.indices.filter { !chain.contains($0) }.map { main[$0] }
            if !rest.isEmpty { sections.append(.init(group: .others, places: rest.prefix(8).map(\.place))) }
            return sections
        }
        return nil
    }

    /// Une catégorie (« pharmacie », « centre commercial ») ou une recherche que Plans comprend sans que les noms la
    /// contiennent : les lieux de Plans, du plus proche au plus loin ; puis les gares et adresses qui portent ce nom.
    private static func categorySections(_ candidates: [Candidate], main: [Candidate], query: SearchQuery, around: Coordinate?) -> PlaceResults? {
        let categoryLength = categories.first { words in
            words.count <= query.words.count && zip(words, query.words).allSatisfy { PlaceRanking.wordScore($1, $0, typing: false) >= 0.85 || $0 == $1 }
        }?.count
        let fromMaps = candidates.filter { $0.source == .maps && $0.place.kind == .poi }
        let understood = fromMaps.filter { $0.coverage == 0 }
        let matching = fromMaps.filter { $0.tier == .strong }
        let isCategory: Bool
        if let length = categoryLength {
            // « pharmacie » : la catégorie ; « pharmacie bastille » aussi, près de Bastille. « parc des princes », « musée
            // européen » : un lieu précis, si un nom contient tous les mots.
            isCategory = length == query.words.count || !candidates.contains { $0.inName.allSatisfy { $0 >= 0.85 } }
        } else {
            isCategory = understood.count >= 3 && understood.count > matching.count
        }
        guard isCategory, !fromMaps.isEmpty else { return nil }

        let extraWords = Array(query.words.dropFirst(categoryLength ?? query.words.count))
        let near = anchor(for: extraWords, candidates: candidates, excluding: fromMaps.map(\.place.id))
        let places = candidates.filter { $0.place.kind == .poi && ($0.source == .maps || $0.coverage > 0) }
        let origin = near?.coordinate ?? (extraWords.isEmpty ? around : nil)
        let ordered: [Candidate]
        if let origin {
            ordered = places.enumerated().sorted { a, b in
                let da = distance(a.element.place, from: origin) ?? .infinity
                let db = distance(b.element.place, from: origin) ?? .infinity
                return da != db ? da < db : a.offset < b.offset
            }.map(\.element)
        } else {
            // « pharmacie bastille » sans lieu « Bastille » trouvé : l'ordre de Plans, qui a compris.
            ordered = places
        }
        var results = PlaceResults()
        results.sections = [.init(group: origin == nil ? .results : .nearest, places: ordered.prefix(15).map(\.place), near: near)]
        let others = sorted(candidates.filter { $0.place.kind != .poi && ($0.tier == .strong || $0.tier == .good) })
        if !others.isEmpty { results.sections.append(.init(group: .others, places: others.prefix(4).map(\.place))) }
        return results
    }

    /// Le lieu nommé par ces mots (une gare, une ville, une adresse d'abord), autour duquel chercher.
    private static func anchor(for words: [String], candidates: [Candidate], excluding: [String]) -> Place? {
        guard !words.isEmpty else { return nil }
        let preferred: [Place.Kind] = [.stopArea, .city, .address, .stopPoint, .poi, .other]
        let found = candidates.compactMap { candidate -> (place: Place, score: Double)? in
            guard !excluding.contains(candidate.place.id), candidate.place.coordinate != nil else { return nil }
            let name = PlaceRanking.contentWords(PlaceRanking.words(splitName(candidate.place.name).name))
            let (query, matched) = PlaceRanking.match(words, name, lastIsTyping: true)
            guard query.allSatisfy({ $0 >= 0.85 }) else { return nil }
            // Le lieu nommé par ces mots, pas un nom qui les contient parmi d'autres (« Hôpital Européen … » pour « européen »).
            let coverage = matched.isEmpty ? 0 : matched.reduce(0, +) / Double(matched.count)
            return coverage >= 0.3 ? (candidate.place, coverage) : nil
        }
        return found.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return (preferred.firstIndex(of: a.place.kind) ?? 9) < (preferred.firstIndex(of: b.place.kind) ?? 9)
        }.first?.place
    }

    // MARK: Outils

    /// « Châtelet (Paris) » → « Châtelet », « Paris » : la ville entre parenthèses compte comme l'adresse.
    static func splitName(_ text: String) -> (name: String, extra: String) {
        guard let open = text.range(of: " ("), text.hasSuffix(")") else { return (text, "") }
        return (String(text[..<open.lowerBound]), String(text[open.upperBound...].dropLast()))
    }

    /// Même lieu sous deux noms proches (« Gare de Lyon » et « Gare de Lyon (Paris) »), à `within` mètres près.
    static func isSame(_ a: Place, _ b: Place, within meters: Double) -> Bool {
        guard let ca = a.coordinate, let cb = b.coordinate, ca.distance(to: cb) <= meters else { return false }
        let na = fold(a.name), nb = fold(b.name)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb || na.contains(nb) || nb.contains(na)
    }

    /// Sans accents, sans majuscules, sans la ville entre parenthèses.
    static func fold(_ text: String) -> String {
        let short = text.range(of: " (").map { String(text[..<$0.lowerBound]) } ?? text
        return short.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Journey {
    /// Un lieu choisi dans Plans (commerce, centre commercial…) part à PRIM par ses coordonnées, et PRIM
    /// le nomme d'après l'adresse la plus proche. Le trajet garde le nom choisi (« Westfield Les 4 Temps »).
    public func naming(origin: Place?, destination: Place?) -> Journey {
        var copy = self
        if let destination, destination.isFromMaps, let last = copy.legs.indices.last {
            var to = copy.legs[last].to ?? destination
            to.name = destination.name
            to.label = destination.label
            to.category = destination.category
            copy.legs[last].to = to
        }
        if let origin, origin.isFromMaps, !copy.legs.isEmpty {
            var from = copy.legs[0].from ?? origin
            from.name = origin.name
            from.label = origin.label
            from.category = origin.category
            copy.legs[0].from = from
        }
        return copy
    }
}
