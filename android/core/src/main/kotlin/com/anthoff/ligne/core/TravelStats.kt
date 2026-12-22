package com.anthoff.ligne.core

import java.time.LocalDate
import java.time.YearMonth

/** Comptage par trajet tarifé, avec les correspondances et les changements de mois à l'heure de Paris. */
class TravelStats(records: List<TripRecord>, now: Date, period: Period, pass: TransportPass, reduced: Boolean) {
    enum class Period { month, year, all }
    private val today = now.instant.atZone(PARIS).toLocalDate()
    private fun day(t: TripRecord) = t.start.instant.atZone(PARIS).toLocalDate()
    val trips = records.filter { trip ->
        when (period) {
            Period.month -> YearMonth.from(day(trip)) == YearMonth.from(today)
            Period.year -> day(trip).year == today.year
            Period.all -> true
        }
    }.sortedBy { it.start }
    private val groups = Expenses.fares(trips).map { it.first() }
    val count = groups.size
    val transit = trips.sumOf { it.duration }
    val footprint = CarbonFootprint.summary(trips)
    val spent = trips.groupBy { YearMonth.from(day(it)) }.values.sumOf { batch ->
        Expenses.month(batch.first().start, batch, pass, reduced).spent
    }
    val lines = trips.flatMap { it.lines }.groupBy { it.mode to it.code }.values.sortedByDescending { it.size }
    val stations = trips.flatMap { listOf(it.origin, it.destination) }.filter { it.isNotBlank() && it != "Validation Navigo" }
        .groupingBy { it }.eachCount().entries.sortedByDescending { it.value }.take(8)
    val days = groups.groupingBy { day(it) }.eachCount()
    val best = days.maxByOrNull { it.value }
    val hours = List(24) { h -> groups.count { it.start.instant.atZone(PARIS).hour == h } }
    val week = List(7) { i -> groups.count { day(it).dayOfWeek.value == i + 1 } }
    val longest = trips.filter { it.duration > 0 }.maxByOrNull { it.duration }
    val farthest = trips.filter { (it.distance ?: 0.0) > 0 }.maxByOrNull { it.distance ?: 0.0 }
    val earliest = groups.minByOrNull { it.start.instant.atZone(PARIS).toLocalTime() }
    val latest = groups.maxByOrNull { it.start.instant.atZone(PARIS).toLocalTime() }
    val streak: Int
    init {
        var previous: LocalDate? = null
        var current = 0
        var record = 0
        for (day in days.keys.sorted()) {
            current = if (previous?.plusDays(1) == day) current + 1 else 1
            previous = day
            record = maxOf(record, current)
        }
        streak = record
    }

    /** Le catalogue du réseau est le même que sur iPhone. */
    fun collection(mode: TransitMode): Map<String, Int> {
        val codes = when (mode) {
            TransitMode.metro -> (1..14).flatMap { if (it == 3 || it == 7) listOf("$it", "${it}B") else listOf("$it") }
            TransitMode.rer -> ('A'..'E').map { it.toString() }
            TransitMode.tram -> (1..14).flatMap { if (it == 3) listOf("T3A", "T3B") else listOf("T$it") }
            else -> emptyList()
        }
        val taken = trips.flatMap { it.lines }.filter { it.mode == mode }.groupingBy {
            it.code.uppercase().replace(" ", "").replace("BIS", "B")
        }.eachCount()
        return codes.associateWith { taken[it] ?: 0 }
    }
}
