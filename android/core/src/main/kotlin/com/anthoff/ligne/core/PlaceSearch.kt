package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min

/**
 * La pertinence d'un lieu pour une recherche, mot à mot, comme une app de cartes : « kart arena » trouve « Kartarena »,
 * « st lazare » « Saint-Lazare », « chatlet » « Châtelet ».
 */
object PlaceRanking {
    /** Les petits mots qui ne disent rien du lieu. */
    val stopWords: Set<String> = setOf(
        "de", "du", "des", "d", "la", "le", "les", "l", "a", "au", "aux", "et", "en", "sur", "sous", "un", "une",
        "the", "of", "and",
    )

    /** Ce qu'on tape devant ou après le nom d'une gare ou d'un arrêt (« gare val fleuri », « métro châtelet »). */
    val transitWords: Set<String> = setOf("gare", "station", "arret", "rer", "metro", "tram", "tramway", "bus", "train", "transilien")

    /** Abréviations courantes, ramenées au mot entier des deux côtés. */
    val synonyms: Map<String, String> = mapOf(
        "st" to "saint", "ste" to "sainte", "bd" to "boulevard", "bld" to "boulevard", "boul" to "boulevard",
        "av" to "avenue", "ave" to "avenue", "pl" to "place", "pte" to "porte", "fg" to "faubourg", "fbg" to "faubourg",
        "mt" to "mont", "rte" to "route", "ctre" to "centre", "gd" to "grand", "gde" to "grande", "chu" to "hopital",
    )

    /** Fins de mot qui ne changent pas le lieu (pluriel, féminin) : « parcs » pour « parc ». */
    val inflections: Set<String> = setOf("s", "x", "e", "es")

    /** Les mots d'un texte : sans accents, majuscules ni ponctuation (« Val d’Ornelle » → val, d, ornelle). */
    fun words(text: String): List<String> {
        val folded = text.folded()
        val words = ArrayList<String>()
        val current = StringBuilder()
        fun flush() {
            if (current.isEmpty()) return
            val word = current.toString()
            words.add(synonyms[word] ?: word)
            current.setLength(0)
        }
        var i = 0
        while (i < folded.length) {
            val cp = folded.codePointAt(i)
            i += Character.charCount(cp)
            when (cp) {
                'œ'.code, 'Œ'.code -> current.append("oe")
                'æ'.code, 'Æ'.code -> current.append("ae")
                'ß'.code -> current.append("ss")
                else -> if (Character.isLetterOrDigit(cp)) {
                    current.appendCodePoint(cp)
                } else {
                    flush()
                    if (cp == '&'.code) words.add("et")
                }
            }
        }
        flush()
        return words
    }

    /** Les mots qui comptent ; tous s'il n'y a que des petits mots. */
    fun contentWords(words: List<String>): List<String> {
        val content = words.filter { it !in stopWords }
        return content.ifEmpty { words }
    }

    /**
     * À quel point un mot de la recherche se retrouve dans un mot du lieu, de 0 à 1. `typing` : le dernier mot, peut-être
     * pas fini (« monop » pour « Monoprix ») ; avant lui, un mot est fini : « kart » n'est pas « Karting ».
     */
    fun wordScore(q: String, w: String, typing: Boolean): Double {
        if (q == w) return 1.0
        if (q.isEmpty() || w.isEmpty()) return 0.0
        if (q.all { it.isDigit() }) {
            // Un numéro : le même (« 12 », « 12bis »), ou le début d'un numéro en cours de frappe.
            if (w.startsWith(q) && w.drop(q.length).all { it.isLetter() }) return 0.85
            return if (typing && w.startsWith(q)) 0.5 else 0.0
        }
        if (w.all { it.isDigit() }) return 0.0
        if (w.startsWith(q)) {
            if (typing) return 0.9
            return if (w.drop(q.length) in inflections) 0.85 else 0.4
        }
        if (w.length >= 3 && q.startsWith(w) && q.drop(w.length) in inflections) return 0.85
        if (q.length >= 4 && w.length >= 3) {
            // Une faute de frappe (« chatlet ») : presque le mot ; deux fautes, ou un mot court, un peu moins.
            val limit = if (q.length >= 8) 2 else 1
            val distance = editDistance(q, w, limit)
            if (distance <= limit) return if (distance <= 1 && q.length >= 5) 0.85 else 0.75
            // Une faute dans le début d'un mot pas encore fini (« monporix » pour « Monoprix »).
            if (typing && w.length > q.length && editDistance(q, w.take(q.length), 1) <= 1) return 0.7
        }
        return 0.0
    }

