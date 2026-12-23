package com.anthoff.ligne.core

import kotlin.test.*

class AndroidJourneyTest {
    private val now = Date.ofMillis(1_000_000_000_000L)
    private fun trip(at: Date) = TripRecord("exemple", at, at + 1800, "Départ", "Arrivée", emptyList(),
        TripRecord.Source.guidance, distance = 3200.0, plannedArrival = at + 1750, arrivalDelay = 50.0,
        stops = listOf(TripRecord.Stop("Jardin", at + 600, at + 590, 1500.0)), validations = listOf(at))

    @Test fun demoFindsTheSamePlaceByNameAndAddress() = kotlinx.coroutines.test.runTest {
        val service = DemoService()
        val place = DemoService.catalog.first { !it.label.contains(it.name) }
        for (text in listOf(place.name, place.label)) {
            assertTrue(service.places(text, null).any { it.id == place.id })
        }
    }

    @Test fun demoUsesTheSameDecoderAsTheNetwork() {
        val records = DemoService.loadRecordedJourneys()
        assertTrue(records.any { it.isWorthShowing && it.transitLegs.isNotEmpty() })
        assertTrue(records.all { it.arrival > it.departure })
    }

    @Test fun reportPeriodsDoNotOverlap() {
        for (days in listOf(7, 30, 90)) {
            val today = now.instant.atZone(PARIS).toLocalDate()
            val lower = Date.of(today.minusDays(days - 1L).atStartOfDay(PARIS).toInstant())
            val before = Date.of(today.minusDays(2 * days - 1L).atStartOfDay(PARIS).toInstant())
            val report = PassReport.make(listOf(lower, now, now + 1, lower - 1, before, before - 1).map(::trip), now, days)
            assertEquals(2, report.current.count)
            assertEquals(2, report.previous.count)
            assertEquals(2, report.bars.sum())
            assertEquals(60, report.current.minutes)
            assertEquals(100, report.current.onTime)
        }
    }

    @Test fun emptyReportInventsNoPunctuality() {
        val report = PassReport.make(emptyList(), now, 30)
        assertNull(report.current.onTime)
        assertNull(report.current.longest)
        assertEquals(0, report.bars.sum())
    }

    @Test fun reportRoundsOnceAndSkipsUnknownDurations() {
        val first = trip(now - 600).copy(end = now - 495)
        val second = trip(now - 300).copy(end = now - 195)
        val validation = trip(now).copy(end = now, distance = null, arrivalDelay = null)
        val period = PassReport.make(listOf(first, second, validation), now, 7).current
        assertEquals(4, period.minutes)
        assertEquals(105.0, period.averageDuration)
        assertEquals(210.0, period.duration)
        assertEquals(2, period.withinFiveMinutes)
        val unknown = PassReport.make(listOf(validation), now, 7).current
        assertNull(unknown.duration)
        assertNull(unknown.averageDuration)
        assertNull(unknown.minutes)
        assertEquals(0, unknown.carbon.trips)
    }

    @Test fun reportCountsOneDeparturePerJourneyOnLocalDays() {
        val today = now.instant.atZone(PARIS).toLocalDate()
        val first = today.minusDays(3).atStartOfDay(PARIS).plusMinutes(15)
        val series = listOf(0L, 1L, 3L).map { trip(Date.of(first.plusDays(it).toInstant())) }
        val report = PassReport.make(series.reversed(), now, 7).current
        assertEquals(2, report.longestStreak)
        assertEquals(3, report.activeDays)
        assertEquals(3, report.byHour.first())
        assertEquals(1, report.byWeekday[today.dayOfWeek.value - 1])
        assertEquals(report.count, report.byWeekday.sum())
    }

    @Test fun connectionCountsOnceWithFinalArrivalOnly() {
        val first = trip(now - 5000).copy(journey = "correspondance", arrivalDelay = 600.0)
        val last = trip(now - 2800).copy(journey = first.journey, arrivalDelay = 300.0)
        val period = PassReport.make(listOf(first, last), now, 7).current
        assertEquals(1, period.count)
        assertEquals(1, period.connections)
        assertEquals(100, period.onTime)
        assertEquals(1, period.byHour.sum())
        assertEquals(1, period.byWeekday.sum())
        assertEquals(4000.0, period.duration)
    }

    @Test fun iphoneSyncDatesIncludeNestedObjects() {
        val record = trip(now + 0.125)
        val wire = AccountWire.trip(record)
        assertTrue(wire.contains("T") && wire.contains("Z"))
        assertEquals(record, AccountWire.trip(wire))
        assertEquals(now, AccountWire.validation("""{"date":"${now.instant}"}""").date)
    }

    @Test fun concurrentEditIsNotOverwritten() {
        val incoming = SyncRecord("place", "home", 100, true)
        assertTrue(AccountWire.accept(incoming, null))
        assertFalse(AccountWire.accept(incoming, incoming.copy(updatedAt = 101)))
        assertTrue(AccountWire.accept(incoming, incoming.copy(updatedAt = 99)))
    }

    @Test fun noFalseStopWhenSpeedWasMeasuredAfterTheEvent() {
        val leg = Leg("test", Leg.Kind.transit, now, now + 600, null, null)
        assertFalse(SensorStopCheck.gpsAllowsStop(leg, Coordinate(0.0, 0.0), 8.0, 12.0, now, now - 5))
        assertTrue(SensorStopCheck.gpsAllowsStop(leg, Coordinate(0.0, 0.0), 8.0, 12.0, now, now + 130))
    }

    @Test fun rotationAndFrozenLocation() {
        val point = Coordinate(0.0, 0.0)
        assertTrue(FrozenFix.isFrozen(point, point, 0.0, -1.0))
        assertFalse(FrozenFix.isFrozen(point, point, 8.0, 0.0))
        val vector = Vector3(1.0, 2.0, 3.0)
        assertEquals(vector, MotionFrame.world(vector, floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)))
    }

    @Test fun timetableCannotGoBackWhenHoldingAtAStation() {
        val a = StopTime("a", "Départ", null, now, now)
        val b = StopTime("b", "Arrivée", null, now + 600, now + 600)
        val leg = Leg("ride", Leg.Kind.transit, now, now + 600, null, null, stops = listOf(a, b))
        val route = Journey("journey", now, now + 600, 0, 0.0, null, null, listOf(leg))
        assertEquals(route, route.applying(RideObserver.Update.NotBefore(0, 1, now + 480)))
        assertEquals(now + 660, route.applying(RideObserver.Update.NotBefore(0, 1, now + 660)).arrival)
    }
}
