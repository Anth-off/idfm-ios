package com.anthoff.ligne.core

import kotlin.test.*

class MetroTunnelTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.metro, "Ligne", "111111", "FFFFFF", "Jardin")
    private val stops = listOf("Marché", "Parc", "Musée", "Jardin").mapIndexed { i, name ->
        val at = start + i * 90
        StopTime("s$i", name, Coordinate(0.0, i * 0.006), at, at + 15, at + 15, at)
    }
    private val leg = Leg("leg", Leg.Kind.transit, stops.first().departure, stops.last().arrival, null, null,
        line, stops, stops.mapNotNull { it.coordinate })
    private var route = Journey("trip", leg.departure, leg.arrival, 0, 0.0, null, null, listOf(leg))
    private val tunnel = MetroTunnel()
    private fun point(i: Int) = stops[i].coordinate!!

    private fun tick(
        seconds: Int, k: Int, push: Double? = 0.05, speed: Double? = null,
        position: Coordinate = point(k), walking: Boolean = false, sample: Int = seconds,
        motion: TrainMotionPhase = TrainMotionPhase.unknown,
    ): StopState? {
        val fix = Stillness.Fix(position, if (speed == null) 100.0 else 8.0, start + sample)
        tunnel.update(route, 0, start + seconds, fix, speed, push, motion, walking)?.let { route = it }
        return tunnel.state
    }

    private fun enterTunnel() {
        assertNull(tick(90, 1, speed = 0.0))
        tick(104, 1, speed = 0.0)
        tick(105, 1, push = 0.4, speed = 0.0)
        assertNull(tick(111, 1, speed = 6.0, position = Coordinate(0.0, 0.0066)))
        assertEquals(StopState.Moving, tick(123, 1))
        assertEquals(18.0, tunnel.segment?.elapsed)
    }

    @Test fun anAntennaAheadCannotSkipTheNextStation() {
        enterTunnel()
        tick(130, 1)
        assertEquals(StopState.Moving, tick(131, 3, 0.4))
        tick(170, 3)
        val state = assertIs<StopState.Docked>(tick(171, 3, 0.4))
        assertEquals(stops[2].id, state.s.id)
        assertEquals(start + 171, route.legs.first().stops[2].arrival)
        assertIs<StopState.Docked>(tick(188, 3))
        assertIs<StopState.Departing>(tick(189, 3, 0.3))
        assertEquals(start + 189, route.legs.first().stops[2].departure)
        assertEquals(StopState.Moving, tick(201, 3))
        assertEquals(2, tunnel.segment?.from)
        assertTrue(tunnel.segment!!.duration < 75)
        assertTrue(route.arrival > start + 201)
    }

    @Test fun handlingWalkingStaleAndAmbiguousFixesCannotConfirmAStop() {
        enterTunnel()
        val end = route.arrival
        tick(164, 2)
        assertIs<StopState.Arriving>(tick(165, 2, null))
        assertIs<StopState.Arriving>(tick(166, 2, 0.4, walking = true))
        tick(171, 2, position = Coordinate(0.0, 0.009))
        assertIs<StopState.Arriving>(tick(172, 2, 0.4, position = Coordinate(0.0, 0.009)))
        tick(188, 2, sample = 163)
        assertIs<StopState.Arriving>(tick(189, 2, 0.4, sample = 163))
        assertEquals(end, route.arrival)
        assertNull(tick(250, 1))
    }

    @Test fun correctionAndFrozenAntennaCannotEndTripEarly() {
        tunnel.confirm(leg, 2, start + 180)
        assertNull(tick(181, 1, sample = 179))
        assertIs<StopState.Docked>(tick(194, 2))
        assertIs<StopState.Departing>(tick(195, 2, 0.4))
        for (t in 201..266 step 5) assertFalse(tick(t, 3) is StopState.Docked)
        assertIs<StopState.Arriving>(tick(267, 3))
        assertEquals(leg.arrival, route.arrival)
        assertIs<StopState.Docked>(tick(268, 3, walking = true))
        assertEquals(start + 268, route.arrival)
    }

    @Test fun finalStationRequiresAnApproachAndRecentIndependentFixes() {
        tunnel.confirm(leg, 2, start + 180)
        tick(194, 2)
        tick(195, 2, 0.4)
        tick(242, 3, position = Coordinate(0.0, 0.017))
        tick(251, 3)
        assertIs<StopState.Arriving>(tick(264, 3, sample = 251))
        assertIs<StopState.Arriving>(tick(265, 3, motion = TrainMotionPhase.moving))
        assertIs<StopState.Docked>(tick(266, 3))
        assertEquals(start + 266, route.arrival)
    }

    @Test fun freshGpsOtherLinesAndLongGapsReturnControl() {
        enterTunnel()
        assertNull(tick(135, 2, speed = 8.0))
        assertNull(tick(136, 2, 0.3))
        assertNull(tick(282, 1, sample = 136))
        route = route.copy(legs = listOf(leg.copy(id = "autre", line = line.copy(mode = TransitMode.rer))))
        assertNull(tick(283, 2, 0.4))
        assertNull(tunnel.segment)
    }

    @Test fun theNextTrainIsIgnoredOnlyDuringTheBoardingWindow() {
        val guard = BoardingGuard()
        val candidate = Departure(start + 190, null, line.direction, line, "s0", true)
        fun checkAt(t: Date): Journey = guard.adjust(route, TripTracker.progress(route, t), t, emptySet(),
            Stillness.Fix(point(0), 5.0, t), 0.0, 0.0, TrainMotionPhase.stopped, listOf(candidate))
        assertFalse(guard.awaitingDeparture(leg, leg.departure, candidate.time))
        route = checkAt(leg.departure)
        assertEquals(leg.departure + 15, route.legs.first().departure)
        assertTrue(guard.awaitingDeparture(leg, leg.departure, candidate.time))
        assertFalse(guard.awaitingDeparture(leg, leg.departure, leg.departure + 30))
        assertEquals(candidate.time, checkAt(leg.departure + 50).legs.first().departure)
    }

    @Test fun arrivalWithoutGpsDoesNotJumpAcrossAnEmptyWalk() {
        val walk = Leg("sortie", Leg.Kind.walk, leg.arrival, leg.arrival, null, null,
            path = listOf(point(3), Coordinate(0.0, 0.02)))
        val end = route.copy(legs = listOf(leg, walk))
        assertEquals(point(3), TripTracker.progress(end, leg.arrival).position)
        assertEquals(point(2), TripTracker.progress(end, leg.arrival, point(2), 8.0).position)
    }

    @Test fun projectionStaysBetweenConfirmedStopAndNextPlatform() {
        val projection = GuidanceProjection()
        val time = start + 199
        val p = TripTracker.progress(route, time)
        projection.update(route, p, StopState.Arriving(stops[2]), time, null, null,
            MetroTunnel.Segment(1, 94.0, 75.0))
        assertEquals(2, p.stopsRemaining)
        assertEquals(stops[2].id, p.nextStop?.id)
        assertTrue(p.positionIsEstimated)
        assertTrue(p.position!!.longitude < point(2).longitude)
    }

    @Test fun brakingAndBriefGpsLossDoNotRestoreTheTimetable() {
        val projection = GuidanceProjection()
        fun remaining(second: Int, speed: Double?): Double {
            val now = start + second
            val position = Coordinate(0.0, 0.0056)
            val fix = speed?.let { Stillness.Fix(position, 6.0, now) }
            val p = TripTracker.progress(route, now, fix?.coordinate, fix?.accuracy)
            projection.update(route, p, StopState.Arriving(stops[1]), now, fix, speed)
            return p.nextStop!!.arrival - now
        }
        val first = remaining(30, 8.0)
        assertTrue(first < 15)
        assertTrue(remaining(31, 3.0) <= first)
        assertTrue(remaining(32, null) <= first)
        assertTrue(remaining(55, null) >= 30)
    }

    @Test fun alertLastsFromDepartureThroughApproachAndEndsAtThePlatform() {
        val p = TripTracker.progress(route, start + 210)
        assertFalse(TripAlerts.approachingExit(p, StopState.Docked(stops[2]), false))
        assertTrue(TripAlerts.approachingExit(p, StopState.Departing(stops[2]), true))
        assertTrue(TripAlerts.approachingExit(p, StopState.Moving, true))
        assertTrue(TripAlerts.approachingExit(p, StopState.Arriving(stops.last()), false))
        assertFalse(TripAlerts.approachingExit(p, StopState.Docked(stops.last()), false))
    }

    @Test fun peakBetweenTwoTicksIsKeptUntilGestureOrExpiry() {
        val detector = TrainMotionDetector()
        fun block(second: Double, force: Double) {
            detector.addBlock(MotionBlock(start + second, 0.1, 0.3, 0.0, 0.0, force, 0.0))
        }
        for (i in 0..3) block(i * 0.5, 0.4)
        block(2.0, 0.0)
        block(2.5, 0.0)
        assertTrue(detector.push < 0.24)
        assertEquals(0.4, detector.recentPush(start + 2.6))
        assertNull(detector.recentPush(start + 4))
        detector.userIsWalking(start + 3)
        block(3.0, 0.4)
        assertNull(detector.recentPush(start + 3))
    }

    @Test fun missingNetworkNeedsBrakingAndSettlingAndCannotConfirmTheEnd() {
        enterTunnel()
        fun blindTick(t: Int, push: Double): StopState? {
            tunnel.update(route, 0, start + t, null, null, push, TrainMotionPhase.unknown, false)?.let { route = it }
            return tunnel.state
        }
        for (t in 163..168) blindTick(t, 0.05)
        assertIs<StopState.Arriving>(blindTick(169, 0.4))
        assertIs<StopState.Arriving>(blindTick(170, 0.35))
        assertIs<StopState.Docked>(blindTick(171, 0.08))
        blindTick(188, 0.05)
        assertIs<StopState.Departing>(blindTick(189, 0.3))
        for (t in 250..255) blindTick(t, 0.05)
        assertIs<StopState.Arriving>(blindTick(256, 0.4))
        assertIs<StopState.Arriving>(blindTick(258, 0.08))
        assertTrue(route.arrival > start + 258)
    }

    @Test fun positionArrivingDuringBrakingCanConfirmTheSamePlatform() {
        enterTunnel()
        for (t in 163..167) tick(t, 1)
        assertIs<StopState.Arriving>(tick(168, 1, 0.42))
        assertIs<StopState.Arriving>(tick(169, 1, 0.34))
        val confirmed = assertIs<StopState.Docked>(tick(170, 2, 0.15))
        assertEquals(stops[2].id, confirmed.s.id)
        assertIs<StopState.Docked>(tick(171, 2, 0.05))
    }

    @Test fun aBreakInSamplingCancelsAPendingBrake() {
        enterTunnel()
        for (t in 163..167) tick(t, 1)
        assertIs<StopState.Arriving>(tick(168, 1, 0.4))
        assertIs<StopState.Arriving>(tick(173, 2, 0.05))
        assertEquals(leg.arrival, route.arrival)
    }
}