    /** Distance d'édition (insertions, suppressions, remplacements, deux lettres inversées), arrêtée au-delà de `limit`. */
    fun editDistance(a: String, b: String, limit: Int): Int {
        val x = a
        val y = b
        if (abs(x.length - y.length) > limit) return limit + 1
        if (x.isEmpty() || y.isEmpty()) return max(x.length, y.length)
        var before = IntArray(y.length + 1)
        var previous = IntArray(y.length + 1) { it }
        var row = IntArray(y.length + 1)
        for (i in 1..x.length) {
            row[0] = i
            var best = row[0]
            for (j in 1..y.length) {
                val cost = if (x[i - 1] == y[j - 1]) 0 else 1
                var value = minOf(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + cost)
                if (i > 1 && j > 1 && x[i - 1] == y[j - 2] && x[i - 2] == y[j - 1]) value = min(value, before[j - 2] + 1)
                row[j] = value
                best = min(best, value)
            }
            if (best > limit) return limit + 1
            val oldBefore = before
            before = previous
            previous = row
            row = oldBefore
        }
        return previous[y.length]
    }

    data class Match(val query: List<Double>, val name: List<Double>)

    /**
     * Pour chaque mot de la recherche, son meilleur score dans le lieu ; pour chaque mot du lieu, à quel point la recherche
     * l'explique. Les mots collés comptent : « kart arena » ↔ « Kartarena », « kartarena » ↔ « Kart Arena ».
     */
    fun match(query: List<String>, name: List<String>, lastIsTyping: Boolean): Match {
        val q = DoubleArray(query.size)
        val n = DoubleArray(name.size)
        for ((i, word) in query.withIndex()) {
            val typing = lastIsTyping && i == query.size - 1
            for ((k, candidate) in name.withIndex()) {
                val s = wordScore(word, candidate, typing)
                q[i] = max(q[i], s)
                n[k] = max(n[k], s)
            }
        }
        // Plusieurs mots de la recherche pour un mot du lieu.
        for (i in query.indices) {
            var joined = query[i]
            for (j in i + 1 until min(query.size, i + 4)) {
                joined += query[j]
                val typing = lastIsTyping && j == query.size - 1
                for ((k, candidate) in name.withIndex()) {
                    val s = joinedScore(joined, candidate, typing)
                    if (s <= 0) continue
                    for (t in i..j) q[t] = max(q[t], s)
                    n[k] = max(n[k], s)
                }
            }
        }
        // Un mot de la recherche pour plusieurs mots du lieu.
        for (k in name.indices) {
            var joined = name[k]
            for (l in k + 1 until min(name.size, k + 4)) {
                joined += name[l]
                for ((i, word) in query.withIndex()) {
                    if (word.length <= name[k].length) continue
                    val typing = lastIsTyping && i == query.size - 1
                    val s = if (word == joined) 1.0
                    else if (typing && joined.startsWith(word)) 0.9
                    else if (word.length >= 8 && editDistance(word, joined, 1) <= 1) 0.85
                    else 0.0
                    if (s <= 0) continue
                    q[i] = max(q[i], s)
                    for (t in k..l) n[t] = max(n[t], s)
                }
            }
        }
        return Match(q.toList(), n.toList())
    }

