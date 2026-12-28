package com.anthoff.ligne.core

import kotlin.test.*

class GuidanceProjectionTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.rer, "Ligne", "111111", "FFFFFF", "Jardin")
    private val stops = listOf("Marché", "Parc", "Musée", "Jardin").mapIndexed { i, name ->
        val at = start + i * 120
        StopTime("s$i", name, Coordinate(0.0, i * 0.01), at, at, at, at)
    }
    private val leg = Leg("leg", Leg.Kind.transit, start, stops.last().arrival, null, null, line, stops, stops.mapNotNull { it.coordinate })
    private val route = Journey("trip", start, leg.arrival, 0, 0.0, null, null, listOf(leg))
    private val projection = GuidanceProjection()

    private fun sample(seconds: Int, longitude: Double?, speed: Double? = null, state: StopState = StopState.Moving): TripProgress {
        val now = start + seconds
        val point = longitude?.let { Coordinate(0.0, it) }
        val p = TripTracker.progress(route, now, point, 5.0)
        if (point == null) p.speed = 300.0
        projection.update(route, p, state, now, point?.let { Stillness.Fix(it, 5.0, now) }, speed)
        return p
    }

    @Test fun signalLossRecoveryAndBadFixDoNotTeleportOrReverseTrain() {
        val first = sample(45, 0.002, 13.0)
        val tunnel = sample(46, null)
        val back = sample(47, 0.018, 19.0)
        val noisy = sample(48, 0.001, 12.0)
        assertTrue(tunnel.positionIsEstimated && back.positionIsEstimated)
        for ((a, b) in listOf(first, tunnel, back, noisy).zipWithNext()) {
            assertTrue(a.position!!.distance(b.position!!) <= SensorStopCheck.highestSpeed(line.mode) + 0.1)
            assertTrue(b.speed!! <= SensorStopCheck.highestSpeed(line.mode))
            assertTrue(b.legFraction >= a.legFraction && b.journeyFraction >= a.journeyFraction)
            assertEquals(b.nextStop, b.upcomingStops.first())
            assertEquals(b.stopsRemaining, b.upcomingStops.size)
        }
        projection.reset()
        assertTrue(sample(49, 0.001, 0.0).legFraction < noisy.legFraction)
    }

    @Test fun brakingAtThePenultimatePlatformIsNotAnExitAlert() {
        val braking = sample(232, 0.0201, 5.0)
        assertEquals(2, braking.stopsRemaining)
        assertFalse(TripAlerts.approachingExit(braking, StopState.Moving, true))
        val dock = StopState.Docked(stops[2])
        val at = sample(239, 0.0201, 0.0, dock)
        assertFalse(TripAlerts.approachingExit(at, dock, true))
        val moving = sample(241, 0.0202, 6.0, StopState.Departing(stops[2]))
        assertEquals(1, moving.stopsRemaining)
        assertFalse(TripAlerts.approachingExit(moving, StopState.Moving, false))
        assertTrue(TripAlerts.approachingExit(moving, StopState.Departing(stops[2]), true))
        assertTrue(TripAlerts.approachingExit(moving, StopState.Arriving(stops.last()), false))
    }

    @Test fun progressFreezesAtPlatformAndDoesNotAdvanceOnRetiming() {
        val dock = StopState.Docked(stops[1])
        val at = sample(120, 0.01, 0.0, dock)
        for (elapsed in 121..210) {
            val p = sample(elapsed, null, state = dock)
            assertEquals(at.journeyFraction, p.journeyFraction)
            assertEquals(at.position, p.position)
            assertEquals(0.0, p.speed)
        }
    }

    @Test fun tunnelCannotSkipNextStationByCoasting() {
        sample(40, 0.0097, 18.0)
        for (elapsed in 41..100) {
            val p = sample(elapsed, null)
            assertEquals(stops[1].id, p.nextStop?.id)
            assertTrue(p.position!!.longitude < 0.01)
        }
    }

    @Test fun upcomingTimesStayOrderedWhenRunningLate() {
        val p = sample(190, 0.005, 12.0)
        assertEquals(stops[1].id, p.nextStop?.id)
        assertTrue(p.nextStop!!.arrival > start + 190)
        assertTrue(p.upcomingStops.zipWithNext().all { (a, b) -> b.arrival > a.departure })
        assertEquals(p.stopsRemaining.toString(), TripTexts.make(p, route, start + 190).bigValue)
        assertEquals(start + 120, leg.stops[1].arrival)
    }

    @Test fun networkArrivalNeedsIndependentStationaryFixesAtTheDestination() {
        val detector = PlatformArrival()
        val p = TripTracker.progress(route, start + 320)
        fun check(s: Int, stamp: Int = s, point: Coordinate = stops.last().coordinate!!, velocity: Double? = null) =
            detector.reached(p, start + s, Stillness.Fix(point, 20.0, start + stamp), velocity, TrainMotionPhase.stopped)
        assertFalse(check(312))
        assertFalse(check(320, stamp = 312))
        assertFalse(check(325, point = stops[1].coordinate!!))
        assertFalse(check(328))
        assertFalse(check(334))
        assertTrue(check(340))
        assertFalse(check(341, velocity = 12.0))
        assertFalse(check(342))
    }

    @Test fun interruptedTripDoesNotCreditUntravelledDistanceOrInventAnArrival() {
        fun record(p: TripProgress?) = TripRecord.records(route, start + 450, RidePasses(), setOf(leg.id), p).single()
        val full = record(null)
        val partial = record(sample(180, 0.015, 11.0))
        assertEquals(stops[1].name, partial.destination)
        assertEquals(full.distance!! / 3, partial.distance!!, 0.01)
        assertEquals(start + 450, partial.end)
        assertNull(partial.arrivalDelay)
        assertNull(partial.exitChosen)
        projection.reset()
        val early = record(sample(30, 0.001, 10.0))
        assertEquals(0.0, early.distance)
        assertEquals(stops.first().name, early.destination)
        assertEquals(stops.last().name, full.destination)
    }

    @Test fun earlyAccessToPlatformSkipsWalkingOnlyWhenStill() {
        fun approach(walking: Boolean): TripProgress.Phase {
            val guard = BoardingGuard()
            val walk = Leg("walk", Leg.Kind.walk, start - 100, start, null, null)
            var trip = route.copy(departure = walk.departure, legs = listOf(walk, leg))
            for (s in 0..22) {
                val now = walk.departure + s
                trip = guard.adjust(trip, TripTracker.progress(trip, now), now, emptySet(),
                    Stillness.Fix(stops.first().coordinate!!, 6.0, now), 0.0, if (walking) 4.0 else 0.0,
                    TrainMotionPhase.stopped)
            }
            return TripTracker.progress(trip, walk.departure + 22).phase
        }
        assertEquals(TripProgress.Phase.waiting, approach(false))
        assertEquals(TripProgress.Phase.walking, approach(true))
    }

    @Test fun deterioratingSignalNeedsSustainedMovementAfterAStationaryWait() {
        fun detected(walking: Boolean, moving: Int, lost: Boolean): Boolean {
            val guard = BoardingGuard()
            val trip = route.copy(departure = start - 60)
            var boarded = false
            for (s in -20..moving) {
                val now = start + s
                val quality = if (s > 0 && lost) 80.0 else 8.0
                val phase = if (s >= 0) TrainMotionPhase.moving else TrainMotionPhase.stopped
                guard.adjust(trip, TripTracker.progress(trip, now), now, emptySet(),
                    Stillness.Fix(stops.first().coordinate!!, quality, now), 0.0,
                    if (walking && s >= 0) 4.0 else 0.0, phase) { boarded = true }
            }
            return boarded
        }
        assertTrue(detected(false, 12, true))
        assertFalse(detected(false, 5, true))
        assertFalse(detected(true, 12, true))
        assertFalse(detected(false, 12, false))
    }

    @Test fun imminentDoesNotMeanDockedOrAlreadyDeparted() {
        assertEquals("—", LigneFormat.upcomingTime(start, start))
        assertContains(LigneFormat.upcomingTime(start + 24, start), "< 1")
        val wait = Leg("wait", Leg.Kind.wait, start - 50, start, null, null)
        val trip = route.copy(departure = wait.departure, legs = listOf(wait, leg))
        val progress = TripTracker.progress(trip, start - 10)
        val texts = TripTexts.make(progress, trip, start - 10)
        assertNull(texts.next)
        assertNotEquals("0", texts.bigValue)
    }

    @Test fun staleFixCannotJumpAcrossTheTransfer() {
        val walk = Leg("walk", Leg.Kind.transfer, start, start + 90, null, null, path = leg.path)
        val trip = route.copy(legs = listOf(walk), arrival = walk.arrival)
        val from = stops.first().coordinate!!
        val p = TripTracker.progress(trip, start, from, 5.0)
        val old = Stillness.Fix(from, 5.0, start)
        projection.update(trip, p, StopState.Moving, start, old, null)
        val after = TripTracker.progress(trip, start + 1, stops.last().coordinate, 5.0)
        projection.update(trip, after, StopState.Moving, start + 1, old, null)
        assertTrue(after.positionIsEstimated)
        assertTrue(after.position!!.distance(from) <= 4.1)
    }
}
