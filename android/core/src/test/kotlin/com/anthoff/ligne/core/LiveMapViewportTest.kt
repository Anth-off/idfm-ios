package com.anthoff.ligne.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class LiveMapViewportTest {
    private fun frame(
        height: Int = 800, controls: Int = 100, footer: Int = 160, card: Int? = 300,
    ) = LiveMapViewport.measure(height, controls, footer, card, attributionHeight = 24, minMapHeight = 148)

    @Test fun selectedVehicleIsAboveCardAndReducedGuidance() {
        val view = frame()
        val cardTop = 800 - 160 - 300
        assertTrue(800 / 2 > cardTop) // Le milieu de l'écran est masqué.
        assertEquals(100, view.top)
        assertEquals(cardTop, 800 - view.attributionBottom)
        assertEquals(208, (view.top + 800 - view.bottom) / 2)
    }

    @Test fun newStopsAndGuidanceMoveTheCenterWithTheVisibleSpace() {
        fun center(view: LiveMapViewport) = (view.top + 800 - view.bottom) / 2
        assertEquals(40, center(frame(card = 220)) - center(frame()))
        assertEquals(35, center(frame(footer = 90)) - center(frame()))
        assertEquals(45, center(frame(controls = 190)) - center(frame()))
    }

    @Test fun shortScreenKeepsPartOfTheMapAndScrollsTheRestOfTheCard() {
        val view = frame(height = 480)
        assertEquals(110, view.maxCardHeight)
        assertEquals(86, 480 - view.top - view.bottom)
        val rotating = frame(height = 260, controls = 320)
        assertTrue(rotating.top + rotating.bottom < 260)
    }

    @Test fun closingTheCardClearsCameraPaddingButKeepsTheAttributionVisible() {
        val view = frame(card = null)
        assertEquals(0, view.top)
        assertEquals(0, view.bottom)
        assertEquals(160, view.attributionBottom)
    }
}
