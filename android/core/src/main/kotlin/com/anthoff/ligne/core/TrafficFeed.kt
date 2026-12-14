package com.anthoff.ligne.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.time.LocalDate
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale

/**
 * L'info trafic de toutes les lignes, bus compris (serveur, « GET /v1/traffic ») : chaque ligne qu'une perturbation
 * touche, en cours ou dans la semaine, ou qu'une information concerne. Une ligne absente roule normalement.
 */
data class TrafficFeed(val updatedAt: Date?, val lines: List<TrafficLine>) {
    /** La ligne de l'info trafic qui correspond : même identifiant, ou (métro, RER, train, tram) même numéro. */
    fun line(line: LineInfo): TrafficLine? {
        line.id?.let { id -> lines.firstOrNull { it.id == id }?.let { return it } }
        if (line.mode == TransitMode.bus || line.mode == TransitMode.other || line.code.isEmpty()) return null
        return lines.firstOrNull { it.mode == line.mode && TrafficLine.sameCode(it.code, line.code) }
    }

    /** Ce qui arrive en ce moment sur les lignes de ces modes : interruptions et incidents récents. Les plus graves d'abord. */
    fun current(modes: Set<TransitMode>, now: Date): List<TrafficLine> =
        lines.filter { it.mode in modes && it.isNews(now) }.sortedWith(TrafficLine.worstFirst)

    /** Les lignes dont le numéro correspond à la recherche : « 75 », « bus 75 », « N151 », « RER B », « T3a ». */
    fun search(query: String): List<TrafficLine> =
        lines.mapNotNull { line -> match(line.code, line.mode, query)?.let { line to it } }
            .sortedWith { a, b -> if (a.second != b.second) a.second.compareTo(b.second) else TrafficLine.worstFirst.compare(a.first, b.first) }
            .map { it.first }

    companion object {
        /** Ce numéro de ligne répond-il à la recherche ? 0 : exactement ; 1 : il commence par ; null : non. */
        fun match(code: String, mode: TransitMode, query: String): Int? {
            val words = TrafficLine.fold(query).split(" ").filter { it.isNotEmpty() }
            val wanted = words.lastOrNull() ?: return null
            if (wanted.isEmpty()) return null
            val asked = words.dropLast(1).firstNotNullOfOrNull { TrafficLine.modeNamed(it) }
            if (asked != null && asked != mode) return null
            if (TrafficLine.sameCode(code, wanted)) return 0
            return if (TrafficLine.fold(code).startsWith(wanted)) 1 else null
        }

        fun decode(body: String): TrafficFeed {
            val json = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: throw TransitError.Decoding
            val lines = json.array("lines") ?: throw TransitError.Decoding
            return TrafficFeed(
                json.string("updatedAt")?.let(ServerCoding::parseDate),
                lines.mapNotNull { (it as? JsonObject)?.let(TrafficLine::from) },
            )
        }
    }
}

