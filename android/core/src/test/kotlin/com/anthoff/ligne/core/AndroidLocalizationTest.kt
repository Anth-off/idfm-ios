package com.anthoff.ligne.core

import java.io.File
import kotlin.test.*

class AndroidLocalizationTest {
    @Test fun androidSpecificLabelsAreConsistent() {
        val variables = Regex("%@")
        val tables = listOf("en", "es", "de", "it").map { language ->
            val file = File("../app/src/main/assets/lproj/$language/Android.strings")
            val values = L10n.parseStrings(file.readText())
            assertEquals(file.readLines().count { it.isNotBlank() }, values.size)
            assertFalse(values["Bienvenue dans Mon Réseau IDF"].isNullOrBlank())
            for ((key, text) in values) {
                assertTrue(text.isNotBlank(), key)
                assertEquals(variables.findAll(key).count(), variables.findAll(text).count(), key)
            }
            values.keys
        }
        for (keys in tables.drop(1)) assertEquals(tables.first(), keys)
    }
}
