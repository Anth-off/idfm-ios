package com.anthoff.ligne.core

import kotlin.test.*

class RailMissionTest {
    private val now = Date.ofMillis(1_000_000_000_000L)
    private val line = LineInfo("x", "EX", TransitMode.rer, "Ligne", "111111", "FFFFFF", "Parc", "TEST")
    private fun call(id: String, delta: Int, x: Double) =
        StopTime(id, id, Coordinate(0.0, x), now + delta, now + delta)
    private val calls = listOf(call("Début", 0, 0.0), call("Place", 150, 0.01), call("Parc", 360, 0.02))
    private val local = Leg("local", Leg.Kind.transit, now, now + 360, null, null, line,
        calls, calls.mapNotNull { it.coordinate }, isRealtime = true, vehicleJourneyID = "local")
    private val direct = local.retimed(420.0).let {
        it.copy(id = "express", stops = listOf(it.stops.first(), it.stops.last()),
            line = line.copy(headsign = "DEMO"), vehicleJourneyID = "direct")
    }
    private val onward = local.retimed(1000.0).copy(id = "suite")
    private val wait = Leg("attente", Leg.Kind.wait, direct.arrival, onward.departure, null, null)
    private val trip = Journey("trajet", direct.departure, onward.arrival, 1, 0.0, null, null, listOf(direct, wait, onward))

    @Test fun replacingTheRunUpdatesStopsAndPreservesTheTransfer() {
        val candidate = RailMission.match(direct, now + 10, listOf(direct, local))
        assertEquals(local, candidate)
        val route = assertNotNull(RailMission.replace(trip, 0, assertNotNull(candidate)))
        val section = route.legs.first()
        assertEquals(direct.id, section.id)
        assertEquals(local.vehicleJourneyID, section.vehicleJourneyID)
        assertEquals("TEST", RailMission.code(section))
        assertEquals(calls, section.stops)
        assertEquals(local.arrival, route.legs[1].departure)
        assertEquals(onward.departure, route.legs[1].arrival)
        assertEquals(onward, route.legs.last())
        assertEquals(trip.arrival, route.arrival)
        val progress = TripTracker.progress(route, now + 30)
        assertEquals(2, progress.stopsRemaining)
        assertEquals(calls[1].id, progress.nextStop?.id)
    }

    @Test fun noGuessBetweenCloseTrainsOrOnAnUnverifiedTimetable() {
        val another = local.retimed(25.0).copy(vehicleJourneyID = "autre")
        assertNull(RailMission.match(direct, now, listOf(local, another)))
        assertNull(RailMission.match(direct, now, listOf(local.copy(isRealtime = false))))
        assertNull(RailMission.match(direct, now + 180, listOf(local)))
        assertNull(RailMission.match(direct, direct.departure, listOf(local)))
        assertEquals(local, RailMission.match(direct, now, listOf(local, local)))
    }

    @Test fun incompatibleTrainsAreRejected() {
        assertNull(RailMission.replace(trip, 0, local.copy(line = line.copy(id = "autre"))))
        assertNull(RailMission.replace(trip, 0, local.copy(stops = calls.dropLast(1))))
        assertNull(RailMission.replace(trip, 0, local.copy(stops = calls.reversed())))
        assertNull(RailMission.replace(trip, 0, local.retimed(800.0)))
        assertNull(RailMission.replace(trip, 0, local.copy(vehicleJourneyID = null)))
        assertTrue(RailMission.options(direct, listOf(trip)).isEmpty())
    }

    @Test fun earlierTrainNeedsRepeatedForwardSpeedsAndPlatformHistory() {
        fun confirmed(wait: Boolean, reverse: Boolean, samples: Int): Boolean {
            val guard = BoardingGuard()
            var seen = false
            fun sample(s: Int, x: Double, speed: Double, accuracy: Double) {
                val at = now + s
                guard.adjust(trip, TripTracker.progress(trip, at), at, emptySet(),
                    Stillness.Fix(Coordinate(0.0, x), accuracy, at), speed, 0.0,
                    TrainMotionPhase.unknown, speedAccuracy = 1.0) { seen = true }
            }
            if (wait) for (s in -20..-5) sample(s, 0.0, 0.0, 10.0)
            for (s in 1..samples) sample(s, s * (if (reverse) -0.00015 else 0.00015), 14.0, 60.0)
            return seen
        }
        assertFalse(confirmed(true, false, 1))
        assertFalse(confirmed(false, false, 4))
        assertFalse(confirmed(true, true, 4))
        assertTrue(confirmed(true, false, 4))
    }
}