/** Une ligne de l'info trafic : son état maintenant, et combien de perturbations sont en cours ou à venir. */
data class TrafficLine(
    val id: String,
    val code: String,
    val mode: TransitMode,
    val modeName: String,
    val color: String? = null,
    val textColor: String? = null,
    /** Toute la ligne : interrompue, perturbée, ou normale. */
    val level: TrafficLevel,
    /** Des travaux (ou une déviation pour travaux) plutôt qu'un incident. */
    val works: Boolean = false,
    /** Début de la perturbation en cours de toute la ligne. */
    val since: Date? = null,
    /** Des arrêts ne sont pas desservis en ce moment, la ligne roule. */
    val partial: Boolean = false,
    /** Le titre de la perturbation la plus grave en cours, sans le nom de la ligne. */
    val title: String? = null,
    val active: Int = 0,
    val upcoming: Int = 0,
    val infos: Int = 0,
) {
    /** La ligne à afficher (pastille aux couleurs officielles ; gris tant que le serveur ne les connaît pas). */
    val line: LineInfo
        get() = LineInfo(id = id, code = code, mode = mode, modeName = modeName, colorHex = color ?: "8A93A3",
            textColorHex = textColor ?: "FFFFFF", direction = "")

    /** Au format de l'état des lignes de PRIM (avertissements du guidage). */
    val status: LineStatus
        get() = LineStatus(line, level, if (level == TrafficLevel.normal) emptyList() else listOfNotNull(title))

    /** Touchée en ce moment : toute la ligne, ou des arrêts. */
    val isAffectedNow: Boolean get() = level != TrafficLevel.normal || partial

    /** Une nouvelle : la ligne est interrompue, ou un incident (pas des travaux) a commencé il y a moins de deux jours. */
    fun isNews(now: Date): Boolean {
        if (level == TrafficLevel.blocked) return true
        if (level != TrafficLevel.disrupted || works) return false
        return now.timeIntervalSince(since ?: now) < 2 * 86_400
    }

    /** « Trafic interrompu », « Trafic perturbé », « Travaux en cours », « Arrêts non desservis »… */
    val summary: String
        get() = when (level) {
            TrafficLevel.blocked -> tr("Trafic interrompu")
            TrafficLevel.disrupted -> if (works) tr("Travaux en cours") else tr("Trafic perturbé")
            TrafficLevel.normal -> when {
                partial -> tr("Arrêts non desservis")
                upcoming > 0 -> if (upcoming > 1) tr("%@ perturbations à venir", upcoming) else tr("Perturbation à venir")
                infos > 0 -> tr("Information")
                else -> tr("Trafic normal")
            }
        }

    companion object {
        fun from(json: JsonObject): TrafficLine? {
            val id = json.string("id") ?: return null
            return TrafficLine(
                id = id, code = json.string("code") ?: "",
                mode = TransitMode.entries.firstOrNull { it.name == json.string("mode") } ?: TransitMode.other,
                modeName = json.string("modeName") ?: "", color = json.string("color"), textColor = json.string("textColor"),
                level = trafficLevel(json.string("level")), works = json.bool("works") ?: false,
                since = json.string("since")?.let(ServerCoding::parseDate), partial = json.bool("partial") ?: false,
                title = json.string("title"), active = json.int("active") ?: 0, upcoming = json.int("upcoming") ?: 0,
                infos = json.int("infos") ?: 0,
            )
        }

        /** Les plus graves d'abord ; un incident avant des travaux ; métro, RER, train, tram, puis bus ; par numéro. */
        val worstFirst: Comparator<TrafficLine> = Comparator { a, b ->
            when {
                a.level != b.level -> b.level.compareTo(a.level)
                a.works != b.works -> if (!a.works) -1 else 1
                a.mode != b.mode -> order(a.mode).compareTo(order(b.mode))
                a.partial != b.partial -> if (a.partial) -1 else 1
                else -> naturalCompare(a.code, b.code)
            }
        }

        private fun order(mode: TransitMode): Int =
            listOf(TransitMode.metro, TransitMode.rer, TransitMode.train, TransitMode.tram, TransitMode.cable, TransitMode.bus, TransitMode.other)
                .indexOf(mode).let { if (it < 0) 99 else it }

        fun fold(text: String): String = text.folded().replace("-", " ").split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")

        fun sameCode(a: String, b: String): Boolean = fold(a) == fold(b)

        fun modeNamed(word: String): TransitMode? = when (word) {
            "metro", "m" -> TransitMode.metro
            "rer" -> TransitMode.rer
            "tram", "tramway" -> TransitMode.tram
            "bus", "noctilien" -> TransitMode.bus
            else -> null
        }
    }
}

/** « blocked », « disrupted » ou « normal » (serveur) ; toute autre valeur : normal. */
fun trafficLevel(server: String?): TrafficLevel = when (server) {
    "blocked" -> TrafficLevel.blocked
    "disrupted" -> TrafficLevel.disrupted
    else -> TrafficLevel.normal
}

