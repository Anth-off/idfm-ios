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
