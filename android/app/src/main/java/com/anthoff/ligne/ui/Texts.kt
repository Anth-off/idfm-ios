package com.anthoff.ligne.ui

import android.content.Context
import android.os.LocaleList
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.core.FunFrench
import com.anthoff.ligne.core.L10n
import java.util.Locale

/**
 * Les textes de l'app, comme sur iPhone : la clé est le texte français et les traductions sont les fichiers de l'app
 * iPhone (Ligne/<langue>.lproj/Localizable.strings), copiés tels quels dans l'APK. Le français fun a son propre
 * fichier (fr-AQ), partiel : une clé sans texte fun reste en français normal.
 */
object Texts {
    data class Choice(val id: String, val name: String)

    /** Les langues de l'app, dans le réglage Langue (leur nom dans leur langue). */
    val choices = listOf(
        Choice("fr", "Français"),
        Choice(L10n.funIdentifier, "Français fun"),
        Choice("en", "English"),
        Choice("es", "Español"),
        Choice("de", "Deutsch"),
        Choice("it", "Italiano"),
    )

    private const val KEY = "app.language"
    private val spoken = setOf("fr", "en", "es", "de", "it")

    @Volatile private var table: Map<String, String>? = null
    @Volatile private var code: String = "fr"

    /** Change à chaque changement de langue : l'app se redessine dans la nouvelle (sans redémarrer, contrairement à iOS). */
    var revision by mutableIntStateOf(0)
        private set

    /** La langue choisie dans les réglages ; vide : celle de l'Android. */
    var chosen by mutableStateOf("")
        private set

    fun init(context: Context) {
        chosen = context.getSharedPreferences("ligne", Context.MODE_PRIVATE).getString(KEY, "") ?: ""
        apply(context.applicationContext)
    }

    fun choose(context: Context, id: String) {
        context.getSharedPreferences("ligne", Context.MODE_PRIVATE).edit().putString(KEY, id).apply()
        chosen = id
        apply(context.applicationContext)
    }

    private fun apply(context: Context) {
        L10n.use(chosen.ifEmpty { system() })
        val code = if (L10n.isFun) L10n.funIdentifier else L10n.language
        this.code = code
        table = if (code == "fr") null else load(context, code)
        revision++
    }

    /** La première langue de l'Android que l'app parle ; aucune : le français (la langue de référence, comme sur iPhone). */
    fun system(): String {
        val locales = LocaleList.getDefault()
        for (i in 0 until locales.size()) {
            val code = locales[i].language
            if (code in spoken) return code
        }
        return "fr"
    }

    private fun load(context: Context, code: String): Map<String, String> {
        fun read(file: String) = runCatching {
            context.assets.open("lproj/$code/$file.strings").bufferedReader(Charsets.UTF_8).use { L10n.parseStrings(it.readText()) }
        }.getOrDefault(emptyMap())
        // Les traductions partagées sont prioritaires dès qu’elles existent dans l’app iPhone.
        return if (code == L10n.funIdentifier) read("Localizable") else read("Android") + read("Localizable")
    }

    /** Pour les dates : les noms des jours et des mois dans la langue de l'app. */
    val locale: Locale get() = L10n.locale

    /** Le texte d'une clé, valeurs insérées ; à l'écran, la première variante d'un texte fun. */
    fun text(key: String, values: List<String>): String {
        val format = table?.get(key) ?: AndroidTexts.get(code, key) ?: key
        return fill(format.substringBefore(FunFrench.separator), values)
    }

    /** Une phrase dite à voix haute : en français fun, une de ses variantes au hasard. */
    fun spokenText(key: String, values: List<String>): String {
        val format = table?.get(key) ?: AndroidTexts.get(code, key) ?: key
        return fill(L10n.spokenVariant(format), values)
    }

    /**
     * Remplace les valeurs des textes de l'iPhone : %@ et %lld (dans l'ordre), %1$@ et %2$lld (à leur rang),
     * %% (le signe %).
     */
    fun fill(format: String, values: List<String>): String {
        if (!format.contains('%')) return format
        val out = StringBuilder()
        var next = 0
        var i = 0
        while (i < format.length) {
            val c = format[i]
            if (c != '%') {
                out.append(c)
                i++
                continue
            }
            if (i + 1 < format.length && format[i + 1] == '%') {
                out.append('%')
                i += 2
                continue
            }
            var j = i + 1
            var position: Int? = null
            val digits = StringBuilder()
            while (j < format.length && format[j].isDigit()) digits.append(format[j++])
            if (digits.isNotEmpty() && j < format.length && format[j] == '$') {
                position = digits.toString().toInt()
                j++
            } else {
                j = i + 1
            }
            val rest = format.substring(j)
            val length = when {
                rest.startsWith("@") -> 1
                rest.startsWith("lld") -> 3
                rest.startsWith("ld") -> 2
                rest.startsWith("d") -> 1
                else -> 0
            }
            if (length == 0) {
                out.append(c)
                i++
                continue
            }
            val value = if (position != null) values.getOrNull(position - 1) else values.getOrNull(next++)
            out.append(value ?: "")
            i = j + length
        }
        return out.toString()
    }
}

/** Un texte de l'app dans la langue choisie : `t("Rappel à %@", heure)`. */
fun t(key: String, vararg values: Any?): String = Texts.text(key, values.map { it?.toString() ?: "" })

/** Une phrase de l'app dite à voix haute (une variante fun au hasard en français fun). */
fun ts(key: String, vararg values: Any?): String = Texts.spokenText(key, values.map { it?.toString() ?: "" })