/** Le détail d'une ligne (serveur, « GET /v1/traffic/line ») : ses perturbations, en cours d'abord. */
data class LineTraffic(val updatedAt: Date?, val line: TrafficLine?, val disruptions: List<TrafficDisruption>) {
    val current: List<TrafficDisruption> get() = disruptions.filter { it.isActive && it.severity != TrafficDisruption.Severity.info }
    val upcoming: List<TrafficDisruption> get() = disruptions.filter { !it.isActive && it.severity != TrafficDisruption.Severity.info }
    val information: List<TrafficDisruption> get() = disruptions.filter { it.severity == TrafficDisruption.Severity.info }

    companion object {
        fun decode(body: String): LineTraffic {
            val json = runCatching { Http.json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: throw TransitError.Decoding
            return LineTraffic(
                json.string("updatedAt")?.let(ServerCoding::parseDate),
                json.obj("line")?.let(TrafficLine::from),
                (json.array("disruptions") ?: JsonArray(emptyList())).mapNotNull { (it as? JsonObject)?.let(TrafficDisruption::from) },
            )
        }
    }
}

/** Une perturbation telle que l'annonce Île-de-France Mobilités. */
data class TrafficDisruption(
    val id: String,
    val severity: Severity,
    val cause: Cause,
    /** Sans le nom de la ligne (« Incident technique - Trafic perturbé »). */
    val title: String,
    val message: String,
    val isActive: Boolean,
    /** Toute la ligne ; sinon seulement les arrêts nommés. */
    val wholeLine: Boolean,
    val stops: List<String> = emptyList(),
    /** La période en cours puis les suivantes (huit au plus). */
    val periods: List<Period>,
    val periodCount: Int = periods.size,
    val updatedAt: Date? = null,
) {
    enum class Severity { blocked, disrupted, info }
    enum class Cause { works, disruption, information }
    data class Period(val begin: Date, val end: Date)

    /** Le niveau pour les couleurs et les pastilles. */
    val level: TrafficLevel
        get() = when (severity) {
            Severity.blocked -> if (wholeLine) TrafficLevel.blocked else TrafficLevel.disrupted
            Severity.disrupted -> TrafficLevel.disrupted
            Severity.info -> TrafficLevel.normal
        }

    /** Le message sans répéter le titre quand PRIM le met en première ligne. */
    val text: String
        get() {
            val lines = message.split("\n").filter { it.isNotEmpty() }
            val first = lines.firstOrNull() ?: return message
            if (title.isEmpty() || !TrafficLine.fold(first).contains(TrafficLine.fold(title))) return message
            return lines.drop(1).joinToString("\n")
        }

    companion object {
        fun from(json: JsonObject): TrafficDisruption? {
            val id = json.string("id") ?: return null
            val short = json.string("title") ?: ""
            val full = json.string("fullTitle") ?: ""
            val periods = (json.array("periods") ?: JsonArray(emptyList())).mapNotNull { element ->
                val p = element as? JsonObject ?: return@mapNotNull null
                val begin = p.string("begin")?.let(ServerCoding::parseDate) ?: return@mapNotNull null
                val end = p.string("end")?.let(ServerCoding::parseDate) ?: return@mapNotNull null
                Period(begin, end)
            }
            return TrafficDisruption(
                id = id,
                severity = Severity.entries.firstOrNull { it.name == json.string("level") } ?: Severity.info,
                cause = Cause.entries.firstOrNull { it.name == json.string("cause") } ?: Cause.information,
                title = short.ifEmpty { full }, message = json.string("message") ?: "",
                isActive = json.bool("active") ?: false, wholeLine = json.bool("wholeLine") ?: true,
                stops = json.array("stops")?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList(),
                periods = periods, periodCount = json.int("periodCount") ?: periods.size,
                updatedAt = json.string("updatedAt")?.let(ServerCoding::parseDate),
            )
        }
    }
}

/** Les textes de l'info trafic : quand une perturbation finit ou commence, ses créneaux. */
object TrafficFeedText {
    /** Jours entre aujourd'hui et cette date, à l'heure de Paris (0 : aujourd'hui, 1 : demain). */
    fun dayOffset(date: Date, now: Date): Int {
        val start = date(now)
        val day = date(date)
        return ChronoUnit.DAYS.between(start, day).toInt()
    }

