package com.anthoff.ligne.core

/** Chaque alerte est montrée au plus une fois sur ce téléphone. Un départ en retard n'est plus pertinent. */
object AlertPolicy {
    fun pending(alerts: List<ServerAlert>, now: Date, seen: Set<String>,
                enabled: (String, Boolean) -> Boolean): List<ServerAlert> =
        alerts.distinctBy { it.id }.filter { alert ->
            val age = now - alert.createdAt
            if (alert.delivered || alert.id in seen || age < -60) return@filter false
            when (alert.kind) {
                "departure" -> age < 15 * 60 && enabled("departureReminder", false)
                "works" -> age < 6 * 3600 && enabled("weekendWorks", true)
                "strike" -> age < 6 * 3600 && enabled("strikes", true)
                "disruption", "report" -> age < 3600 && enabled("alerts", true)
                else -> false
            }
        }.sortedByDescending { it.createdAt }
}
