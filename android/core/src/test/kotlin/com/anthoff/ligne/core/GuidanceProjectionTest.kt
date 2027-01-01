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

    @Test fun stoppedBusOffRouteUsesItsFixAndNeverPassesStopsOnSchedule() {
        val bus = leg.copy(line = line.copy(mode = TransitMode.bus))
        val trip = route.copy(legs = listOf(bus))
        val detour = Coordinate(0.005, 0.012)
        val now = start + 140
        val p = TripTracker.progress(trip, now, detour, 5.0)
        projection.update(trip, p, StopState.Moving, now, Stillness.Fix(detour, 5.0, now), 0.0)
        assertEquals(detour, p.position)
        assertFalse(p.positionIsEstimated)
        assertEquals(0.0, p.speed)
        assertEquals(stops[1], p.nextStop)
        assertEquals(3, p.stopsRemaining)
    }

    @Test fun busCounterWaitsForPassageThenIgnoresDriftBack() {
        val trip = route.copy(legs = listOf(leg.copy(line = line.copy(mode = TransitMode.bus))))
        fun remaining(elapsed: Int, longitude: Double): Int? {
            val now = start + elapsed
            val point = Coordinate(0.0, longitude)
            val p = TripTracker.progress(trip, now, point, 5.0)
            projection.update(trip, p, StopState.Moving, now, Stillness.Fix(point, 5.0, now), 7.0)
            return p.stopsRemaining
        }
        assertEquals(3, remaining(110, 0.0099))
        assertEquals(2, remaining(114, 0.0103))
        assertEquals(2, remaining(115, 0.0096))
    }

    @Test fun networkStopsNeedDistinctFixesAndARealDeparture() {
        val platforms = RegionalPlatforms()
        val point = stops[1].coordinate!!
        fun observe(s: Int, at: Int = s, location: Coordinate = point, push: Double = 0.0) =
            platforms.update(leg, start + s, Stillness.Fix(location, 100.0, start + at),
                TrainMotionPhase.stopped, start + 96, push)
        assertEquals(StopState.Moving, observe(95, location = Coordinate(0.0, 0.005)))
        assertNull(observe(104))
        assertNull(observe(110))
        assertNull(observe(120, 110))
        assertEquals(StopState.Docked(stops[1]), observe(122))
        assertIs<StopState.Docked>(observe(150, push = 0.3))
        assertIs<StopState.Docked>(observe(151))
        assertIs<StopState.Docked>(observe(155, push = 0.2))
        assertIs<StopState.Docked>(observe(156, push = 0.2))
        assertIs<StopState.Departing>(observe(157, push = 0.2))
        assertEquals(StopState.Moving, observe(169))
    }

    @Test fun correctionIsReleasedByTwoDistantNetworkFixes() {
        val platforms = RegionalPlatforms()
        platforms.confirm(leg, 2, start + 245)
        fun observe(s: Int) = platforms.update(leg, start + s,
            Stillness.Fix(Coordinate(0.0, 0.024), 110.0, start + s), TrainMotionPhase.stopped, start + 245)
        assertIs<StopState.Docked>(observe(270))
        assertIs<StopState.Departing>(observe(276))
    }

    @Test fun preciseNetworkFixesWithoutSpeedNeedSustainedForwardProgress() {
        fun run(direction: Double): StopState? {
            val platforms = RegionalPlatforms()
            fun sample(s: Int, x: Double, accuracy: Double, measuredAt: Int = s) =
                platforms.update(leg, start + s, Stillness.Fix(Coordinate(0.0, x), accuracy, start + measuredAt),
                    TrainMotionPhase.unknown, null)
            val platform = 0.0097
            assertNull(sample(113, platform, 95.0))
            assertNull(sample(119, platform, 55.0))
            assertIs<StopState.Docked>(sample(126, platform, 20.0))
            assertIs<StopState.Docked>(sample(140, platform, 18.0))
            assertIs<StopState.Docked>(sample(149, platform + direction * 0.0006, 21.0))
            assertIs<StopState.Docked>(sample(153, platform + direction * 0.0006, 21.0, 149))
            return sample(156, platform + direction * 0.0011, 23.0)
        }
        assertIs<StopState.Docked>(run(-1.0))
        assertIs<StopState.Departing>(run(1.0))
    }

    @Test fun slightVibrationCannotOverridePrecisePlatformFixes() {
        val platforms = RegionalPlatforms()
        platforms.confirm(leg, 1, start + 120)
        for (s in 150..157) {
            val point = Stillness.Fix(stops[1].coordinate!!, 15.0, start + s)
            assertIs<StopState.Docked>(platforms.update(leg, start + s, point,
                TrainMotionPhase.stopped, start + 120, 0.12))
        }
    }

    @Test fun regionalTrainCannotEndAwayFromPlatformOnAFreshNetworkFix() {
        val p = TripTracker.progress(route, start + 357)
        fun hold(at: Int) = route.holdingRide(p, StopState.Moving, start + 358,
            Stillness.Fix(Coordinate(0.0014, 0.025), 100.0, start + at), null, TrainMotionPhase.unknown, false)
        assertTrue(hold(357).arrival > route.arrival)
        assertEquals(route, hold(320))
    }

    @Test fun shuttleNeedsAStationaryWaitAndSustainedPushWithoutWalking() {
        fun detected(walk: Boolean, duration: Int): Boolean {
            val guard = BoardingGuard()
            val shuttle = route.copy(legs = listOf(leg.copy(line = line.copy(mode = TransitMode.other))))
            var boarded = false
            for (s in -55..-35) {
                val now = start + s
                val moving = s >= -35 - duration
                guard.adjust(shuttle, TripTracker.progress(shuttle, now), now, emptySet(),
                    Stillness.Fix(stops.first().coordinate!!, 9.0, now), 0.0, if (walk) 3.0 else 0.0,
                    if (moving) TrainMotionPhase.moving else TrainMotionPhase.stopped,
                    push = if (moving) 0.3 else null) { boarded = true }
            }
            return boarded
        }
        assertFalse(detected(false, 1))
        assertFalse(detected(true, 6))
        assertTrue(detected(false, 6))
    }

    @Test fun reminderSurvivesAPauseButNotAStationCorrection() {
        val reminder = ExitReminder()
        val p = TripTracker.progress(route, start + 300)
        assertFalse(reminder.update(p, StopState.Moving, false))
        assertTrue(reminder.update(p, StopState.Moving, true))
        assertTrue(reminder.update(p, StopState.Moving, false))
        assertFalse(reminder.update(p, StopState.Docked(stops[2]), false))
        assertFalse(reminder.update(p, StopState.Moving, false))
    }

    @Test fun fleetingScheduleChangesDoNotTriggerContradictoryAnnouncements() {
        val change = ArrivalChange(route.arrival)
        assertNull(change.update(route.arrival + 360, start))
        assertNull(change.update(route.arrival, start + 6))
        assertNull(change.update(route.arrival - 200, start + 18))
        assertEquals(-200.0, change.update(route.arrival - 200, start + 35))
        assertNull(change.update(route.arrival - 200, start + 60))
    }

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