    private fun joinedScore(joined: String, candidate: String, typing: Boolean): Double {
        if (joined == candidate) return 1.0
        if (typing && candidate.startsWith(joined)) return 0.9
        // Une faute dans des mots collés assez longs (« kart arene » pour « Kartarena ») : comme dans un seul mot.
        if (joined.length >= 8 && editDistance(joined, candidate, 1) <= 1) return 0.85
        return 0.0
    }
}

/** Une recherche découpée en mots. */
class SearchQuery(text: String) {
    /** Les mots qui comptent. */
    val words: List<String>
    /** Un dernier petit mot en cours de frappe, qui peut commencer un vrai mot (« gare de l » → Lyon, l'Est). */
    val trailing: String?
    /** Le premier mot qui nomme le lieu : « val » dans « gare val fleuri ». */
    val lead: Int
    /** Les mots qui disent seulement « une gare, un arrêt » (« gare », « rer »…), à côté d'un vrai nom. */
    val transit: List<Boolean>

    init {
        val all = PlaceRanking.words(text)
        val content = all.filter { it !in PlaceRanking.stopWords }
        if (content.isEmpty()) {
            words = all
            trailing = null
        } else {
            words = content
            trailing = all.lastOrNull()?.takeIf { it in PlaceRanking.stopWords }
        }
        val kinds = words.map { it in PlaceRanking.transitWords }
        transit = if (kinds.contains(false)) kinds else kinds.map { false }
        lead = transit.indexOf(false).takeIf { it >= 0 } ?: 0
    }

    val isEmpty: Boolean get() = words.isEmpty()
}

/**
 * Résultats d'une recherche de lieu, comme dans une app de cartes : un seul classement des gares et arrêts (PRIM), des
 * lieux et des adresses, du plus pertinent au moins pertinent.
 */
data class PlaceResults(val sections: List<Section> = emptyList()) {
    enum class Group {
        /** Le lieu qui correspond nettement mieux que les autres à la recherche. */
        best,
        /** Des lieux de même nom ou de même catégorie, du plus proche au plus loin. */
        nearest,
        /** Des lieux à peu près aussi pertinents les uns que les autres. */
        results,
        /** Ce qui vient après le meilleur résultat ou les plus proches. */
        others,
        /** Rien ne correspond vraiment : ce qui s'en approche le plus. */
        approximate,
    }

    data class Section(
        val group: Group,
        val places: List<Place>,
        /** Pour `nearest` : le lieu nommé dans la recherche autour duquel les autres sont classés. */
        val near: Place? = null,
    ) {
        val id: String get() = group.name
    }

    val isEmpty: Boolean get() = sections.all { it.places.isEmpty() }

    /** Tous les lieux, dans l'ordre d'affichage. */
    val places: List<Place> get() = sections.flatMap { it.places }

    fun section(group: Group): Section? = sections.firstOrNull { it.group == group }
}

object PlaceSearch {
    val parisCenter = Coordinate(48.8566, 2.3522)

    /** L'Île-de-France à grands traits : au-delà, PRIM ne fait pas d'itinéraire. */
    fun isInIleDeFrance(c: Coordinate): Boolean = c.latitude in 48.10..49.25 && c.longitude in 1.40..3.60

    /** Ce qu'on cherche par son nom commun. Les plus proches d'abord. */
    internal val categories: List<List<String>> = listOf(
        listOf("centre", "commercial"), listOf("supermarche"), listOf("hypermarche"), listOf("epicerie"), listOf("superette"),
        listOf("pharmacie"), listOf("restaurant"), listOf("cafe"), listOf("bar"), listOf("boulangerie"), listOf("patisserie"),
        listOf("hopital"), listOf("clinique"), listOf("urgences"), listOf("medecin"), listOf("dentiste"), listOf("parc"),
        listOf("jardin"), listOf("musee"), listOf("cinema"), listOf("hotel"), listOf("salle", "sport"), listOf("piscine"),
        listOf("banque"), listOf("distributeur"), listOf("poste"), listOf("police"), listOf("commissariat"), listOf("parking"),
        listOf("station", "service"), listOf("essence"), listOf("magasin"), listOf("boutique"), listOf("fast", "food"),
        listOf("pizzeria"), listOf("laverie"), listOf("coiffeur"), listOf("librairie"), listOf("bibliotheque"),
        listOf("theatre"), listOf("stade"), listOf("ecole"), listOf("universite"), listOf("shopping"), listOf("mall"),
        listOf("supermarket"), listOf("pharmacy"), listOf("hospital"), listOf("museum"),
    )

