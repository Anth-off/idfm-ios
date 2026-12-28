package com.anthoff.ligne.core

import kotlin.test.*

class RideTimingTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.train, "Ligne", "111111", "FFFFFF", "Jardin")
    private val stops = listOf("Marché", "Parc", "Musée", "Port", "Jardin").mapIndexed { i, name ->
        val at = start + i * 120
        StopTime("s$i", name, Coordinate(0.0, i * 0.01), at, at, at, at)
    }
    private val leg = Leg("leg", Leg.Kind.transit, start, stops.last().arrival, null, null, line, stops)
    private val route = Journey("trip", start, leg.arrival, 0, 0.0, null, null, listOf(leg))
    private fun fix(k: Int, at: Date) = Stillness.Fix(stops[k].coordinate!!, 8.0, at)

    @Test fun anExtendedStopSurvivesStaleForecastsUntilTheTrainLeaves() {
        val dock = StationGuidance()
        val at = stops[1].arrival
        var trip = route
        var p = TripTracker.progress(trip, at)
        var state: StopState = StopState.Docked(stops[1])
        for (elapsed in 0..1800) {
            val now = at + elapsed
            val point = fix(1, now)
            trip = trip.holdingRide(p, state, now, point, 0.0, TrainMotionPhase.stopped, false)
            p = TripTracker.progress(trip, now, point.coordinate, point.accuracy)
            state = dock.update(p, now, point.coordinate, point.accuracy, 0.0, 0.3, now,
                TrainMotionPhase.stopped, at, null)
            assertIs<StopState.Docked>(state)
            assertEquals(TripProgress.Phase.riding, p.phase)
            assertEquals(3, p.stopsRemaining)
            assertTrue(trip.arrival >= now + 360)
            if (elapsed % 30 == 0) {
                val forecast = maxOf(route.arrival, now + 90)
                assertEquals(trip, trip.withRideForecast(p, state, forecast - trip.arrival, now, point))
            }
        }
        val departing = trip.legs.single().stops[1].departure
        assertEquals(trip, trip.holdingRide(p, state, departing, fix(1, departing), 6.0,
            TrainMotionPhase.moving, false))
        for (k in 2..3) {
            val now = departing + (k - 1) * 120
            val point = fix(k, now)
            p = TripTracker.progress(trip, now, point.coordinate, point.accuracy)
            assertIs<StopState.Docked>(dock.update(p, now, point.coordinate, point.accuracy, 0.0, 0.3, now,
                TrainMotionPhase.stopped, now, null))
            assertEquals(stops.lastIndex - k, p.stopsRemaining)
        }
        assertEquals(TripProgress.Phase.arrived, TripTracker.progress(trip, trip.arrival).phase)
    }

    @Test fun forecastsCanChangeButCannotCollapseThePreviousRun() {
        val now = start + 125
        val p = TripTracker.progress(route, now)
        fun forecast(delta: Double) = route.withRideForecast(p, StopState.Moving, delta, now, null)
        assertSame(route, forecast(-110.0))
        assertSame(route, forecast(-260.0))
        assertEquals(route.arrival - 40, forecast(-40.0).arrival)
        assertEquals(route.arrival + 70, forecast(70.0).arrival)
        assertEquals(stops.take(2), forecast(70.0).legs.single().stops.take(2))
    }

    @Test fun aFalseStartDoesNotAddTheWholeDwellTwice() {
        val observer = RideObserver()
        val at = stops[1].arrival
        observer.sync(leg.id, 1, null, at)
        val leaving = observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.moving, at + 90), route, 0, true)
        val moving = route.applying(assertNotNull(leaving))
        val held = observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, at + 94), moving, 0, true)
        val delayed = moving.applying(assertNotNull(held))
        assertEquals(at, delayed.legs.single().stops[1].arrival)
        assertEquals(moving.arrival + 14, delayed.arrival)
        assertEquals(1, observer.station)
        observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.moving, at + 110), delayed, 0, true)
        assertNull(observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, at + 128), delayed, 0, true))
        assertNull(observer.dockedStop(leg))
    }

    @Test fun aPauseHalfwayAlongALongRunIsNotAStation() {
        val observer = RideObserver()
        val longRide = route.delayed(180.0, 0, 1)
        observer.sync(leg.id, 0, start)
        assertNull(observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, start + 160), longRide, 0, true))
        assertNull(observer.dockedStop(leg))
        observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.moving, start + 180), longRide, 0, true)
        val arrival = observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, start + 300), longRide, 0, true)
        assertEquals(1, assertIs<RideObserver.Update.Docked>(arrival).stopIndex)
    }

    @Test fun noTransferWhileApproachingAndNoHoldOnStaleOrOffRouteEvidence() {
        val walk = Leg("walk", Leg.Kind.transfer, leg.arrival, leg.arrival + 60, null, null)
        val trip = route.copy(legs = listOf(leg, walk), arrival = walk.arrival)
        val now = leg.arrival
        val p = TripTracker.progress(trip, now - 1)
        fun update(point: Stillness.Fix?, speed: Double? = 10.0, walking: Boolean = false) =
            trip.holdingRide(p, StopState.Moving, now, point, speed, TrainMotionPhase.moving, walking)
        val held = update(fix(3, now))
        assertEquals(TripProgress.Phase.riding, TripTracker.progress(held, now).phase)
        assertEquals(held.legs.first().arrival, held.legs.last().departure)
        assertEquals(60.0, held.legs.last().duration)
        assertEquals(TripProgress.Phase.riding, TripTracker.progress(update(fix(3, now), 0.0), now).phase)
        assertSame(trip, update(fix(3, now - 20)))
        assertSame(trip, update(fix(3, now).copy(accuracy = 500.0)))
        assertSame(trip, update(fix(3, now).copy(coordinate = Coordinate(1.0, 0.0))))
        assertSame(trip, update(null))
        assertSame(trip, update(fix(4, now), 0.0))
        assertSame(trip, update(fix(3, now), 1.0, true))
    }

    @Test fun manualExitAndNewItineraryWinAgainstThePreviousDock() {
        val now = start + 200
        val p = TripTracker.progress(route, now)
        val exit = route.alightedManually(0, now)
        val changed = route.copy(legs = listOf(leg.copy(id = "other")))
        for (trip in listOf(exit, changed)) {
            assertSame(trip, trip.holdingRide(p, StopState.Docked(stops[1]), now,
                fix(1, now), 0.0, TrainMotionPhase.stopped, false))
        }
        assertEquals(TripProgress.Phase.arrived, TripTracker.progress(exit, now).phase)
    }

    @Test fun aRecordingCanResumeAfterAnIncorrectArrivalWithoutDuplicatingTheTrip() {
        val now = route.arrival + 75
        val end = TripTracker.progress(route, now)
        assertNull(route.correctionSection(end, recording = false))
        val section = assertNotNull(route.correctionSection(end, recording = true))
        val resumed = route.confirmedStation(section, 2, now)
        val p = TripTracker.progress(resumed, now)
        assertEquals(TripProgress.Phase.riding, p.phase)
        assertEquals(2, p.stopsRemaining)
        assertTrue(resumed.arrival > now)
        fun ids(trip: Journey) = TripRecord.records(trip, trip.arrival, RidePasses(emptyMap(), emptyMap()),
            setOf(leg.id)).map { it.id }
        assertEquals(1, ids(route).size)
        assertEquals(ids(route), ids(resumed))
    }
}
