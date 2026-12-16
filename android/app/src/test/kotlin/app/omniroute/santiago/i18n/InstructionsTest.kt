package app.omniroute.santiago.i18n

import org.junit.Assert.*
import org.junit.Test

class InstructionsTest {
    @Test fun outdoorsAndIndoorsUseTheSameOfflinePath() {
        assertEquals("Partez en direction du sud", instructionTranslation("Head south", "fr"))
        val lane = "Theatergässchen"
        assertTrue(instructionTranslation("Walk 45 m along $lane", "fr-CH")!!.contains(lane))
        assertEquals("Weg im Bahnhof: Die Gehzeit gilt von der Treppe bei Sektor B.",
            instructionTranslation("Station route: Walking time is measured from the stairs at sector B.", "de"))
        assertEquals("A piedi fino a Genève, Cornavin", instructionTranslation("Walk to Genève, Cornavin", "it"))
    }

    @Test fun unsupportedInstructionsKeepTheSource() {
        assertNull(instructionTranslation("Head south", "es"))
        assertNull(instructionTranslation("Station route: Bahnhofstrasse", "de"))
        assertNull(instructionTranslation("Station route: ", "fr"))
        assertNull(instructionTranslation("Station route: " + "A".repeat(3000), "de"))
    }
}