    /**
     * Fusionne et classe les résultats de PRIM (`transit`), des lieux trouvés ailleurs (`nearby`) et les lieux déjà
     * choisis (`saved`). `around` : vous, ou l'endroit autour duquel on cherche.
     */
    fun merge(query: String, transit: List<Place>, nearby: List<Place>, around: Coordinate?, saved: List<Place> = emptyList()): PlaceResults {
        val search = SearchQuery(query)
        if (search.isEmpty) return PlaceResults()
        val candidates = collect(transit, nearby, saved)
        if (candidates.isEmpty()) return PlaceResults()
        score(candidates, search)
        for (c in candidates) c.key = c.baseKey - distancePenalty(c.place, around)

        val strong = candidates.filter { it.tier == Candidate.Tier.strong }
        val good = candidates.filter { it.tier == Candidate.Tier.good }
        val main = sorted(strong.ifEmpty { good })

        categorySections(candidates, main, search, around)?.let { return it }

        if (main.isEmpty()) {
            // Rien ne répond à toute la recherche : ce qui s'en approche, puis ce que la recherche a compris sans le nom.
            val partial = candidates.filter { it.tier == Candidate.Tier.partial }
            val near = sorted(partial.ifEmpty { candidates.filter { it.tier == Candidate.Tier.weak } })
            val understood = candidates.filter { it.source == Candidate.Source.maps && it.coverage == 0.0 }
            val places = (near + understood).take(8).map { it.place }
            return if (places.isEmpty()) PlaceResults() else PlaceResults(listOf(PlaceResults.Section(PlaceResults.Group.approximate, places)))
        }
        // Après le meilleur : les autres qui répondent à toute la recherche ; sans eux, ceux qui y répondent en partie.
        val extra = if (strong.isEmpty()) sorted(candidates.filter { it.tier == Candidate.Tier.partial }).take(5) else emptyList()

        val chain = chainSections(main, search, candidates, around)
        if (chain != null) {
            val sections = chain.toMutableList()
            if (extra.isNotEmpty()) {
                val k = sections.indexOfFirst { it.group == PlaceResults.Group.others }
                if (k >= 0) sections[k] = sections[k].copy(places = sections[k].places + extra.map { it.place })
                else sections.add(PlaceResults.Section(PlaceResults.Group.others, extra.map { it.place }))
            }
            return PlaceResults(sections)
        }

        val rest = main.drop(1).take(14) + extra
        val sections = ArrayList<PlaceResults.Section>()
        if (main.size >= 2 && main[0].tier == Candidate.Tier.strong &&
            (main[0].key - main[1].key >= 0.05 || main[0].exact && !main[1].exact)
        ) {
            sections.add(PlaceResults.Section(PlaceResults.Group.best, listOf(main[0].place)))
            if (rest.isNotEmpty()) sections.add(PlaceResults.Section(PlaceResults.Group.others, rest.map { it.place }))
        } else if (extra.isEmpty()) {
            sections.add(PlaceResults.Section(PlaceResults.Group.results, main.take(15).map { it.place }))
        } else {
            sections.add(PlaceResults.Section(PlaceResults.Group.results, main.take(15).map { it.place }))
            sections.add(PlaceResults.Section(PlaceResults.Group.others, extra.map { it.place }))
        }
        return PlaceResults(sections)
    }

