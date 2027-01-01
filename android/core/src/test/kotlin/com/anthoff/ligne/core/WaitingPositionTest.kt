package com.anthoff.ligne.core

import kotlin.test.*

class WaitingPositionTest {
    private val start = Date.ofMillis(1_000_000_000_000L)
    private fun point(metres: Number) = Coordinate(0.0, metres.toDouble() / 111_195)
    private val line = LineInfo("x", "EX", TransitMode.train, "Ligne", "114477", "FFFFFF", "Jardin")
    private val stops = listOf(
        StopTime("a", "Marché", point(0), start + 300, start + 300),
        StopTime("b", "Jardin", point(900), start + 420, start + 420),
    )
    private val wait = Leg("wait", Leg.Kind.wait, start, start + 300, null, null)
    private val train = Leg("train", Leg.Kind.transit, start + 300, start + 420, null, null,
        line, stops, stops.mapNotNull { it.coordinate })
    private val route = Journey("trip", start, start + 420, 0, 0.0, null, null, listOf(wait, train))
    private val projection = GuidanceProjection()

    private fun tick(seconds: Int, metres: Number?, accuracy: Double = 5.0, stamp: Int = seconds,
                     speed: Double? = null, trip: Journey = route, walking: Boolean = false): TripProgress {
        val now = start + seconds
        val fix = metres?.let { Stillness.Fix(point(it), accuracy, start + stamp) }
        val p = TripTracker.progress(trip, now, fix?.coordinate, fix?.accuracy)
        projection.update(trip, p, StopState.Moving, now, fix, speed, walking = walking)
        return p
    }

    @Test fun oneNetworkJumpCannotAnimateAnEntireWalk() {
        val first = tick(0, 120)
        assertEquals(TripProgress.Phase.waiting, first.phase)
        for (t in 1..13) {
            val p = tick(t, 187, 42.0, stamp = 1)
            assertEquals(first.position, p.position)
        }
        assertEquals(first.position, tick(14, 121).position)
    }

    @Test fun signalLossDoesNotWalkThePassengerToThePlatform() {
        val first = tick(0, 120)
        for (t in 1..80) {
            val p = tick(t, if (t <= 29) 120 else null, stamp = 0)
            assertEquals(first.position, p.position)
            if (t >= 30) assertTrue(p.positionIsEstimated)
        }
        assertEquals(first.position, tick(81, 122).position)
    }

    @Test fun stationaryScatterAndAlternatingAccuracyDoNotMoveThePin() {
        val first = tick(0, 120, speed = 0.0)
        for (t in 1..36) {
            val p = when (t % 4) {
                0 -> tick(t, 123, speed = 0.0)
                1 -> tick(t, 116, 10.0)
                2 -> tick(t, 145, 31.0)
                else -> tick(t, 109, 80.0)
            }
            assertEquals(first.position, p.position)
        }
    }

    @Test fun walkingIsVisibleEvenWithoutASpeedOrStepSensor() {
        for (t in 0..24) {
            val current = 120 - 1.4 * t
            val p = tick(t, current)
            if (t > 12) assertTrue(p.position!!.distance(point(current)) < 6.0)
        }
    }

    @Test fun confirmedBetterFixCanCorrectTheInitialPosition() {
        tick(0, 140, 45.0)
        tick(1, 120)
        tick(2, 121)
        for (t in 3..12) tick(t, 120)
        val p = tick(13, 121)
        assertTrue(p.position!!.distance(point(120)) < 3)
        assertFalse(p.positionIsEstimated)
    }

    @Test fun aNewJourneyAndActualBoardingReleaseTheAnchor() {
        tick(0, 120)
        assertEquals(point(420), tick(1, 420, trip = route.copy(id = "new")).position)
        tick(295, 15)
        val ride = tick(324, 160, speed = 12.0)
        assertEquals(TripProgress.Phase.riding, ride.phase)
        assertTrue(ride.position!!.distance(point(160)) < 4)
    }

    @Test fun measuredStepsAndSpeedMoveThePinWithoutReframingEachStep() {
        val first = tick(0, 120).position!!
        assertTrue(RideMapPolicy.reframeWaiting(null, first, point(0)))
        val steps = tick(1, 118, walking = true)
        assertEquals(point(118), steps.position)
        assertFalse(RideMapPolicy.reframeWaiting(first, steps.position!!, point(0)))
        for (t in 2..6) assertEquals(point(120 - t * 2), tick(t, 120 - t * 2, speed = 1.8).position)
        assertTrue(RideMapPolicy.reframeWaiting(first, point(108), point(0)))
    }

    @Test fun afterAGapOneFixIsNotEnoughToRelocateThePassenger() {
        val first = tick(0, 120)
        tick(60, null)
        for (t in 61..64) assertEquals(first.position, tick(t, 40, stamp = 61).position)
        assertEquals(first.position, tick(65, 41).position)
        assertEquals(point(40), tick(66, 40).position)
    }

    @Test fun aStationaryNetworkShiftDoesNotBecomeMovementAfterATimeout() {
        val first = tick(0, 120, speed = 0.0)
        for (t in 1..45) assertEquals(first.position, tick(t, 149, 18.0, speed = 0.0).position)
    }

    @Test fun waitingWithoutAnyFixRemainsEstimatedUntilTheFirstMeasurement() {
        assertTrue(tick(0, null).positionIsEstimated)
        val real = tick(1, 120)
        assertFalse(real.positionIsEstimated)
        assertEquals(point(120), real.position)
    }

    @Test fun theFirstNetworkJumpAfterATransferDoesNotMoveThePin() {
        val walk = Leg("passage", Leg.Kind.transfer, start - 60, start, null, null)
        val transfer = route.copy(departure = walk.departure, legs = listOf(walk, wait, train))
        val before = tick(-1, 120, trip = transfer)
        assertEquals(TripProgress.Phase.transfer, before.phase)
        val after = tick(0, 185, 45.0, trip = transfer)
        assertEquals(TripProgress.Phase.waiting, after.phase)
        assertEquals(before.position, after.position)
    }

    @Test fun oldSamplesAndSpeedSpikesAreNotWalkingEvidence() {
        val before = tick(0, 120)
        for (t in 1..3) assertEquals(before.position, tick(t, 175, speed = 4.0).position)
        assertEquals(before.position, tick(4, 176, speed = 4.0, stamp = 1).position)
    }
}
