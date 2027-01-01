package com.anthoff.ligne.core

import kotlinx.serialization.json.Json
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import kotlin.test.*

class AndroidUpdateTest {
    private val sample = ByteArray(150_000) { (it % 59).toByte() }
    private val hash = MessageDigest.getInstance("SHA-256").digest(sample).joinToString("") { "%02x".format(it) }
    private val update = AndroidUpdate("exemple.transport", 8, "2.0.0", sample.size.toLong(), hash)

    private fun read(value: AndroidUpdate) = AndroidUpdate.parse(
        Json.encodeToString(AndroidUpdate.serializer(), value), update.packageName
    )

    @Test fun onlyOurPackageAndBoundedMetadata() {
        assertEquals(update, read(update))
        for (invalid in listOf(
            update.copy(packageName = "exemple.autre"), update.copy(versionCode = -1),
            update.copy(versionName = "2.0.0/../"), update.copy(sha256 = "x".repeat(64)),
            update.copy(size = 0), update.copy(size = AndroidUpdate.MAX_SIZE + 1),
        )) assertFailsWith<IllegalArgumentException> { read(invalid) }
        assertFailsWith<IllegalArgumentException> { AndroidUpdate.parse(" ".repeat(2049), update.packageName) }
    }

    @Test fun rejectsDowngradeReplacementAndMissingSignature() {
        val known = setOf("certificat")
        fun valid(installed: Int = 7, name: String? = update.packageName, version: Long = 8,
                  label: String? = update.versionName, signatures: Set<String> = known) =
            update.accepts(installed, name, version, label, known, signatures)
        assertTrue(valid())
        assertFalse(valid(installed = 8))
        assertFalse(valid(installed = 9))
        assertFalse(valid(name = "exemple.autre"))
        assertFalse(valid(version = 15))
        assertFalse(valid(label = "2.0.3"))
        assertFalse(valid(signatures = emptySet()))
        assertFalse(valid(signatures = setOf("inconnu")))
        assertFalse(valid(signatures = known + "inconnu"))
    }

    @Test fun requiresCompleteUnalteredBytes() {
        val output = ByteArrayOutputStream()
        val progress = mutableListOf<Int>()
        update.copyVerified(sample.inputStream(), output) { progress.add(it) }
        assertContentEquals(sample, output.toByteArray())
        assertEquals(100, progress.last())
        for (bad in listOf(sample.copyOf(20), sample + 0.toByte(), sample.copyOf().apply { this[100] = 77 })) {
            val partial = ByteArrayOutputStream()
            assertFailsWith<IllegalArgumentException> { update.copyVerified(bad.inputStream(), partial) }
            assertTrue(partial.size() <= sample.size)
        }
    }

    @Test fun backgroundRulesProtectActiveOrRecoverableTrips() {
        fun can(auto: Boolean = true, granted: Boolean = true, wifi: Boolean = true, visible: Boolean = false,
                ride: Boolean = false, saved: Boolean = false, pending: Boolean = false) =
            UpdatePolicy.automaticInstall(auto, granted, wifi, visible, ride, saved, pending)
        assertTrue(can())
        assertFalse(can(auto = false))
        assertFalse(can(granted = false))
        assertFalse(can(wifi = false))
        assertFalse(can(visible = true))
        assertFalse(can(ride = true))
        assertFalse(can(saved = true))
        assertFalse(can(pending = true))
        assertFalse(UpdatePolicy.checkDue(3_600_000, 1_000))
        assertTrue(UpdatePolicy.checkDue(3_601_000, 1_000))
        assertTrue(UpdatePolicy.checkDue(100, 1_000))
    }
}