    /** Le premier mot de la recherche se retrouve dans ce nom (« kart arena » dans « Kartarena »). */
    fun nameMatches(name: String, query: String): Boolean {
        val search = SearchQuery(query)
        if (search.isEmpty) return false
        val words = PlaceRanking.contentWords(PlaceRanking.words(splitName(name).first))
        return PlaceRanking.match(search.words, words, search.trailing == null).query[search.lead] >= 0.85
    }

    fun distance(place: Place, from: Coordinate?): Double? {
        val point = from ?: return null
        val c = place.coordinate ?: return null
        return c.distance(point)
    }

    // Mots mis en valeur

    /** Un morceau du nom d'un lieu, mis en valeur s'il répond à la recherche. */
    data class Segment(val text: String, val matched: Boolean)

    /** Le nom découpé en morceaux, les mots trouvés mis en valeur. */
    fun highlights(name: String, query: String): List<Segment> {
        val search = SearchQuery(query)
        val segments = ArrayList<Segment>()
        fun append(text: String, matched: Boolean) {
            if (text.isEmpty()) return
            val last = segments.lastOrNull()
            if (last != null && last.matched == matched) segments[segments.size - 1] = last.copy(text = last.text + text)
            else segments.add(Segment(text, matched))
        }
        val word = StringBuilder()
        val separator = StringBuilder()
        fun flushWord() {
            if (word.isEmpty()) return
            append(separator.toString(), false)
            separator.setLength(0)
            val text = word.toString()
            append(text, !search.isEmpty && isFound(text, search))
            word.setLength(0)
        }
        for (character in name) {
            if (character.isLetterOrDigit()) {
                word.append(character)
            } else {
                flushWord()
                separator.append(character)
            }
        }
        flushWord()
        append(separator.toString(), false)
        return segments
    }

    private fun isFound(word: String, search: SearchQuery): Boolean {
        val words = PlaceRanking.words(word)
        val folded = words.firstOrNull()
        if (folded == null || (folded in PlaceRanking.stopWords && words.size <= 1)) {
            // Un petit mot (« de », « l' ») : seulement s'il est le mot en cours de frappe.
            val trailing = search.trailing ?: return false
            return folded?.startsWith(trailing) ?: false
        }
        val typing = search.trailing == null
        val query = PlaceRanking.match(search.words, PlaceRanking.contentWords(words), typing).query
        if (query.any { it >= 0.7 }) return true
        // Plusieurs mots de la recherche collés dans ce mot (« kart arena » → « Kartarena »).
        return PlaceRanking.match(search.words, listOf(words.joinToString("")), typing).query.any { it >= 0.7 }
    }

    // Candidats

    internal data class Candidate(
        val place: Place,
        val source: Source,
        /** Place dans sa source, de 0 (premier) à 1 (dernier). */
        val rank: Double,
        var saved: Boolean = false,
        var inName: List<Double> = emptyList(),
        var found: MutableList<Double> = mutableListOf(),
        var nameCoverage: Double = 0.0,
        var trailing: Double = 0.0,
        var coverage: Double = 0.0,
        var relevance: Double = 0.0,
        var exact: Boolean = false,
        var tier: Tier = Tier.none,
        var baseKey: Double = 0.0,
        var key: Double = 0.0,
        /** Le premier mot qui nomme le lieu, dans le nom seul. */
        var first: Double = 0.0,
    ) {
        enum class Source { transit, maps, saved }
        enum class Tier { strong, good, partial, weak, none }
    }