    private fun date(d: Date): LocalDate = ZonedDateTime.ofInstant(d.instant, PARIS).toLocalDate()

    /** « sam. 13 déc. » (« Sat 13 Dec » en anglais). */
    fun dayName(date: Date): String {
        return DateTimeFormatter.ofPattern("EEE d MMM", L10n.locale).withZone(PARIS).format(date.instant)
    }

    /** « 22:00 » (aujourd'hui), « demain 5:30 », « sam. 13 déc. 5:30 ». */
    fun moment(date: Date, now: Date): String {
        val time = LigneFormat.time(date)
        return when (dayOffset(date, now)) {
            0 -> time
            1 -> tr("demain %@", time)
            else -> "${dayName(date)} $time"
        }
    }

    /** En cours : « jusqu'à 23:00 » ; à venir : « à partir de 17:00 ». */
    fun `when`(disruption: TrafficDisruption, now: Date): String? {
        disruption.periods.firstOrNull { it.begin <= now && now < it.end }?.let { return tr("jusqu'à %@", moment(it.end, now)) }
        val next = disruption.periods.firstOrNull { it.begin > now } ?: return null
        return tr("à partir de %@", moment(next.begin, now))
    }

    /** Un créneau : « 22:00 → demain 5:30 ». */
    fun range(period: TrafficDisruption.Period, now: Date): String = "${moment(period.begin, now)} → ${moment(period.end, now)}"

    /** Les arrêts touchés : « Arrêts touchés : Châtelet, Louvre - Rivoli ». */
    fun stops(disruption: TrafficDisruption): String? {
        if (disruption.stops.isEmpty()) return null
        val shown = disruption.stops.take(12).joinToString(", ")
        val more = disruption.stops.size - 12
        val list = if (more > 0) tr("%@ et %@ autres", shown, more) else shown
        return if (disruption.stops.size == 1) tr("Arrêt touché : %@", list) else tr("Arrêts touchés : %@", list)
    }
}

/** Les lignes du voyageur : celles qu'il prend le plus souvent (trajets des trois derniers mois), puis les plus récentes. */
object MyLines {
    fun from(trips: List<TripRecord>, now: Date, limit: Int = 8): List<LineInfo> {
        val since = now - 90.0 * 86_400
        data class Entry(val line: LineInfo, val count: Int, val last: Date)
        val counts = LinkedHashMap<String, Entry>()
        for (trip in trips) {
            if (trip.start < since) continue
            for (line in trip.lines) {
                if (line.mode == TransitMode.other || line.code.isEmpty()) continue
                val key = CommunityReport.lineKey(line)
                val previous = counts[key]
                counts[key] = Entry(previous?.line ?: line, (previous?.count ?: 0) + 1, maxOf2(previous?.last ?: Date.distantPast, trip.start))
            }
        }
        return counts.values.sortedWith { a, b -> if (a.count != b.count) b.count.compareTo(a.count) else b.last.compareTo(a.last) }
            .take(limit).map { it.line }
    }
}

/** Les liens de l'info trafic vers l'extérieur. */
object TrafficLinks {
    /** La recherche « en direct » de X sur la ligne. */
    fun liveSearch(line: LineInfo): HttpUrl? {
        val code = line.code.trim()
        if (code.isEmpty()) return null
        val tag = code.filter { it.isLetterOrDigit() }
        val query = when (line.mode) {
            TransitMode.metro -> "#Ligne$tag OR \"ligne $code\" OR \"métro $code\""
            TransitMode.rer -> "#RER$tag OR \"RER $code\""
            TransitMode.train -> "#Ligne$tag OR \"ligne $code\" transilien"
            TransitMode.tram -> {
                val name = if (code.uppercase().startsWith("T")) code else "T$code"
                "#${name.filter { it.isLetterOrDigit() }} OR \"tram $name\""
            }
            TransitMode.bus -> "\"bus $code\" OR \"ligne $code\""
            TransitMode.cable, TransitMode.other -> "\"${line.displayName}\""
        }
        return "https://x.com/search".toHttpUrlOrNull()?.newBuilder()?.addQueryParameter("q", query)?.addQueryParameter("f", "live")?.build()
    }
}

/**
 * Ce qu'une ligne affiche (onglet Trafic, accueil, page d'une ligne, guidage), d'après l'info trafic de toutes les
 * lignes et l'état officiel des lignes. L'info trafic passe d'abord.
 */
data class TrafficRow(val headline: String, val details: List<String>, val tone: Tone, val level: TrafficLevel) {
    enum class Tone { normal, warning, blocked }

