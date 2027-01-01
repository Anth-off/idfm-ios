package com.anthoff.ligne.core

import kotlin.math.*
import kotlin.test.*

class TrainProjectionTest {
    @Test fun flatMapShowsOnlyTheRoof() {
        val flat = TrainProjection(0.0)
        val side = assertNotNull(flat.section(40f, 0f, 1f))
        assertEquals(0f, side.lift)
        assertEquals(side.width, side.acrossY)
        assertEquals(0f, side.acrossX, 0.001f)
        assertNull(flat.section(0f, 0f, 1f))
        assertNull(flat.section(Float.NaN, 1f, 1f))
    }

    @Test fun theRoofAndTheNearSideRemainVisibleFromEitherDirection() {
        val camera = TrainProjection(RideMapPolicy.trainPitch)
        val right = assertNotNull(camera.section(40f, 0f, 1f))
        val left = assertNotNull(camera.section(-40f, 0f, 1f))
        assertTrue(right.lift > right.width / 2)
        assertTrue(right.acrossY > right.lift)
        assertEquals(right.lift, left.lift)
        assertEquals(right.acrossY, -left.acrossY)
        val front = assertNotNull(camera.section(0f, 40f * camera.depth, 1f))
        assertEquals(-right.width, front.acrossX, 0.001f)
        assertEquals(0f, front.acrossY)
    }

    @Test fun eachCarKeepsItsCrossSectionOnABend() {
        val camera = TrainProjection(RideMapPolicy.trainPitch)
        for (i in 0..360 step 5) {
            val angle = Math.toRadians(i.toDouble())
            val x = cos(angle).toFloat()
            val y = sin(angle).toFloat()
            val section = assertNotNull(camera.section(x * 42, y * 42 * camera.depth, 1f))
            val groundY = section.acrossY / camera.depth
            assertEquals(0f, section.acrossX * x + groundY * y, 0.001f)
            assertEquals(42 * 0.37f, hypot(section.acrossX, groundY), 0.001f)
        }
    }

    @Test fun theCabFacesSlightlyTowardsTheTravellerAcrossNorth() {
        for (heading in listOf(359.0, 0.0, 1.0, 90.0, 180.0)) {
            val camera = RideMapPolicy.sideBearing(heading, rail = true)
            assertEquals(108.0, RideMapPolicy.shortestTurn(camera, heading))
            assertEquals(90.0, RideMapPolicy.shortestTurn(RideMapPolicy.sideBearing(heading), heading))
        }
    }
}