    /** Les candidats sans doublon : une gare reste celle de PRIM, un commerce celui trouvé ailleurs. */
    private fun collect(transit: List<Place>, nearby: List<Place>, saved: List<Place>): MutableList<Candidate> {
        val list = ArrayList<Candidate>()
        val stations = transit.filter { it.kind == Place.Kind.stopArea }
        for ((k, place) in transit.withIndex()) {
            if (place.kind == Place.Kind.stopPoint && stations.any { isSame(place, it, 300.0) }) continue
            if (list.any { it.place.id == place.id }) continue
            list.add(Candidate(place, Candidate.Source.transit, rank(k, transit.size)))
        }
        for ((k, place) in nearby.withIndex()) {
            if (list.any { it.place.id == place.id }) continue
            val duplicate = list.any { other ->
                when (other.place.kind) {
                    Place.Kind.stopArea, Place.Kind.stopPoint -> isSame(place, other.place, 300.0)
                    Place.Kind.address -> place.kind == Place.Kind.address && isSame(place, other.place, 60.0)
                    else -> false
                }
            }
            if (duplicate) continue
            list.removeAll { it.source == Candidate.Source.transit && it.place.kind == Place.Kind.poi && isSame(it.place, place, 150.0) }
            list.add(Candidate(place, Candidate.Source.maps, rank(k, nearby.size)))
        }
        for (place in saved) {
            val k = list.indexOfFirst { it.place.id == place.id || isSame(it.place, place, 150.0) }
            if (k >= 0) list[k].saved = true
            else list.add(Candidate(place, Candidate.Source.saved, 0.0, saved = true))
        }
        return list
    }

    private fun rank(index: Int, count: Int): Double = if (count > 1) index.toDouble() / (count - 1) else 0.0

    private fun score(candidates: List<Candidate>, query: SearchQuery) {
        val typing = query.trailing == null
        for (c in candidates) {
            val (name, extra) = splitName(c.place.name)
            val nameWords = PlaceRanking.contentWords(PlaceRanking.words(name))
            val labelWords = PlaceRanking.contentWords(PlaceRanking.words(c.place.label + " " + extra))
            val inName = PlaceRanking.match(query.words, nameWords, typing)
            val inLabel = PlaceRanking.match(query.words, labelWords, typing).query
            c.inName = inName.query
            c.first = inName.query[query.lead]
            c.found = inName.query.zip(inLabel).map { (a, b) -> max(a, 0.9 * b) }.toMutableList()
            if (c.place.kind == Place.Kind.stopArea || c.place.kind == Place.Kind.stopPoint) {
                for (i in query.words.indices) if (query.transit[i]) c.found[i] = max(c.found[i], 0.9)
            }
            c.nameCoverage = if (inName.name.isEmpty()) 0.0 else inName.name.sum() / inName.name.size
            val trailing = query.trailing
            if (trailing != null) {
                c.trailing = PlaceRanking.words(name).maxOfOrNull { if (it == trailing) 1.0 else if (it.startsWith(trailing)) 0.9 else 0.0 } ?: 0.0
            }
        }
        // Le quartier : les lieux voisins s'appellent « … Val Fleuri ». Seulement pour un lieu dont le nom répond déjà
        // au début de la recherche.
        val named = candidates.map { it.copy() }
        for (c in candidates) {
            if (c.first < 0.85) continue
            val here = c.place.coordinate ?: continue
            val neighbours = named.filter { other ->
                other.place.id != c.place.id && (other.place.coordinate?.let { it.distance(here) <= 2_500 } ?: false)
            }
            for (i in query.words.indices) {
                if (c.found[i] >= 0.5) continue
                val around = neighbours.filter { it.inName[i] >= 0.85 }
                if (around.isEmpty()) continue
                c.found[i] = 0.8
                if (i == query.words.size - 1 && c.trailing == 0.0 && around.any { it.trailing > 0 }) c.trailing = 0.8
            }
        }
        val withTrailing = candidates.any { it.trailing > 0 }
        val count = query.words.size.toDouble() + (if (withTrailing) 1 else 0)
        for (c in candidates) {
            c.coverage = (c.found.sum() + (if (withTrailing) c.trailing else 0.0)) / count
            c.relevance = 0.55 * c.coverage + 0.3 * c.nameCoverage + 0.15 * c.first
            c.exact = c.nameCoverage >= 0.95 && c.coverage >= 0.85 && c.first >= 0.85
            c.tier = when {
                c.coverage >= 0.85 && c.first >= 0.85 -> Candidate.Tier.strong
                c.coverage >= 0.85 || (c.first >= 0.85 && c.coverage >= 0.5) -> Candidate.Tier.good
                c.coverage >= 0.5 -> Candidate.Tier.partial
                c.coverage > 0 -> Candidate.Tier.weak
                else -> Candidate.Tier.none
            }
            c.baseKey = c.relevance + (if (c.exact) 0.05 else 0.0) + (if (c.saved) 0.04 else 0.0) + 0.03 * (1 - c.rank)
        }
    }

