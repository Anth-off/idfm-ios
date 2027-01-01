package com.anthoff.ligne.core

import kotlin.test.*

class RailBoardingTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private val quay = Coordinate(0.0, 0.0)
    private val previous = Leg("before", Leg.Kind.transit, start - 500, start - 90, null, null)
    private val walk = Leg("change", Leg.Kind.transfer, start - 90, start - 40, null, null)
    private val booked = setOf(previous.id)

    private fun trip(mode: TransitMode = TransitMode.rer): Journey {
        val line = LineInfo("x", "EX", mode, "Ligne", "111111", "FFFFFF", "Jardin")
        val stops = listOf("Marché", "Canal", "Jardin").mapIndexed { i, name ->
            val at = start + i * 120
            StopTime("stop$i", name, Coordinate(0.0, i * 0.02), at, at)
        }
        val ride = Leg("next", Leg.Kind.transit, start, start + 240, null, null, line, stops)
        val exit = Leg("exit", Leg.Kind.walk, ride.arrival, ride.arrival + 80, null, null)
        return Journey("trip", previous.departure, exit.arrival, 1, 0.0, null, null, listOf(previous, walk, ride, exit))
    }

    private fun live(route: Journey, now: Date, boarded: Set<String> = booked, fix: Stillness.Fix? = null) =
        TripTracker.progress(route, now, fix?.coordinate, fix?.accuracy, boarded)

    @Test fun noRideNoExitAndNoArrivalWithoutBoardingEvenAfterResume() {
        for (mode in listOf(TransitMode.rer, TransitMode.train)) {
            val route = trip(mode)
            assertEquals(TripProgress.Phase.transfer, live(route, start - 60).phase)
            val saved = ActiveRide(route, route.arrival, booked, start + 40)
            assertTrue(saved.resumable(start + 350))
            assertFalse(saved.copy(boarded = booked + "next").resumable(start + 350))
            assertFalse(saved.resumable(route.arrival + GuidanceLifetime.graceAfterArrival + 1))
            for (s in listOf(-20, 0, 45, 123, 245, 330, 700)) {
                val now = start + s
                val guard = BoardingGuard()
                val adjusted = guard.adjust(route, live(route, now), now, booked, null, null,
                    0.0, TrainMotionPhase.unknown) { fail("Montée sans observation") }
                val p = live(adjusted, now)
                assertEquals(TripProgress.Phase.waiting, p.phase, "Attente à $s s")
                assertEquals("next", Connection.next(adjusted, p)?.target?.id)
                assertEquals("Marché", p.targetName)
                assertNull(p.stopsRemaining)
                assertNull(p.nextStop)
                assertEquals(s >= 0, p.awaitingBoarding)
                if (s >= 0) {
                    assertNull(VoiceScript.step(p, route, null, now))
                    assertTrue(TripTexts.make(p, route, now).bigValue.isBlank())
                }
                assertEquals(0.0, p.legFraction)
                assertTrue(p.remaining >= 320)
                assertTrue(p.arrival > now)
            }
        }
    }

    @Test fun theClockCannotOverrideWalkingOrAPoorSignal() {
        var route = trip()
        val guard = BoardingGuard()
        for (s in -25..470) {
            val now = start + s
            val point = Stillness.Fix(quay, if (s < 12) 8.0 else 95.0, now)
            route = guard.adjust(route, live(route, now, fix = point), now, booked, point,
                if (s < 12) 0.0 else null, if (s in 15..40) 10.0 else 0.0,
                TrainMotionPhase.unknown) { fail("Montée pendant une marche ou un arrêt") }
            assertEquals(TripProgress.Phase.waiting, live(route, now).phase, "Attente à $s s")
        }
        assertEquals(previous, route.legs.first())
        assertEquals(walk, route.legs[1])
    }

    @Test fun firstRailTripAndManualDenialAlsoWaitForEvidence() {
        val route = trip().let { it.copy(departure = start, legs = it.legs.drop(2)) }
        val denied = route.departed(0, 0, start + 60)
        assertEquals(TripProgress.Phase.waiting, live(route, start, emptySet()).phase)
        assertEquals(TripProgress.Phase.waiting, live(denied, start + 61, emptySet()).phase)
        assertEquals(TripProgress.Phase.riding, live(denied, start + 61, setOf("next")).phase)
    }

    @Test fun confirmedTrainAndTimetablePreviewKeepTheirNormalProgression() {
        val route = trip()
        val confirmed = booked + "next"
        for (s in listOf(0, 60, 200, 245, 350)) {
            val now = start + s
            assertEquals(TripTracker.progress(route, now), live(route, now, confirmed))
        }
        assertEquals(TripProgress.Phase.riding, TripTracker.progress(route, start + 30).phase)
        assertEquals(TripProgress.Phase.riding, live(trip(TransitMode.bus), start + 30).phase)
    }

    @Test fun actualDepartureAfterALongWaitKeepsPreviousLegsAndAllStops() {
        val route = trip()
        val guard = BoardingGuard()
        val boarded = booked.toMutableSet()
        var adjusted = route
        for (s in 400..475) {
            val now = start + s
            val point = when {
                s < 416 -> Stillness.Fix(quay, 9.0, now)
                s < 470 -> null
                else -> Stillness.Fix(Coordinate(0.0, 0.01), 90.0, now)
            }
            adjusted = guard.adjust(adjusted, live(adjusted, now, boarded, point), now,
                boarded, point, null, 0.0, TrainMotionPhase.unknown) { boarded += it }
            if (s < 475) assertEquals(TripProgress.Phase.waiting, live(adjusted, now, boarded).phase)
        }
        assertEquals(booked + "next", boarded)
        assertEquals(route.legs.take(2), adjusted.legs.take(2))
        val p = live(adjusted, start + 475, boarded)
        assertEquals(TripProgress.Phase.riding, p.phase)
        assertEquals(2, p.stopsRemaining)
        assertEquals("Canal", p.nextStop?.name)
    }

    @Test fun oneFastFixOrTwoFixesInReverseCannotBoardTheTrain() {
        val route = trip()
        val guard = BoardingGuard()
        val boarded = booked.toMutableSet()
        fun sample(s: Int, x: Double, measured: Int = s, walking: Double = 0.0): Journey {
            val now = start + s
            val point = Stillness.Fix(Coordinate(0.0, x), 10.0, start + measured)
            return guard.adjust(route, live(route, now, boarded, point), now,
                boarded, point, 16.0, walking, TrainMotionPhase.unknown) { boarded += it }
        }
        sample(20, 0.006)
        sample(21, 0.006, measured = 20)
        sample(23, 0.0056)
        sample(25, 0.006, walking = 4.0)
        sample(26, 0.006)
        assertEquals(booked, boarded)
        val actual = sample(30, 0.0066)
        assertEquals(booked + "next", boarded)
        assertEquals(route.legs.take(2), actual.legs.take(2))
        assertEquals(TripProgress.Phase.riding, live(actual, start + 30, boarded).phase)
    }

    @Test fun replanCannotReuseThePreviousBoarding() {
        val base = trip()
        val collision = base.copy(departure = start, legs = listOf(base.legs[2].copy(id = previous.id), base.legs[3]))
        val replanned = collision.separateRides(booked)
        assertNotEquals(previous.id, replanned.legs.first().id)
        assertEquals(TripProgress.Phase.waiting, live(replanned, start + 30).phase)
        assertSame(replanned, replanned.separateRides(booked))
        val calibration = Calibration(previous, 0, Ground.off, RecordingSetup())
        assertEquals(replanned.legs.first(), calibration.following(replanned))
        assertEquals(replanned.legs.first(), calibration.step("montee", replanned).leg)
        assertEquals(TripProgress.Phase.waiting, live(replanned, start + 45).phase)
    }

    @Test fun aLateManualBoardingStartsAtTheFirstStation() {
        val route = trip()
        val at = start + 155
        val updated = route.boardedManually(2, at)
        val p = live(updated, at, booked + "next")
        assertEquals(TripProgress.Phase.riding, p.phase)
        assertEquals(2, p.stopsRemaining)
        assertEquals(at, p.legStart)
        assertEquals(route.legs.take(2), updated.legs.take(2))
    }

    @Test fun calibrationFollowsMissionChangesDuringTheRide() {
        val route = trip()
        val leg = route.legs[2]
        val current = Calibration(leg, 1, Ground.moving, RecordingSetup())
        val extra = leg.stops.first().copy(id = "extra", name = "Parc")
        val revised = route.withLeg(2) { it.copy(stops = listOf(it.stops.first(), extra) + it.stops.drop(1)) }
        val refreshed = current.refreshed(revised)
        assertEquals("Canal", refreshed.station?.name)
        assertEquals(2, refreshed.index)
        assertEquals("Jardin", refreshed.next?.name)
        assertEquals(4, refreshed.stationChoices(revised).first().stops.size)
        val direct = route.withLeg(2) { it.copy(stops = listOf(it.stops.first(), it.stops.last())) }
        val unknown = refreshed.refreshed(direct)
        assertNull(unknown.station)
        assertNull(unknown.next)
        val chosen = unknown.atStation(direct.legs[2], 1)
        assertEquals("Jardin", chosen.station?.name)
        assertEquals(Ground.stopped, chosen.ground)
        assertEquals(1, current.index)
    }

    @Test fun replanAndNewBoardingReplaceTheOldListWithoutChangingPastMarkers() {
        val route = trip()
        val former = previous.copy(stops = listOf(
            StopTime("old", "Pont", null, previous.departure, previous.departure),
            StopTime("end", "Marché", quay, previous.arrival, previous.arrival)))
        val off = Calibration(former, 1, Ground.off, RecordingSetup())
        val next = route.copy(legs = route.legs.drop(2))
        val updated = off.refreshed(next)
        assertEquals(listOf("next"), updated.stationChoices(next).map { it.id })
        val moving = updated.step("montee", next).step("depart", next)
        assertEquals("Canal", moving.next?.name)
        val docked = moving.step("quai", next)
        assertEquals("stop1", docked.station?.id)
        assertEquals("Jardin", docked.next?.name)
        assertEquals("end", off.station?.id)
        assertEquals(Ground.off, off.ground)
        assertEquals(TripProgress.Phase.waiting, live(next, start + 10).phase)
    }
}
