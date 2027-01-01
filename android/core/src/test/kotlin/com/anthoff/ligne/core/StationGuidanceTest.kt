package com.anthoff.ligne.core

import kotlin.test.*

class StationGuidanceTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.rer, "Ligne", "111111", "FFFFFF", "Jardin")
    private val stops = listOf("Marché", "Parc", "Musée", "Jardin").mapIndexed { i, name ->
        val at = start + i * 120
        StopTime("s$i", name, Coordinate(0.0, i * 0.01), at, at)
    }
    private val leg = Leg("leg", Leg.Kind.transit, start, start + 360, null, null, line, stops)
    private val route = Journey("trip", start, start + 360, 0, 0.0, null, null, listOf(leg))
    private val at = start + 120
    private val guidance = StationGuidance()

    @Test fun anApproachAfterDockingAtTheLastStopIsNotADeparture() {
        val time = route.arrival - 6
        val terminal = stops.last()
        val p = TripTracker.progress(route, time)
        val docked = guidance.update(p, time, terminal.coordinate, 6.0, 0.0, null,
            time, TrainMotionPhase.stopped, time - 5, null)
        assertEquals(StopState.Docked(terminal), docked)
        val after = guidance.update(TripTracker.progress(route, time + 4), time + 4,
            null, null, null, null, null, TrainMotionPhase.unknown, null, null)
        assertEquals(docked, after)
    }

    @Test fun aFrozenMetroSpeedCannotAnnounceTheDestinationWhileBraking() {
        val pair = stops.take(2)
        val section = leg.copy(stops = pair, line = line.copy(mode = TransitMode.metro), arrival = at)
        val trip = route.copy(legs = listOf(section), arrival = at)
        fun sample(now: Date, motion: TrainMotionPhase) = guidance.update(
            TripTracker.progress(trip, now), now, pair.last().coordinate,
            15.0, 0.0, null, now, motion, now - 5, null)
        assertEquals(StopState.Arriving(pair.last()), sample(at - 15, TrainMotionPhase.moving))
        assertEquals(StopState.Arriving(pair.last()), sample(at - 10, TrainMotionPhase.unknown))
        assertEquals(StopState.Docked(pair.last()), sample(at - 4, TrainMotionPhase.stopped))
    }

    private fun read(
        time: Date, motion: TrainMotionPhase = TrainMotionPhase.unknown, since: Date? = null,
        observed: StopTime? = null, speed: Double? = null, fixAt: Date? = null,
        progress: TripProgress = TripTracker.progress(route, time),
    ) = guidance.update(progress, time, stops[1].coordinate, 8.0, speed, null, fixAt, motion, since, observed)

    @Test fun oneSpeedSpikeWithoutDisplacementIsNotADeparture() {
        assertIs<StopState.Docked>(read(at, speed = 0.0, fixAt = at))
        assertIs<StopState.Docked>(read(at + 1, TrainMotionPhase.stopped, at, speed = 5.0, fixAt = at + 1))
        assertIs<StopState.Docked>(read(at + 2, TrainMotionPhase.stopped, at, speed = 0.0, fixAt = at + 2))
        assertFalse(read(at + 8, TrainMotionPhase.moving, at + 5, speed = 8.0, fixAt = at + 8) is StopState.Docked)
    }

    @Test fun uncertainBrakingAndSidewaysDriftDoNotRestartTheTrain() {
        fun sample(seconds: Int, point: Coordinate, accuracy: Double, speed: Double?, error: Double?): StopState {
            val now = at + seconds
            return guidance.update(TripTracker.progress(route, now), now, point, accuracy, speed, error,
                now, TrainMotionPhase.moving, at - 8, null)
        }
        val here = stops[1].coordinate!!
        assertIs<StopState.Docked>(sample(0, here, 10.0, 1.8, 2.0))
        assertIs<StopState.Docked>(sample(4, Coordinate(0.0, 0.0101), 14.0, 3.8, 2.5))
        assertIs<StopState.Docked>(sample(9, Coordinate(0.0012, 0.0101), 85.0, null, null))
        assertIs<StopState.Docked>(sample(13, here, 28.0, 1.0, 1.6))
        assertFalse(sample(16, Coordinate(0.0, 0.0104), 12.0, 6.0, 0.6) is StopState.Docked)
    }

    @Test fun aScheduledTrainDepartureCannotInterruptAnObservedApproach() {
        assertIs<StopState.Arriving>(read(at + 12, fixAt = at + 12))
        assertIs<StopState.Arriving>(read(at + 16, fixAt = at + 16))
        assertIs<StopState.Docked>(read(at + 18, speed = 0.0, fixAt = at + 18))
        assertIs<StopState.Docked>(guidance.update(TripTracker.progress(route, at + 21), at + 21,
            stops[1].coordinate, 68.0, null, null, at + 21, TrainMotionPhase.unknown, null, null))
        assertFalse(read(at + 25, speed = 7.0, fixAt = at + 25) is StopState.Docked)
    }

    @Test fun poorLocationDoesNotMoveTheTrainAcrossStations() {
        val p = TripTracker.progress(route, at, stops[2].coordinate, 900.0)
        assertTrue(p.positionIsEstimated)
        assertEquals(stops[1].coordinate, p.position)
        assertEquals(2, p.stopsRemaining)
    }

    @Test fun aConfirmedStationWinsOverAnOldFixAndTheScheduleUntilDeparture() {
        guidance.confirm(leg, 1, at)
        val p = TripTracker.progress(route, at, stops[2].coordinate, 9.0)
        assertEquals(StopState.Docked(stops[1]), read(at, speed = 8.0, fixAt = at - 1, progress = p))
        assertEquals(stops[1].coordinate, p.position)
        assertEquals(stops[2], p.nextStop)
        assertEquals(2, p.stopsRemaining)
        assertEquals(0.0, p.speed)
        assertTrue(p.positionIsEstimated)
        assertIs<StopState.Docked>(read(at + 4))
        assertIs<StopState.Docked>(read(at + 80, TrainMotionPhase.stopped, at))
        assertIs<StopState.Departing>(read(at + 81, TrainMotionPhase.moving, at + 80))
        assertFalse(read(at + 82, TrainMotionPhase.moving, at + 80, speed = 0.0, fixAt = at + 82) is StopState.Docked)
    }

    @Test fun departureByGpsAndUnknownMotionBothReleaseTheManualHold() {
        guidance.confirm(leg, 1, at)
        assertIs<StopState.Docked>(read(at))
        assertFalse(read(at + 8, speed = 7.0, fixAt = at + 8) is StopState.Docked)
        guidance.confirm(leg, 1, at)
        assertFalse(read(at + 65) is StopState.Docked)
        guidance.confirm(leg, 1, at)
        assertFalse(read(at + 181, TrainMotionPhase.stopped, at) is StopState.Docked)
    }

    @Test fun aNoisySpeedDoesNotUndoTheCorrectionImmediately() {
        guidance.confirm(leg, 1, at)
        val p = TripTracker.progress(route, at + 2)
        assertIs<StopState.Docked>(guidance.update(p, at + 2, stops[1].coordinate,
            45.0, 7.0, 2.0, at + 2, TrainMotionPhase.unknown, null, null))
        assertFalse(read(at + 3, speed = 5.0, fixAt = at + 3) is StopState.Docked)
        assertTrue(StationGuidance.afterCorrection(at + 10, 45.0, 2.0, at))
    }

    @Test fun anObservedStationIsDifferentFromAnUnscheduledStopOrAStaleObservation() {
        assertFalse(read(at, TrainMotionPhase.stopped, at) is StopState.Docked)
        val observer = RideObserver()
        observer.sync(leg.id, 0, start)
        val arrival = observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, at), route, 0, true)
        assertIs<RideObserver.Update.Docked>(arrival)
        val stop = observer.dockedStop(leg)
        assertEquals(StopState.Docked(stops[1]), read(at + 5, TrainMotionPhase.stopped, at, stop))
        assertIs<StopState.Departing>(read(at + 25, TrainMotionPhase.moving, at + 23, stop))
        guidance.reset()
        assertFalse(read(at + 40, TrainMotionPhase.stopped, at, stop, 10.0, at + 40) is StopState.Docked)
        assertFalse(read(at + 200, TrainMotionPhase.stopped, at, stop) is StopState.Docked)
        observer.sync(leg.id, 1, at)
        assertNull(observer.handle(TrainMotionEvent(TrainMotionEvent.Kind.stopped, at + 33), route, 0, true))
        assertNull(observer.dockedStop(leg))
    }

    @Test fun correctionsDoNotSurviveUndoTransferOrRouteChange() {
        guidance.confirm(leg, 1, at)
        guidance.reset()
        assertIs<StopState.Arriving>(read(at))
        guidance.confirm(leg, 1, at)
        assertIs<StopState.Moving>(read(at, progress = TripTracker.progress(route, start - 1)))
        assertIs<StopState.Arriving>(read(at))
        guidance.confirm(leg, 1, at)
        val other = route.copy(legs = listOf(leg.copy(id = "next")))
        assertIs<StopState.Arriving>(read(at, progress = TripTracker.progress(other, at)))
    }

    @Test fun networkFixNeedsBothAConsistentStationAndAnActualStop() {
        fun observe(point: Coordinate?, accuracy: Double, phase: TrainMotionPhase): StopState {
            guidance.reset()
            return guidance.update(TripTracker.progress(route, at + 5), at + 5, point, accuracy, null, null,
                at + 4, phase, at, null)
        }
        assertIs<StopState.Docked>(observe(stops[1].coordinate, 110.0, TrainMotionPhase.stopped))
        assertFalse(observe(stops[1].coordinate, 110.0, TrainMotionPhase.moving) is StopState.Docked)
        assertFalse(observe(stops[1].coordinate, 800.0, TrainMotionPhase.stopped) is StopState.Docked)
        assertFalse(observe(stops[2].coordinate, 50.0, TrainMotionPhase.stopped) is StopState.Docked)
        assertFalse(observe(Coordinate(0.0, 0.015), 100.0, TrainMotionPhase.stopped) is StopState.Docked)
    }

    @Test fun aStaleFixOnThePreviousPlatformCannotIncreaseTheCounter() {
        val p = TripTracker.progress(route, at, stops[1].coordinate, 6.0)
        assertIs<StopState.Docked>(read(at, speed = 0.0, fixAt = at, progress = p))
        read(at + 5, TrainMotionPhase.moving, at + 3, speed = 6.0, fixAt = at + 5)
        val wrong = TripTracker.progress(route, at + 15, stops.first().coordinate, 6.0)
        val stale = guidance.update(wrong, at + 15, stops.first().coordinate, 6.0, 0.0, 0.1,
            at + 15, TrainMotionPhase.moving, at + 3, null)
        assertFalse(stale is StopState.Docked)
        assertEquals(stops[2], wrong.nextStop)
        assertEquals(2, wrong.stopsRemaining)
    }

    @Test fun noAlightingWhileTheShuttleIsBraking() {
        val shuttle = leg.copy(line = line.copy(mode = TransitMode.other))
        val end = stops.last().coordinate!!
        assertFalse(Alighting.byGPS(shuttle, null, end, 2.2, leg.arrival - 5))
        assertTrue(Alighting.byGPS(shuttle, null, end, 0.3, leg.arrival - 3))
    }

    @Test fun aSpeedSpikeDuringAnExtendedDwellNeedsDisplacement() {
        for (elapsed in 0..60) {
            if (elapsed == 50) guidance.confirm(leg, 1, at + elapsed)
            assertIs<StopState.Docked>(read(at + elapsed, TrainMotionPhase.stopped, at,
                speed = 0.0, fixAt = at + elapsed))
        }
        assertIs<StopState.Docked>(read(at + 61, TrainMotionPhase.moving, at + 61,
            speed = 5.0, fixAt = at + 61))
        assertIs<StopState.Docked>(read(at + 62, TrainMotionPhase.unknown))
        val now = at + 65
        val point = Coordinate(0.0, 0.0105)
        val p = TripTracker.progress(route, now, point, 5.0)
        assertFalse(guidance.update(p, now, point, 5.0, 6.0, 0.5, now,
            TrainMotionPhase.moving, at + 61, null) is StopState.Docked)
    }

    @Test fun aPlatformSeenJustBeforeItsMapMarkerRemainsPassed() {
        val point = Coordinate(0.0, 0.0093)
        val p = TripTracker.progress(route, at, point, 5.0)
        assertEquals(3, p.stopsRemaining)
        assertIs<StopState.Docked>(guidance.update(p, at, point, 5.0, 0.0, 0.5, at,
            TrainMotionPhase.stopped, at, null))
        assertEquals(2, p.stopsRemaining)
        val leaving = TripTracker.progress(route, at + 8, point, 5.0)
        guidance.update(leaving, at + 8, point, 5.0, 6.0, 0.5, at + 8,
            TrainMotionPhase.moving, at + 7, null)
        assertEquals(2, leaving.stopsRemaining)
        assertEquals(stops[2], leaving.nextStop)
    }
}
