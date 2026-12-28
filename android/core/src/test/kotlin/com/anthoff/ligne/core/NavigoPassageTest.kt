package com.anthoff.ligne.core

import kotlin.test.*

class NavigoPassageTest {
    private val source = "com.worldline.wallet"
    private val wallet = "com.google.android.apps.walletnfcrel"
    private val time = Date(50_000.0)

    private fun leg(id: String, mode: TransitMode, start: Date, origin: String, destination: String): Leg {
        val line = LineInfo(id, "EX", mode, "Ligne", "111111", "FFFFFF", destination)
        val stops = listOf(StopTime("entrée", origin, null, start, start),
            StopTime("milieu", "Parc", null, start + 300, start + 300),
            StopTime("sortie", destination, null, start + 600, start + 600))
        return Leg(id, Leg.Kind.transit, start, start + 600, null, null, line, stops)
    }

    private fun route(mode: TransitMode, after: TransitMode? = null): Journey {
        val legs = mutableListOf(leg("a", mode, time, "Jardin", "Marché"))
        if (after != null) {
            legs += Leg("marche", Leg.Kind.transfer, time + 600, time + 720, null, null)
            legs += leg("b", after, time + 720, "Marché", "Prairie")
        }
        return Journey("exemple", time, legs.last().arrival, legs.size - 1, 0.0, null, null, legs)
    }

    private fun match(route: Journey, at: Date, kind: NavigoSignals.Kind = NavigoSignals.Kind.unknown,
                      value: NavigoValidation = NavigoValidation(at), speed: Double? = null) =
        NavigoPassage.match(value, route, TripTracker.progress(route, at), at, speed, RidePasses(), kind)

    @Test fun onlyExplicitTransportSuccess() {
        assertEquals(NavigoSignals.Kind.surface, NavigoSignals.detect(source, "Validation réussie", "Bus", 1.0))
        assertEquals(NavigoSignals.Kind.gate, NavigoSignals.detect(source, "Votre titre a été validé", "Métro", 1.0))
        assertEquals(NavigoSignals.Kind.exit, NavigoSignals.detect(source, "Passe validé", "Sortie", 1.0))
        assertEquals(NavigoSignals.Kind.unknown, NavigoSignals.detect(wallet, "Navigo", "Validation effectuée", 0.0))
        assertNull(NavigoSignals.detect(wallet, "Carte", "Validation effectuée", 0.0))
        assertNull(NavigoSignals.detect("app.inconnue", "Passe validé", "Bus", 1.0))
    }

    @Test fun ignoreOffersUpdatesFailuresAndOldEvents() {
        for (invalid in listOf("Rechargement du passe validé", "Titre valide", "Achat de titre validé",
            "Dernière validation réussie", "Validation refusée", "Validation réussie ?", "Titre non validé",
            "Pensez à valider votre titre", "Paiement de votre titre validé", "Validation réussie mais annulée")) {
            assertNull(NavigoSignals.detect(source, "Navigo", invalid, 1.0), invalid)
        }
        assertNull(NavigoSignals.detect(source, "Passe validé", "", 120.0))
        assertNull(NavigoSignals.detect(source, "Passe validé", "", -10.0))
    }

    @Test fun passOnBusIsBoardingEvenIfBusIsLate() {
        val bus = route(TransitMode.bus)
        val result = assertNotNull(match(bus, time + 85, NavigoSignals.Kind.surface))
        assertEquals(NavigoPassage.Action.boardBus, result.action)
        assertNull(result.leave)
        assertTrue(result.enrich(NavigoValidation(time)).looksLikeBus)
        assertEquals("Jardin", result.stop?.name)
    }

    @Test fun tramAndGateAreNotProofTheVehicleHasLeft() {
        for (mode in listOf(TransitMode.tram, TransitMode.rer, TransitMode.metro, TransitMode.train)) {
            assertEquals(NavigoPassage.Action.platform, match(route(mode), time - 30)?.action)
        }
        assertNull(match(route(TransitMode.bus), time - 60, NavigoSignals.Kind.gate))
        assertNull(match(route(TransitMode.metro), time - 60, NavigoSignals.Kind.surface))
    }

    @Test fun interchangeWhileStillRidingKeepsTheNextPlatform() {
        val route = route(TransitMode.metro, TransitMode.rer)
        val next = assertNotNull(Connection.next(route, TripTracker.progress(route, time + 350)))
        assertEquals("a", next.previous?.id)
        assertEquals("marche", next.walk?.id)
        assertEquals("b", next.target.id)
        val through = assertNotNull(match(route, time + 565))
        assertEquals("b", through.leg.id)
        assertEquals(NavigoPassage.Action.platform, through.action)
        assertNull(Connection.next(route, TripTracker.progress(route, time + 930)))
    }

    @Test fun busValidationNeverFillsARailEntryInHistory() {
        val surface = NavigoValidation(time, merchant = "Bus / tram")
        assertTrue(RidePasses().completed(listOf(surface), route(TransitMode.metro), time + 60).isEmpty)
        assertEquals(time, RidePasses().completed(listOf(surface), route(TransitMode.bus), time + 60).entries["a"])
    }

    @Test fun exitFromTrainIsNotBoardingTheNextBus() {
        val route = route(TransitMode.rer, TransitMode.bus)
        val exit = assertNotNull(match(route, time + 615))
        assertEquals(NavigoPassage.Action.exit, exit.action)
        assertTrue(exit.enrich(NavigoValidation(time)).isExit == true)
        val bus = assertNotNull(match(route, time + 675, NavigoSignals.Kind.surface))
        assertEquals(NavigoPassage.Action.boardBus, bus.action)
        assertEquals("b", bus.leg.id)
        assertNull(match(route(TransitMode.bus), time + 570, NavigoSignals.Kind.exit))
    }

    @Test fun noTransferWhileBusIsMoving() {
        val route = route(TransitMode.bus, TransitMode.bus)
        val entry = NavigoValidation(time + 565, Coordinate(0.0, 0.0), accuracy = 12.0, merchant = "Bus")
        val match = assertNotNull(match(route, entry.date, value = entry, speed = 8.0))
        assertEquals("a", match.leg.id)
        assertNull(match.leave)
    }

    @Test fun staleOrUnrelatedEventsDoNotRecalibrate() {
        val route = route(TransitMode.train)
        assertNull(match(route, time - 60, value = NavigoValidation(time - 420)))
        assertNull(match(route, time - 60, value = NavigoValidation(time - 60, station = "Ailleurs")))
        assertNull(match(route, time + 650))
    }

    @Test fun deduplicationAndPrivacy() {
        val local = NavigoValidation(time, Coordinate(0.0, 0.0), accuracy = 3.0)
        val other = NavigoValidation(time + 3, station = "Jardin")
        val combined = NavigoSignals.distinct(listOf(other, local)).single()
        assertEquals(local.date, combined.date)
        assertEquals(other.station, combined.station)
        assertTrue(NavigoSignals.duplicate(listOf(local), other.date))
        assertFalse(NavigoSignals.duplicate(listOf(local), time + 6))
        val received = AccountWire.validation(AccountWire.validation(combined))
        assertNull(received.coordinate)
        assertNull(received.accuracy)
        assertEquals("Jardin", received.station)
        assertEquals(local.coordinate, combined.coordinate)
    }
}