    /** Un peu moins haut, un peu plus loin : 1 km ≈ −0,05, 25 km ≈ −0,24. */
    private fun distancePenalty(place: Place, from: Coordinate?): Double {
        val d = distance(place, from) ?: return 0.0
        return 0.05 * log2(1 + d / 1_000)
    }

    private fun sorted(list: List<Candidate>): List<Candidate> = list.sortedByDescending { it.key }

    private fun byDistance(list: List<Candidate>, origin: Coordinate): List<Candidate> =
        list.sortedBy { distance(it.place, origin) ?: Double.POSITIVE_INFINITY }

    // Enseignes et catégories

    /** Trois lieux ou plus dont le nom commence par la recherche (« Monoprix ») : du plus proche au plus loin. */
    private fun chainSections(main: List<Candidate>, query: SearchQuery, candidates: List<Candidate>, around: Coordinate?): List<PlaceResults.Section>? {
        val names = main.map { PlaceRanking.contentWords(PlaceRanking.words(splitName(it.place.name).first)).joinToString("") }
        for (size in query.words.size downTo 1) {
            val prefix = query.words.take(size).joinToString("")
            val chain = main.indices.filter { main[it].place.kind == Place.Kind.poi && names[it].startsWith(prefix) }
            if (chain.size < 3) continue
            val near = anchor(query.words.drop(size), candidates, chain.map { main[it].place.id })
            val origin = near?.coordinate ?: around
            val members = chain.map { main[it] }
            val ordered = if (origin == null) members else byDistance(members, origin)
            val sections = mutableListOf(
                PlaceResults.Section(
                    if (origin == null) PlaceResults.Group.results else PlaceResults.Group.nearest,
                    ordered.take(15).map { it.place }, near,
                ),
            )
            val rest = main.indices.filter { it !in chain }.map { main[it] }
            if (rest.isNotEmpty()) sections.add(PlaceResults.Section(PlaceResults.Group.others, rest.take(8).map { it.place }))
            return sections
        }
        return null
    }

    /** Une catégorie (« pharmacie », « centre commercial ») : les lieux trouvés, du plus proche au plus loin ; puis gares et adresses. */
    private fun categorySections(candidates: List<Candidate>, main: List<Candidate>, query: SearchQuery, around: Coordinate?): PlaceResults? {
        val categoryLength = categories.firstOrNull { words ->
            words.size <= query.words.size &&
                words.zip(query.words).all { (w, q) -> PlaceRanking.wordScore(q, w, false) >= 0.85 || w == q }
        }?.size
        val fromMaps = candidates.filter { it.source == Candidate.Source.maps && it.place.kind == Place.Kind.poi }
        val understood = fromMaps.filter { it.coverage == 0.0 }
        val matching = fromMaps.filter { it.tier == Candidate.Tier.strong }
        val isCategory = if (categoryLength != null) {
            categoryLength == query.words.size || !candidates.any { c -> c.inName.all { it >= 0.85 } }
        } else {
            understood.size >= 3 && understood.size > matching.size
        }
        if (!isCategory || fromMaps.isEmpty()) return null

        val extraWords = query.words.drop(categoryLength ?: query.words.size)
        val near = anchor(extraWords, candidates, fromMaps.map { it.place.id })
        val places = candidates.filter { it.place.kind == Place.Kind.poi && (it.source == Candidate.Source.maps || it.coverage > 0) }
        val origin = near?.coordinate ?: (if (extraWords.isEmpty()) around else null)
        val ordered = if (origin != null) byDistance(places, origin) else places
        val sections = mutableListOf(
            PlaceResults.Section(
                if (origin == null) PlaceResults.Group.results else PlaceResults.Group.nearest, ordered.take(15).map { it.place }, near,
            ),
        )
        val others = sorted(candidates.filter { it.place.kind != Place.Kind.poi && (it.tier == Candidate.Tier.strong || it.tier == Candidate.Tier.good) })
        if (others.isNotEmpty()) sections.add(PlaceResults.Section(PlaceResults.Group.others, others.take(4).map { it.place }))
        return PlaceResults(sections)
    }

