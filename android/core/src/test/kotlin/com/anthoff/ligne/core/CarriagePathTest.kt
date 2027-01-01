package com.anthoff.ligne.core

import kotlin.test.*

class CarriagePathTest {
    private val origin = Coordinate(0.0, 0.0)
    private val bend = Coordinate(0.0, 0.002)
    private val end = Coordinate(0.002, 0.002)
    private val rail = CarriagePath(listOf(origin, origin, bend, bend, end, end))

    @Test fun leadingCarsTurnBeforeTheRearCars() {
        val points = rail.anchors(rail.locate(bend), 120.0, 6)
        assertEquals(8, points.size)
        assertEquals(bend, points.first())
        assertEquals(bend, points[4])
        assertEquals(90.0, points[1].bearing(points[2]), 0.01)
        assertEquals(0.0, points[6].bearing(points[7]), 0.01)
        for ((a, b) in points.drop(1).zipWithNext()) assertEquals(20.0, a.distance(b), 0.1)
    }

    @Test fun neitherPlatformCollapsesTheCars() {
        for (station in listOf(origin, end)) {
            val points = rail.anchors(rail.locate(station), 140.0, 5)
            assertTrue(points.first().distance(station) < 0.1)
            assertEquals(6, points.drop(1).distinct().size)
            assertEquals(140.0, points[1].distance(points.last()), 0.1)
        }
    }

    @Test fun missingOrDegenerateTracksRequestTheFallback() {
        for (points in listOf(emptyList(), listOf(origin), listOf(origin, origin))) {
            val path = CarriagePath(points)
            assertFalse(path.near(0.0, origin))
            assertTrue(path.anchors(path.locate(origin), 140.0, 5).isEmpty())
        }
        val away = Coordinate(0.001, 0.001)
        assertFalse(rail.near(rail.locate(away), away))
        assertTrue(rail.near(rail.locate(bend), bend))
    }

    private val line = LineInfo("x", "EX", TransitMode.rer, "Ligne", "114477", "FFFFFF", "Jardin")

    @Test fun railSymbolFitsTheMap() {
        val train = VehicleShape.of(line)
        assertEquals(5, train.cars)
        assertTrue(train.displayLength(15.6, 0.0, 320.0) in 150.0..240.0)
        assertTrue(train.displayLength(19.0, 0.0, 180.0) < 145.0)
        assertTrue(train.displayLength(8.0, 0.0, 320.0) < 90.0)
    }

    @Test fun everyRideUsesOneVehicleDrawing() {
        val now = Date.now()
        val leg = Leg("x", Leg.Kind.transit, now, now + 100.0, null, null, line)
        val progress = TripProgress(TripProgress.Phase.riding, 0, leg, null, null, 2, null, emptyList(),
            "Jardin", origin, false, null, 0.0, 0.0, now, now + 100.0, now + 100.0, 100.0)
        for (mode in TransitMode.entries) {
            val vehicle = assertNotNull(VehicleShape.during(progress.copy(leg = leg.copy(line = line.copy(mode = mode)))))
            when (mode) {
                TransitMode.bus, TransitMode.other -> {
                    assertEquals(VehicleShape.Kind.bus, vehicle.kind)
                    assertEquals(1, vehicle.cars)
                    assertTrue(vehicle.displayLength(16.7, 0.0, 320.0) in 60.0..75.0)
                    assertTrue(vehicle.displayLength(20.0, 0.0, 180.0) < 60.0)
                }
                TransitMode.cable -> assertEquals(VehicleShape.Kind.cabin, vehicle.kind)
                else -> assertTrue(vehicle.kind == VehicleShape.Kind.rail && vehicle.cars >= 3)
            }
        }
        for (phase in TripProgress.Phase.entries - TripProgress.Phase.riding) {
            assertNull(VehicleShape.during(progress.copy(phase = phase)))
        }
        assertNull(VehicleShape.during(progress.copy(leg = null)))
        assertNull(VehicleShape.during(null))
    }

    @Test fun busStaysCenteredAndTurnsAtTheBend() {
        val at = rail.locate(bend)
        val length = VehicleShape.of(line.copy(mode = TransitMode.bus)).length
        val (center, heading) = assertNotNull(rail.pose(at, length))
        assertEquals(bend, center)
        assertEquals(45.0, heading, 0.1)
        assertEquals(90.0, assertNotNull(rail.pose(at - length, length)).second, 0.1)
        assertEquals(0.0, assertNotNull(rail.pose(at + length, length)).second, 0.1)
        assertNull(CarriagePath(emptyList()).pose(0.0, length))
    }
}
