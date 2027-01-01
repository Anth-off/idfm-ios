package com.anthoff.ligne.core

import kotlin.math.*
import kotlin.test.*

class VehicleProjectionTest {
    @Test fun flatMapShowsOnlyTheRoof() {
        val flat = VehicleProjection(0.0)
        val side = assertNotNull(flat.section(40f, 0f, 1f, VehicleShape.Kind.rail))
        assertEquals(0f, side.lift)
        assertEquals(side.width, side.acrossY)
        assertEquals(0f, side.acrossX, 0.001f)
        assertNull(flat.section(0f, 0f, 1f, VehicleShape.Kind.rail))
        assertNull(flat.section(Float.NaN, 1f, 1f, VehicleShape.Kind.rail))
    }

    @Test fun theRoofAndTheNearSideRemainVisibleFromEitherDirection() {
        val camera = VehicleProjection(RideMapPolicy.threeQuarterPitch)
        val right = assertNotNull(camera.section(40f, 0f, 1f, VehicleShape.Kind.rail))
        val left = assertNotNull(camera.section(-40f, 0f, 1f, VehicleShape.Kind.rail))
        assertTrue(right.lift > right.width / 2)
        assertTrue(right.acrossY > right.lift)
        assertEquals(right.lift, left.lift)
        assertEquals(right.acrossY, -left.acrossY)
        val front = assertNotNull(camera.section(0f, 40f * camera.depth, 1f, VehicleShape.Kind.rail))
        assertEquals(-right.width, front.acrossX, 0.001f)
        assertEquals(0f, front.acrossY)
    }

    @Test fun eachCarKeepsItsCrossSectionOnABend() {
        val camera = VehicleProjection(RideMapPolicy.threeQuarterPitch)
        for (i in 0..360 step 5) {
            val angle = Math.toRadians(i.toDouble())
            val x = cos(angle).toFloat()
            val y = sin(angle).toFloat()
            val section = assertNotNull(camera.section(x * 42, y * 42 * camera.depth, 1f, VehicleShape.Kind.rail))
            val groundY = section.acrossY / camera.depth
            assertEquals(0f, section.acrossX * x + groundY * y, 0.001f)
            assertEquals(42 * 0.37f, hypot(section.acrossX, groundY), 0.001f)
        }
    }

    @Test fun theCabFacesSlightlyTowardsTheTravellerAcrossNorth() {
        for (heading in listOf(359.0, 0.0, 1.0, 90.0, 180.0)) {
            val camera = RideMapPolicy.sideBearing(heading, threeQuarter = true)
            assertEquals(108.0, RideMapPolicy.shortestTurn(camera, heading))
            assertEquals(90.0, RideMapPolicy.shortestTurn(RideMapPolicy.sideBearing(heading), heading))
        }
    }

    @Test fun busKeepsItsWidthAndTheVisibleSideChangesWithDirection() {
        val camera = VehicleProjection(RideMapPolicy.threeQuarterPitch)
        val bus = VehicleShape.Kind.bus
        val right = assertNotNull(camera.section(72f, 0f, 1f, bus))
        val left = assertNotNull(camera.section(-72f, 0f, 1f, bus))
        assertEquals(72f * 0.28f, right.width, 0.001f)
        assertTrue(right.acrossY > 0f && left.acrossY < 0f)
        assertEquals(right.lift, left.lift)
        assertTrue(right.lift > 12f)
        val front = assertNotNull(camera.section(0f, 72f * camera.depth, 1f, bus))
        assertEquals(-right.width, front.acrossX, 0.001f)
        assertEquals(0f, front.acrossY)
        assertEquals(0f, assertNotNull(VehicleProjection(0.0).section(72f, 0f, 1f, bus)).lift)
    }

    @Test fun busesAndTrainsShareTheSameThreeQuarterAngle() {
        val line = LineInfo("x", "EX", TransitMode.bus, "Ligne", "114477", "FFFFFF", "Jardin")
        for (mode in listOf(TransitMode.bus, TransitMode.rer, TransitMode.metro, TransitMode.tram)) {
            val shape = VehicleShape.of(line.copy(mode = mode))
            assertTrue(shape.hasVolume)
            val camera = RideMapPolicy.sideBearing(85.0, shape.hasVolume)
            assertEquals(108.0, RideMapPolicy.shortestTurn(camera, 85.0))
        }
        assertFalse(VehicleShape.of(line.copy(mode = TransitMode.cable)).hasVolume)
    }
}