    /** Le lieu nommé par ces mots (une gare, une ville, une adresse d'abord), autour duquel chercher. */
    private fun anchor(words: List<String>, candidates: List<Candidate>, excluding: List<String>): Place? {
        if (words.isEmpty()) return null
        val preferred = listOf(Place.Kind.stopArea, Place.Kind.city, Place.Kind.address, Place.Kind.stopPoint, Place.Kind.poi, Place.Kind.other)
        val found = candidates.mapNotNull { candidate ->
            if (candidate.place.id in excluding || candidate.place.coordinate == null) return@mapNotNull null
            val name = PlaceRanking.contentWords(PlaceRanking.words(splitName(candidate.place.name).first))
            val (query, matched) = PlaceRanking.match(words, name, true)
            if (!query.all { it >= 0.85 }) return@mapNotNull null
            val coverage = if (matched.isEmpty()) 0.0 else matched.sum() / matched.size
            if (coverage >= 0.3) candidate.place to coverage else null
        }
        return found.sortedWith { a, b ->
            if (a.second != b.second) b.second.compareTo(a.second)
            else (preferred.indexOf(a.first.kind).takeIf { it >= 0 } ?: 9).compareTo(preferred.indexOf(b.first.kind).takeIf { it >= 0 } ?: 9)
        }.firstOrNull()?.first
    }

    // Outils

    /** « Châtelet (Paris) » → « Châtelet », « Paris » : la ville entre parenthèses compte comme l'adresse. */
    fun splitName(text: String): Pair<String, String> {
        val open = text.indexOf(" (")
        if (open < 0 || !text.endsWith(")")) return text to ""
        return text.substring(0, open) to text.substring(open + 2, text.length - 1)
    }

    /** Même lieu sous deux noms proches (« Gare de Lyon » et « Gare de Lyon (Paris) »), à `within` mètres près. */
    fun isSame(a: Place, b: Place, within: Double): Boolean {
        val ca = a.coordinate ?: return false
        val cb = b.coordinate ?: return false
        if (ca.distance(cb) > within) return false
        val na = fold(a.name)
        val nb = fold(b.name)
        if (na.isEmpty() || nb.isEmpty()) return false
        return na == nb || na.contains(nb) || nb.contains(na)
    }

    /** Sans accents, sans majuscules, sans la ville entre parenthèses. */
    fun fold(text: String): String {
        val index = text.indexOf(" (")
        val short = if (index >= 0) text.substring(0, index) else text
        return short.folded().replace("-", " ").trim()
    }
}

/**
 * Un lieu choisi hors PRIM (commerce, centre commercial…) part à PRIM par ses coordonnées, et PRIM le nomme d'après
 * l'adresse la plus proche. Le trajet garde le nom choisi.
 */
fun Journey.naming(origin: Place?, destination: Place?): Journey {
    var legs = legs
    if (destination != null && destination.isFromMaps && legs.isNotEmpty()) {
        val last = legs.size - 1
        val to = (legs[last].to ?: destination).copy(name = destination.name, label = destination.label, category = destination.category)
        legs = legs.replacing(last) { it.copy(to = to) }
    }
    if (origin != null && origin.isFromMaps && legs.isNotEmpty()) {
        val from = (legs[0].from ?: origin).copy(name = origin.name, label = origin.label, category = origin.category)
        legs = legs.replacing(0) { it.copy(from = from) }
    }
    return copy(legs = legs)
}
