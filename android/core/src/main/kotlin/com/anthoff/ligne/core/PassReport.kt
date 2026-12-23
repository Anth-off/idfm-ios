package com.anthoff.ligne.core

import java.time.LocalDate

/** Les bornes suivent les journées de Paris, y compris les changements d'heure. */
data class PassReport(
    val days: Int,
    val current: Period,
    val previous: Period,
    val bars: List<Int>,
    val firstDay: LocalDate,
) {
    class Period(groups: List<List<TripRecord>>) {
        val trips = groups.flatten()
        val count = groups.size
        val connections = groups.count { it.size > 1 }
        private val rides = groups.mapNotNull { group ->
            if (group.any { it.end <= it.start }) null else group.first().copy(
                end = group.maxOf { it.end }, destination = group.last().destination)
        }
        val carbon = CarbonFootprint.summary(trips)
        // Additionner les secondes avant l'arrondi. Une validation seule ne mesure pas une durée.
        val duration = rides.takeIf { it.isNotEmpty() }?.sumOf { it.duration }
        val minutes = duration?.let(LigneFormat::minutes)
        val averageDuration = duration?.div(rides.size)
        val stops = trips.sumOf { trip -> trip.stops?.let { ((trip.alightedAt ?: it.lastIndex) + 1).coerceIn(0, it.size) } ?: 0 }
        val lines = groups.flatMap { group -> group.flatMap { it.lines }.filter { it.code.isNotBlank() }
            .distinctBy { it.mode to it.code } }.groupBy { it.mode to it.code }.values.sortedByDescending { it.size }
        val delays = groups.mapNotNull { it.last().arrivalDelay }.filter { it.isFinite() }
        val withinFiveMinutes = delays.count { it <= 300 }
        val onTime = if (delays.isEmpty()) null else 100 * withinFiveMinutes / delays.size
        private val departures = groups.map { it.first().start.instant.atZone(PARIS) }
        val byHour = IntArray(24).apply { departures.forEach { this[it.hour]++ } }.toList()
        val byWeekday = IntArray(7).apply { departures.forEach { this[it.dayOfWeek.value - 1]++ } }.toList()
        private val dates = departures.map { it.toLocalDate() }.distinct().sorted()
        val activeDays = dates.size
        val longestStreak = dates.foldIndexed(0 to 0) { i, (best, streak), day ->
            val length = if (i > 0 && dates[i - 1].plusDays(1) == day) streak + 1 else 1
            maxOf(best, length) to length
        }.first
        val longest = rides.maxByOrNull { it.end - it.start }
    }

    companion object {
        fun make(records: List<TripRecord>, now: Date, days: Int): PassReport {
            require(days in listOf(7, 30, 90))
            val today = now.instant.atZone(PARIS).toLocalDate()
            val first = today.minusDays(days - 1L)
            val limit = first.minusDays(days.toLong())
            val buckets = IntArray(if (days == 7) 7 else 15)
            val current = mutableListOf<List<TripRecord>>()
            val previous = mutableListOf<List<TripRecord>>()
            Expenses.fares(records.filter { it.start <= now }).forEach { record ->
                val date = record.first().start.instant.atZone(PARIS).toLocalDate()
                if (date >= first) {
                    current += record
                    buckets[((date.toEpochDay() - first.toEpochDay()) * buckets.size / days).toInt()]++
                } else if (date >= limit) previous += record
            }
            return PassReport(days, Period(current), Period(previous), buckets.toList(), first)
        }
    }
}
