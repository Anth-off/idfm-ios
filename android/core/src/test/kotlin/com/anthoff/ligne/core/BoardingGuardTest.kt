package com.anthoff.ligne.core

import kotlin.test.*

class BoardingGuardTest {
    private val now = Date.ofMillis(1_000_000_000_000L)
    private val quay = Coordinate(0.0, 0.0)
    private val guard = BoardingGuard()

    private fun route(mode: TransitMode): Journey {
        val line = LineInfo("x", "EX", mode, "Ligne", "111111", "FFFFFF", "Jardin")
        val first = StopTime("a", "Marché", quay, now, now)
        val second = StopTime("b", "Jardin", null, now + 500, now + 500)
        val leg = Leg("leg", Leg.Kind.transit, now, now + 500, null, null, line, listOf(first, second))
        return Journey("trip", now, now + 500, 0, 0.0, null, null, listOf(leg))
    }

    private fun tick(route: Journey, at: Date, speed: Double? = 0.0, accuracy: Double = 5.0,
                     boarded: Boolean = false, sample: Date = at, motion: TrainMotionPhase = TrainMotionPhase.unknown,
                     departures: List<Departure> = emptyList()): Journey {
        return guard.adjust(route, TripTracker.progress(route, at), at, if (boarded) setOf("leg") else emptySet(),
            Stillness.Fix(quay, accuracy, sample), speed, 0.0, motion, departures)
    }

    @Test fun noGhostRideWhileStandingAtBoardingStop() {
        var route = route(TransitMode.metro)
        for (elapsed in 0..70) {
            val at = now + elapsed
            route = tick(route, at, motion = TrainMotionPhase.moving)
            assertEquals(TripProgress.Phase.waiting, TripTracker.progress(route, at).phase)
        }
    }

    @Test fun undergroundDepartureNeedsTwoDistinctFixesAlongTheLine() {
        fun detected(mode: TransitMode, offset: Double, gap: Int = 8, walking: Boolean = false): Boolean {
            guard.reset()
            val base = route(mode)
            val leg = base.legs.single()
            val end = leg.stops.last().copy(coordinate = Coordinate(0.0, 0.02))
            val trip = base.copy(departure = now - 120, legs = listOf(leg.copy(stops = listOf(leg.stops.first(), end))))
            var boarded = false
            fun sample(at: Date, fix: Stillness.Fix) = guard.adjust(trip, TripTracker.progress(trip, at),
                at, emptySet(), fix, null, if (walking) 4.0 else 0.0, TrainMotionPhase.unknown) { boarded = true }
            sample(now - 90, Stillness.Fix(quay, 10.0, now - 90))
            val first = Stillness.Fix(Coordinate(0.0, offset), 100.0, now - 30)
            sample(now - 30, first)
            assertFalse(boarded)
            val last = first.copy(at = first.at + gap)
            val result = sample(now - 22, last)
            if (boarded) assertEquals(TripProgress.Phase.riding, TripTracker.progress(result, now - 22).phase)
            return boarded
        }
        assertTrue(detected(TransitMode.rer, 0.01))
        assertFalse(detected(TransitMode.rer, 0.01, gap = 0))
        assertFalse(detected(TransitMode.rer, -0.01))
        assertFalse(detected(TransitMode.rer, 0.01, walking = true))
        assertFalse(detected(TransitMode.bus, 0.01))
    }

    @Test fun aWalkOverlappingDepartureEndsOnlyWithEvidenceOfWaiting() {
        val walk = Leg("walk", Leg.Kind.walk, now - 60, now + 90, null, null)
        val base = route(TransitMode.rer)
        val trip = base.copy(departure = walk.departure, legs = listOf(walk) + base.legs)
        for (elapsed in 0..15) {
            val at = now + elapsed
            val adjusted = tick(trip, at, motion = TrainMotionPhase.stopped)
            assertEquals(if (elapsed < 15) TripProgress.Phase.walking else TripProgress.Phase.waiting,
                TripTracker.progress(adjusted, at).phase)
        }
    }

