package com.anthoff.ligne.core

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import kotlin.math.floor

// Les petites briques de Swift dont le port a besoin, pour garder le code proche de LigneCore.

typealias TimeInterval = Double

/** Un instant, en secondes depuis 1970 (comme `Date` en Swift : on y ajoute des secondes, on en soustrait). */
@Serializable(with = DateSerializer::class)
@JvmInline
value class Date(val seconds: Double) : Comparable<Date> {
    operator fun plus(interval: TimeInterval) = Date(seconds + interval)
    operator fun minus(interval: TimeInterval) = Date(seconds - interval)
    operator fun minus(other: Date): TimeInterval = seconds - other.seconds
    operator fun plus(interval: Int) = Date(seconds + interval)
    operator fun minus(interval: Int) = Date(seconds - interval)
    fun timeIntervalSince(other: Date): TimeInterval = seconds - other.seconds
    fun addingTimeInterval(interval: TimeInterval) = Date(seconds + interval)
    val timeIntervalSince1970: Double get() = seconds
    val epochMillis: Long get() = Math.round(seconds * 1000)
    val instant: Instant get() = Instant.ofEpochMilli(epochMillis)
    override fun compareTo(other: Date) = seconds.compareTo(other.seconds)
    override fun toString() = instant.toString()

    companion object {
        fun now() = Date(System.currentTimeMillis() / 1000.0)
        fun ofMillis(millis: Long) = Date(millis / 1000.0)
        fun of(instant: Instant) = Date(instant.toEpochMilli() / 1000.0)
        val distantPast = Date(-62135769600.0)
        val distantFuture = Date(64092211200.0)
        /** Référence de Swift (1er janvier 2001), pour lire les dates encodées par défaut par `JSONEncoder`. */
        const val REFERENCE = 978307200.0
    }
}

object DateSerializer : KSerializer<Date> {
    override val descriptor = PrimitiveSerialDescriptor("Date", PrimitiveKind.DOUBLE)
    override fun serialize(encoder: Encoder, value: Date) = encoder.encodeDouble(value.seconds)
    override fun deserialize(decoder: Decoder) = Date(decoder.decodeDouble())
}

/** Dates au format ISO 8601 (« 2026-12-13T08:30:00Z »), comme `.iso8601` en Swift. */
object IsoDateSerializer : KSerializer<Date> {
    override val descriptor = PrimitiveSerialDescriptor("IsoDate", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: Date) =
        encoder.encodeString(Instant.ofEpochSecond(floor(value.seconds).toLong()).toString())
    override fun deserialize(decoder: Decoder) = Date.of(Instant.parse(decoder.decodeString()))
}

val PARIS: ZoneId = ZoneId.of("Europe/Paris")
val FRENCH: Locale = Locale.FRANCE

/** `folding(options: [.caseInsensitive, .diacriticInsensitive])` : « Châtelet » → « chatelet ». */
fun String.folded(): String =
    Normalizer.normalize(this, Normalizer.Form.NFD).replace(DIACRITICS, "").lowercase(FRENCH)

private val DIACRITICS = Regex("\\p{Mn}+")

/** Les mots d'un texte, sans accents ni majuscules (séparés par tout ce qui n'est pas lettre ou chiffre). */
fun String.words(): List<String> = folded().split(NON_ALNUM).filter { it.isNotEmpty() }

private val NON_ALNUM = Regex("[^\\p{L}\\p{N}]+")

fun String.trimmed(): String = trim()

/** Nil quand vide (après les espaces retirés). */
fun String?.nonEmpty(): String? = this?.trim()?.takeIf { it.isNotEmpty() }

/** Comparaison « numérique » de Swift (`.numeric`) : « 3 » < « 3B » < « 4 » < « 10 ». */
fun naturalCompare(a: String, b: String): Int {
    var i = 0
    var j = 0
    while (i < a.length && j < b.length) {
        val ca = a[i]
        val cb = b[j]
        if (ca.isDigit() && cb.isDigit()) {
            var ei = i
            while (ei < a.length && a[ei].isDigit()) ei++
            var ej = j
            while (ej < b.length && b[ej].isDigit()) ej++
            val na = a.substring(i, ei).trimStart('0')
            val nb = b.substring(j, ej).trimStart('0')
            if (na.length != nb.length) return na.length - nb.length
            val c = na.compareTo(nb)
            if (c != 0) return c
            i = ei
            j = ej
        } else {
            val c = ca.compareTo(cb)
            if (c != 0) return c
            i++
            j++
        }
    }
    return (a.length - i) - (b.length - j)
}

/** `Double.rounded()` de Swift : au plus proche, la moitié loin de zéro. */
fun Double.roundedSwift(): Double = if (this >= 0) floor(this + 0.5) else -floor(-this + 0.5)

/** `Int(x.rounded())`. */
fun Double.roundToIntSwift(): Int = roundedSwift().toInt()

fun <T> List<T>.second(): T = this[1]

/** `max(a, b)` qui accepte des comparables quelconques (dates…). */
fun <T : Comparable<T>> maxOf2(a: T, b: T): T = if (a >= b) a else b
fun <T : Comparable<T>> minOf2(a: T, b: T): T = if (a <= b) a else b

/** `String(format: "%.6f", locale: en_US_POSIX, …)`. */
fun posix(format: String, vararg args: Any?): String = String.format(Locale.US, format, *args)

/** Copie de la liste où l'élément `index` est remplacé (les `mutating` de Swift sur un élément de tableau). */
inline fun <T> List<T>.replacing(index: Int, transform: (T) -> T): List<T> =
    toMutableList().also { it[index] = transform(it[index]) }

fun Journey.withLeg(index: Int, transform: (Leg) -> Leg): Journey = copy(legs = legs.replacing(index, transform))

fun Leg.withStop(index: Int, transform: (StopTime) -> StopTime): Leg = copy(stops = stops.replacing(index, transform))

/** `"\(double)"` de Swift : « 1765612800.0 », jamais d'exposant pour les dates. */
fun swiftDescription(value: Double): String {
    if (value.isNaN() || value.isInfinite()) return value.toString()
    val plain = java.math.BigDecimal(value.toString()).stripTrailingZeros().toPlainString()
    return if (plain.contains('.')) plain else "$plain.0"
}
