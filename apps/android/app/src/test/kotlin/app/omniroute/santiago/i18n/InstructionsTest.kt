package app.omniroute.santiago.i18n

import org.junit.Assert.*
import org.junit.Test

class InstructionsTest {
    @Test
    fun outdoorsAndIndoorsUseTheSameOfflinePath() {
        assertEquals("Partez en direction du sud", instructionTranslation("Head south", "fr"))
        val lane = "Theatergässchen"
        assertTrue(instructionTranslation("Walk 45 m along $lane", "fr-CH")!!.contains(lane))
        assertEquals(
            "Weg im Bahnhof: Die Gehzeit gilt von der Treppe bei Sektor B.",
            instructionTranslation("Station route: Walking time is measured from the stairs at sector B.", "de"),
        )
        assertEquals("A piedi fino a Genève, Cornavin", instructionTranslation("Walk to Genève, Cornavin", "it"))
    }

    @Test
    fun unsupportedInstructionsKeepTheSource() {
        assertNull(instructionTranslation("Head south", "es"))
        assertNull(instructionTranslation("Station route: Bahnhofstrasse", "de"))
        assertNull(instructionTranslation("Station route: ", "fr"))
        assertNull(instructionTranslation("Station route: " + "A".repeat(3000), "de"))
    }

    @Test
    fun stationPlacesBeatTheGenericStreetNamePattern() {
        val cases =
            mapOf(
                "Bear left and walk 20 m through the main hall" to
                    listOf(
                        "Leicht links halten und 20 m durch die Haupthalle gehen",
                        "Légèrement à gauche et marcher 20 m par le hall principal",
                        "Tenere la sinistra e camminare per 20 m attraverso l'atrio principale",
                    ),
                "Walk 60 m along platform 1/2" to
                    listOf(
                        "60 m über Gleis 1/2 gehen",
                        "Marcher 60 m le long de la voie 1/2",
                        "Camminare per 60 m lungo il binario 1/2",
                    ),
                "Turn around and take the ramp down to the main underpass" to
                    listOf(
                        "Umkehren und die Rampe nach unten zur Hauptunterführung nehmen",
                        "Faire demi-tour et prendre la rampe pour descendre jusqu'au passage souterrain principal",
                        "Fare inversione e prendere la rampa per scendere fino al sottopassaggio principale",
                    ),
                "Turn right and walk 60 m through the main underpass" to
                    listOf(
                        "Rechts abbiegen und 60 m durch die Hauptunterführung gehen",
                        "Tourner à droite et marcher 60 m par le passage souterrain principal",
                        "Svoltare a destra e camminare per 60 m attraverso il sottopassaggio principale",
                    ),
                "Turn left and take the ramp up to platform 8" to
                    listOf(
                        "Links abbiegen und die Rampe nach oben zu Gleis 8 nehmen",
                        "Tourner à gauche et prendre la rampe pour monter jusqu'à la voie 8",
                        "Svoltare a sinistra e prendere la rampa per salire fino al binario 8",
                    ),
            )
        for ((en, want) in cases) {
            listOf("de", "fr", "it").forEachIndexed { i, lang ->
                val got = instructionTranslation(en, lang)
                assertEquals("$en [$lang]", want[i], got)
                assertFalse(
                    "English leaked: $got",
                    Regex("""\b(the|platform|through|along)\b""").containsMatchIn(got!!),
                )
            }
        }
    }

    @Test
    fun realStreetNamesAndProperNounsStayAsTheyAre() {
        assertEquals(
            "Tournez à droite et marchez 45 m sur Bahnhofstrasse",
            instructionTranslation("Turn right and walk 45 m along Bahnhofstrasse", "fr"),
        )
        assertEquals("45 m auf Bahnhofstrasse gehen", instructionTranslation("Walk 45 m along Bahnhofstrasse", "de"))
        assertEquals(
            "Cammina per 30 m lungo via Cantonale",
            instructionTranslation("Walk 30 m along via Cantonale", "it"),
        )
        assertEquals("Marchez 50 m par The Circle", instructionTranslation("Walk 50 m through The Circle", "fr"))
        // an unknown generic place is not half-translated: the caller falls back to tr()
        assertNull(instructionTranslation("Walk 40 m through the Sihlpost hall", "fr"))
    }
}