    @Test fun aNoisyFixAtZeroDoesNotHideTheShuttleDepartureAfterTransfer() {
        fun checkRide(mode: TransitMode, noisy: Boolean, walked: Boolean, stopped: Boolean): Boolean {
            guard.reset()
            val earlier = route(TransitMode.rer).legs.first().copy(id = "before", departure = now - 700, arrival = now - 200)
            val base = route(mode)
            val trip = base.copy(departure = earlier.departure, legs = listOf(earlier) + base.legs)
            var confirmed = false
            for (elapsed in 0..16) {
                val at = now - 60 + elapsed
                val phase = if (stopped && elapsed < 10) TrainMotionPhase.stopped else TrainMotionPhase.moving
                val fix = if (noisy && elapsed in 8..12) null else Stillness.Fix(quay, 8.0, at)
                val result = guard.adjust(trip, TripTracker.progress(trip, at), at, emptySet(), fix, 0.0,
                    if (walked && elapsed == 12) 2.0 else 0.0, phase) { confirmed = true }
                if (confirmed) {
                    assertEquals(16, elapsed)
                    assertEquals(TripProgress.Phase.riding, TripTracker.progress(result, at).phase)
                    assertEquals(earlier, result.legs.first())
                }
            }
            return confirmed
        }
        assertTrue(checkRide(TransitMode.other, noisy = true, walked = false, stopped = true))
        assertFalse(checkRide(TransitMode.other, noisy = false, walked = false, stopped = true))
        assertFalse(checkRide(TransitMode.metro, noisy = true, walked = true, stopped = true))
        assertFalse(checkRide(TransitMode.metro, noisy = true, walked = false, stopped = false))
        assertFalse(checkRide(TransitMode.bus, noisy = true, walked = false, stopped = true))
    }

    @Test fun manualBoardingAndMotionWinOverTimetable() {
        val route = route(TransitMode.bus)
        assertSame(route, tick(route, now, boarded = true))
        assertSame(route, tick(route, now, speed = 5.0))
        assertSame(route, tick(route, now, accuracy = 125.0))
        assertSame(route, tick(route, now, sample = now - 60))
    }

    @Test fun noSpeedRequiresSeveralRecentPositions() {
        val route = route(TransitMode.tram)
        assertSame(route, tick(route, now - 26, speed = null))
        assertSame(route, tick(route, now - 12, speed = null))
        assertEquals(now + 15, tick(route, now, speed = null).legs.first().departure)
    }

    @Test fun doNotWaitForeverOrSkipToTheNextScheduledBus() {
        val route = route(TransitMode.bus)
        val line = route.legs.first().line!!
        val scheduled = Departure(now + 200, null, line.direction, line, "a", false)
        val delayed = tick(route, now, departures = listOf(scheduled))
        assertEquals(now + 15, delayed.legs.first().departure)
        val tracked = tick(route, now, departures = listOf(scheduled.copy(isRealtime = true)))
        assertEquals(now + 200, tracked.legs.first().departure)
        var current = delayed
        for (second in 1..900) current = tick(current, now + second)
        assertEquals(now + 900, current.legs.first().departure)
        assertEquals(TripProgress.Phase.riding, TripTracker.progress(current, now + 900).phase)
    }

    @Test fun departureAfterAStopIsNotASecondArrival() {
        val leg = route(TransitMode.metro).legs.first()
        val dock = DockHold()
        val state = StopState.Docked(leg.stops.first())
        assertIs<StopState.Docked>(dock.apply(state, leg, now, quay, 5.0, 0.0, null, TrainMotionPhase.stopped, now))
        assertIs<StopState.Departing>(dock.apply(state, leg, now + 6, quay, 5.0, 0.0, null, TrainMotionPhase.moving, now + 5))
        assertIs<StopState.Departing>(dock.apply(state, leg, now + 7, quay, 5.0, 0.0, null, TrainMotionPhase.moving, now + 5))
    }
}