    companion object {
        /** L'état officiel, s'il passe avant l'info trafic (sinon null). */
        fun officialFirst(status: LineStatus?, found: TrafficLine?): LineStatus? {
            if (status == null || status.level == TrafficLevel.normal) return null
            if (found == null || !found.isAffectedNow) return status
            return if (status.level == TrafficLevel.blocked && found.level != TrafficLevel.blocked) status else null
        }

        fun describe(line: LineInfo, status: LineStatus?, feed: TrafficFeed?): TrafficRow = describe(status, feed?.line(line))

        /** Avec la ligne de l'info trafic déjà trouvée. */
        fun describe(status: LineStatus?, found: TrafficLine?): TrafficRow {
            officialFirst(status, found)?.let { official ->
                return TrafficRow(
                    if (official.level == TrafficLevel.blocked) tr("Trafic interrompu") else tr("Trafic perturbé"),
                    official.messages, tone(official.level), official.level,
                )
            }
            if (found != null) {
                val details = found.title?.let { listOf(capitalized(it)) } ?: emptyList()
                if (found.level != TrafficLevel.normal) {
                    return TrafficRow(found.summary, details, if (found.works) Tone.warning else tone(found.level), found.level)
                }
                if (found.partial) return TrafficRow(found.summary, details, Tone.warning, TrafficLevel.normal)
                if (found.upcoming > 0) return TrafficRow(tr("Trafic normal"), listOf(found.summary), Tone.normal, TrafficLevel.normal)
            }
            return TrafficRow(tr("Trafic normal"), status?.messages ?: emptyList(), Tone.normal, TrafficLevel.normal)
        }

        /** L'état officiel des lignes, chacune avec cette priorité. */
        fun merged(statuses: List<LineStatus>, feed: TrafficFeed?): List<LineStatus> {
            if (feed == null) return statuses
            val rail = TrafficFeed(feed.updatedAt, feed.lines.filter { it.mode != TransitMode.bus })
            return statuses.map { status ->
                val row = describe(status, rail.line(status.line))
                LineStatus(status.line, row.level, row.details)
            }
        }

        /** Pendant le guidage : l'état officiel avec cette priorité, puis les autres lignes perturbées en ce moment. */
        fun journeyStatuses(official: List<LineStatus>, feed: TrafficFeed?): List<LineStatus> {
            if (feed == null) return official
            val matched = HashSet<String>()
            val statuses = official.map { status ->
                val found = feed.line(status.line)
                if (found != null) matched.add(found.id)
                val row = describe(status, found)
                LineStatus(status.line, row.level, row.details)
            }.toMutableList()
            statuses += feed.lines.filter { it.level != TrafficLevel.normal && it.id !in matched }.map { it.status }
            return statuses
        }

        private fun tone(level: TrafficLevel): Tone = when (level) {
            TrafficLevel.normal -> Tone.normal
            TrafficLevel.disrupted -> Tone.warning
            TrafficLevel.blocked -> Tone.blocked
        }

        private fun capitalized(text: String): String = text.take(1).uppercase() + text.drop(1)
    }
}
