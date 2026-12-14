package com.anthoff.ligne.core

import java.util.concurrent.ConcurrentHashMap

/**
 * Les textes de LigneCore dans la langue de l'app. La clé est le texte français (langue de référence), avec %@ à
 * la place de chaque valeur insérée ; la traduction peut les réordonner (%1$@, %2$@). Sans traduction : le français.
 */
fun tr(key: String, vararg values: Any?): String = L10n.text(key, values.map { it.toString() }, spoken = false)

/** Une phrase dite à voix haute : en français fun, une de ses variantes au hasard (l'écran, lui, garde la première). */
fun trSpoken(key: String, vararg values: Any?): String = L10n.text(key, values.map { it.toString() }, spoken = true)

/** Un message envoyé à quelqu'un d'autre (SMS aux proches) : dans la langue de l'app, mais jamais en français fun. */
fun trShared(key: String, vararg values: Any?): String =
    L10n.text(key, values.map { it.toString() }, spoken = false, allowsFun = false)

/**
 * La langue des textes de LigneCore, donnée par l'app au lancement (`L10n.use`). Les traductions sont celles de
 * l'app iPhone (en.lproj/Localizable.strings de LigneCore), lues telles quelles.
 */
object L10n {
    private data class Selected(val language: String, val table: Map<String, String>?, val funny: Boolean)

    @Volatile private var selected = Selected("fr", null, false)
    private val tables = ConcurrentHashMap<String, Map<String, String>>()

    /** La langue « Français fun » de l'app (le même identifiant que sur iPhone, où iOS l'appelle « français (Antarctique) »). */
    const val funIdentifier = "fr-AQ"

    /** « fr », « en », « es », « de » ou « it ». */
    val language: String get() = selected.language

    /** Français fun : tutoiement, vannes, annonces vocales qui chambrent. */
    val isFun: Boolean get() = selected.funny

    /** La langue avec sa région, pour la voix des annonces et les dates (« fr-FR », « en-GB », « es-ES »…). */
    val regionalIdentifier: String
        get() = when (language) {
            "en" -> "en-GB"
            "es" -> "es-ES"
            "de" -> "de-DE"
            "it" -> "it-IT"
            else -> "fr-FR"
        }

    /** Le format des dates (noms des jours et des mois) de la langue de l'app. */
    val locale: java.util.Locale get() = java.util.Locale.forLanguageTag(regionalIdentifier)

    internal val table: Map<String, String>? get() = selected.table

    /** « en », « en-GB », « es_ES »… : la langue traduite ; « fr-AQ » : le français fun ; sinon : le français. */
    fun use(language: String) {
        val funny = isFunIdentifier(language)
        val code = language.takeWhile { it != '-' && it != '_' }.lowercase()
        val table = if (code == "fr" || funny) null else load(code)
        selected = Selected(if (table == null) "fr" else code, table, funny)
    }

    /** « fr-AQ », « fr_AQ » (ou « fun ») : le français fun. */
    fun isFunIdentifier(identifier: String): Boolean {
        val id = identifier.replace('_', '-').lowercase()
        return id == funIdentifier.lowercase() || id == "fun"
    }

    /**
     * Une phrase de l'app dite à voix haute : une de ses variantes fun (séparées par « ‖ »), au hasard ; une phrase
     * sans variante, telle quelle.
     */
    fun spokenVariant(text: String): String {
        if (!text.contains(FunFrench.separator)) return text
        return text.split(FunFrench.separator).random()
    }

    /**
     * Le texte d'une clé dans la langue choisie, valeurs insérées. `spoken` : une variante fun au hasard ;
     * `allowsFun` faux : jamais le français fun (message pour quelqu'un d'autre).
     */
    fun text(key: String, values: List<String>, spoken: Boolean, allowsFun: Boolean = true): String {
        val current = selected
        if (allowsFun && current.funny) {
            FunFrench.texts[key]?.let { funny ->
                val variants = funny.split(FunFrench.separator)
                return fill(if (spoken) variants.random() else variants[0], values)
            }
        }
        return fill(current.table?.get(key) ?: key, values)
    }

    fun load(code: String): Map<String, String>? {
        tables[code]?.let { return it }
        val stream = L10n::class.java.getResourceAsStream("/$code.lproj/Localizable.strings") ?: return null
        val parsed = parseStrings(stream.bufferedReader(Charsets.UTF_8).readText())
        tables[code] = parsed
        return parsed
    }

    /** La traduction dans une langue donnée, quelle que soit celle choisie (tests). */
    fun translate(key: String, values: List<String> = emptyList(), language: String): String {
        val table = load(language) ?: return fill(key, values)
        return fill(table[key] ?: key, values)
    }

    /** Lit un fichier .strings d'Apple : `"clé" = "valeur";`, commentaires `/* */` et `//`. */
    fun parseStrings(text: String): Map<String, String> {
        val out = HashMap<String, String>()
        var i = 0
        val pending = ArrayList<String>(2)
        fun readQuoted(): String {
            val sb = StringBuilder()
            i++ // guillemet ouvrant
            while (i < text.length && text[i] != '"') {
                val c = text[i]
                if (c == '\\' && i + 1 < text.length) {
                    when (val n = text[i + 1]) {
                        'n' -> sb.append('\n')
                        't' -> sb.append('\t')
                        'r' -> sb.append('\r')
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        'U', 'u' -> {
                            val hex = text.substring(i + 2, minOf(text.length, i + 6))
                            hex.toIntOrNull(16)?.let { sb.append(it.toChar()) }
                            i += 4
                        }
                        else -> sb.append(n)
                    }
                    i += 2
                } else {
                    sb.append(c)
                    i++
                }
            }
            i++ // guillemet fermant
            return sb.toString()
        }
        while (i < text.length) {
            val c = text[i]
            when {
                text.startsWith("/*", i) -> {
                    val end = text.indexOf("*/", i + 2)
                    i = if (end < 0) text.length else end + 2
                }
                text.startsWith("//", i) -> {
                    val end = text.indexOf('\n', i)
                    i = if (end < 0) text.length else end + 1
                }
                c == '"' -> pending.add(readQuoted())
                c == ';' -> {
                    if (pending.size == 2) out[pending[0]] = pending[1]
                    pending.clear()
                    i++
                }
                else -> i++
            }
        }
        return out
    }

    /** Remplace %@ (dans l'ordre), %n$@ (la n-ième valeur) et %% (le signe %). */
    fun fill(format: String, values: List<String>): String {
        if (!format.contains('%')) return format
        val result = StringBuilder()
        var next = 0
        var index = 0
        while (index < format.length) {
            val character = format[index]
            if (character != '%') {
                result.append(character)
                index++
                continue
            }
            val rest = index + 1
            if (format.startsWith("%", rest)) {
                result.append('%')
                index += 2
            } else if (format.startsWith("@", rest)) {
                result.append(if (next < values.size) values[next] else "")
                next++
                index += 2
            } else {
                val dollar = format.indexOf('$', rest)
                val position = if (dollar > rest) format.substring(rest, dollar).toIntOrNull() else null
                if (position != null && format.startsWith("@", dollar + 1)) {
                    result.append(if (position >= 1 && position <= values.size) values[position - 1] else "")
                    index = dollar + 2
                } else {
                    result.append(character)
                    index++
                }
            }
        }
        return result.toString()
    }
}
