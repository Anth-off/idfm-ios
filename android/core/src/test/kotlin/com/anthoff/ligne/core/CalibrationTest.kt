package com.anthoff.ligne.core

import kotlin.test.*
import kotlinx.serialization.json.*

class CalibrationTest {
    private val now = Date(50_000.0)
    private fun leg(id: String, start: Date, mode: TransitMode): Leg {
        val stops = listOf("Jardin", "Parc", "Marché", "Prairie").mapIndexed { index, name ->
            val at = start + index * 120
            StopTime("s$index", name, null, at, at + 10)
        }
        val line = LineInfo(id, "EX", mode, "Ligne", "111111", "FFFFFF", "Prairie")
        return Leg(id, Leg.Kind.transit, start, start + 360, null, null, line, stops)
    }

    private val bus = leg("bus", now, TransitMode.bus)
    private val rail = leg("train", now + 480, TransitMode.rer)
    private val journey = Journey("exemple", now, now + 840, 1, 0.0, null, null, listOf(bus, rail))
    private val initial = Calibration(bus, 0, Ground.waiting, RecordingSetup())

    @Test fun skippedStopAndTrafficLightNeverMeanAlighting() {
        val moving = initial.step("montee", journey).step("depart", journey)
        val skip = moving.step("passe", journey)
        assertEquals(Ground.moving, skip.ground)
        assertEquals("s1", skip.station?.id)
        val red = skip.step("arret-voie", journey)
        assertEquals(Ground.between, red.ground)
        assertEquals("s2", red.next?.id)
        val docked = red.step("repart-voie", journey).step("quai", journey)
        assertEquals(Ground.stopped, docked.ground)
        assertEquals("s2", docked.station?.id)
        assertEquals("s0", initial.station?.id)
    }

    @Test fun boardingTheNextLineResetsStation() {
        val last = initial.step("gare", journey, 3)
        assertEquals(last, last.step("passe", journey))
        val following = last.step("descente", journey).step("montee", journey)
        assertEquals(Ground.stopped, following.ground)
        assertEquals(rail.id, following.leg?.id)
        assertEquals(0, following.index)
    }

    @Test fun correctionDoesNotChangeThePredictedStation() {
        val progress = TripTracker.progress(journey, now + 30)
        val suggested = Calibration.suggested(journey, progress, now + 30, RecordingSetup())
        val changed = suggested.step("quai", journey, 2)
        assertEquals("s2", changed.station?.id)
        assertEquals("s1", progress.nextStop?.id)
        val state = buildJsonObject { put("prochain", "s1") }
        val mark = changed.label(8, "erreur", journey, state, reason = "en-retard")
        assertEquals("s2", mark["gareVerite"]?.jsonPrimitive?.content)
        assertEquals("a-quai", mark["verite"]?.jsonPrimitive?.content)
        assertEquals("s1", mark["app"]?.jsonObject?.get("prochain")?.jsonPrimitive?.content)
        assertEquals("en-retard", mark["raison"]?.jsonPrimitive?.content)
    }

    @Test fun undoUsesTheActualLabelAndOnlyForFifteenSeconds() {
        val snapshot = CalibrationUndo(initial, 11, 40.0)
        assertTrue(snapshot.available(54.9))
        assertFalse(snapshot.available(55.0))
        val event = snapshot.before.label(12, "annule", journey, null, undo = snapshot.label)
        assertEquals(11, event["annule"]?.jsonPrimitive?.int)
        assertEquals("quai", event["verite"]?.jsonPrimitive?.content)
        assertEquals("s0", event["gareVerite"]?.jsonPrimitive?.content)
    }

    @Test fun placeMatchesSharedRecordingFormat() {
        val start = initial.copy(setup = RecordingSetup("queue", "bout", "poche-veste", "assis", "Essai"))
        val event = start.label(0, "debut", journey, null)
        assertEquals(setOf("voiture", "place", "telephone", "posture", "note"), event["setup"]?.jsonObject?.keys)
        assertEquals("poche-veste", event["setup"]?.jsonObject?.get("telephone")?.jsonPrimitive?.content)
        assertEquals("s0", event["gare"]?.jsonObject?.get("id")?.jsonPrimitive?.content)
        assertEquals(0, event["section"]?.jsonPrimitive?.int)
    }
}
