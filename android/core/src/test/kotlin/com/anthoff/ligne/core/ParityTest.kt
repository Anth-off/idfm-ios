package com.anthoff.ligne.core

import kotlin.test.*

class ParityTest {
    private val now = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.metro, "Ligne", "111111", "FFFFFF", "Jardin")
    private val stations = listOf(
        StopTime("a", "Marché", null, now, now),
        StopTime("b", "Atelier", null, now + 300, now + 320),
        StopTime("c", "Jardin", null, now + 600, now + 600),
    )
    private val leg = Leg("leg", Leg.Kind.transit, now, now + 600, null, null, line, stations)
    private val route = Journey("trip", now, now + 600, 0, 0.0, null, null, listOf(leg))
    private fun record(at: Date) = TripRecord(at.instant.toString(), at, at + 600, "Marché", "Jardin",
        listOf(line), TripRecord.Source.guidance)

    @Test fun tunnelSavingsStopBeforeAlightingAndOnSignalRecovery() {
        val power = TunnelPower()
        fun test(t: Int, left: Int = 3, gps: Boolean = false) =
            power.update(now + t, true, TransitMode.metro, null, left, gps)
        assertFalse(test(0))
        assertFalse(test(89))
        assertTrue(test(90))
        assertTrue(test(209))
        assertFalse(test(210))
        assertTrue(test(230))
        assertFalse(test(231, left = 1))
        assertFalse(test(232))
        assertTrue(test(322))
        assertFalse(test(323, gps = true))
        assertFalse(test(324))
    }

    @Test fun noGpsSavingsOnTheStreetOrDuringTransfer() {
        val power = TunnelPower()
        for (elapsed in 0..250) {
            assertFalse(power.update(now + elapsed, true, TransitMode.bus, null, 4, false))
            assertFalse(power.update(now + elapsed, false, TransitMode.metro, null, 4, false))
        }
    }

    @Test fun backgroundMessagesAreRecentUniqueAndRespectPreferences() {
        fun alert(key: String, kind: String = "report", age: Int = 0) = ServerAlert(key, kind, "Avis", "", now - age, false)
        val active = alert("a")
        val list = listOf(active, active, alert("b").copy(delivered = true), alert("c", age = 4000),
            alert("old", "departure", 1000), alert("soon", "departure", 40), alert("seen"), alert("other", "unknown"))
        assertEquals(listOf(active), AlertPolicy.pending(list, now, setOf("seen")) { _, default -> default })
        assertEquals(listOf("soon"), AlertPolicy.pending(list, now, setOf("seen")) { k, _ -> k == "departureReminder" }.map { it.id })
    }

    @Test fun activeRideRoundTrip() {
        val state = ActiveRide(route, route.arrival, setOf("leg"), now, listOf(leg))
        val data = Http.json.encodeToString(ActiveRide.serializer(), state)
        val decoded = Http.json.decodeFromString(ActiveRide.serializer(), data)
        assertEquals(state, decoded)
        assertTrue(decoded.resumable(now + 20))
        assertFalse(decoded.resumable(route.arrival))
        assertFalse(decoded.resumable(now - 70))
        assertFalse(decoded.copy(saved = now - 7 * 3600).resumable(now))
    }

    @Test fun stationCorrectionAdjustsFollowingArrival() {
        val corrected = route.confirmedStation(0, 1, now + 390)
        val stops = corrected.legs.single().stops
        assertEquals(now + 390, stops[1].arrival)
        assertEquals(now + 405, stops[1].departure)
        assertTrue(stops.last().arrival > route.arrival)
        assertEquals(route, route.confirmedStation(0, -1, now))
        assertEquals(route, route.confirmedStation(3, 0, now))
    }

    @Test fun alternativeIsRemovedAfterTheStation() {
        val offer = RideAlternative(route, "Retard", leg.id, "b")
        assertTrue(offer.valid(TripTracker.progress(route, now + 60), now + 60))
        assertFalse(offer.valid(TripTracker.progress(route, now + 400), now + 400))
        assertFalse(offer.valid(TripTracker.progress(route, now + 601), now + 601))
    }

    @Test fun alternativeBeforeDepartureNeverInterruptsARide() {
        val offer = RideAlternative(route, "Autre départ", null, null)
        assertTrue(offer.valid(TripTracker.progress(route, now - 140), now - 140))
        assertFalse(offer.valid(TripTracker.progress(route, now + 25), now + 25))
    }

    @Test fun manualValidationHasAnIsoDateAndKeepsTheExit() {
        val value = NavigoValidation(now, station = "Atelier", exit = "Jardin", lines = listOf(line))
        val text = AccountWire.validation(value)
        assertTrue(text.contains('T') && text.contains('Z'))
        assertEquals(value, AccountWire.validation(text))
    }

    @Test fun distinctValidationsInOneSecondHaveUniqueKeys() {
        val one = NavigoValidation(now)
        val two = NavigoValidation(Date.ofMillis(now.epochMillis + 300))
        val trips = Expenses.trips(listOf(one, two), emptyList())
        assertEquals(2, trips.map { it.id }.distinct().size)
    }

    @Test fun tripStatsUseCalendarMonthsAndIgnoreInputOrder() {
        val at = now.instant.atZone(PARIS).withDayOfMonth(1).withHour(12)
        val records = listOf(2L, 0L, -1L, 1L, 5L).map { record(Date.ofMillis(at.plusDays(it).toInstant().toEpochMilli())) }
        val stats = TravelStats(records, Date.ofMillis(at.plusDays(9).toInstant().toEpochMilli()),
            TravelStats.Period.month, TransportPass.tickets, false)
        assertEquals(4, stats.count)
        assertEquals(3, stats.streak)
        assertEquals(stats.count, stats.week.sum())
        assertEquals(stats.count, stats.hours.sum())
        assertEquals(1, stats.lines.size)
    }

    @Test fun emptyStatsHaveNoInventedRecords() {
        val stats = TravelStats(emptyList(), now, TravelStats.Period.all, TransportPass.tickets, true)
        assertEquals(0, stats.streak)
        assertNull(stats.longest)
        assertNull(stats.best)
        assertNull(stats.earliest)
        assertNull(stats.farthest)
    }

    @Test fun lastRideRemindersNeverFireInThePast() {
        assertTrue(LastDeparture.reminders(route, now).isEmpty())
        assertEquals(1, LastDeparture.reminders(route, now - 900).size)
        assertEquals(2, LastDeparture.reminders(route, now - 3600).size)
        assertNull(LastDeparture.latest(listOf(route), now + 1))
    }
}
