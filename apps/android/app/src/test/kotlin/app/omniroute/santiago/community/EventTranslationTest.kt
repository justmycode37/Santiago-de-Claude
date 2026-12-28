package app.omniroute.santiago.community

import app.omniroute.santiago.i18n.TranslateRules
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The event screens pass an event's static English through `tr`: the bundled dictionaries (shared/i18n/{de,fr,it}.json)
 * must carry it, numbers filled back in, and names must stay as they are.
 */
class EventTranslationTest {
    private fun dictionary(lang: String): Map<String, String>? {
        val file = repoRoot()?.let { File(it, "shared/i18n/$lang.json") }?.takeIf { it.isFile } ?: return null
        val o = JSONObject(file.readText(Charsets.UTF_8))
        return o.keys().asSequence().associateWith { o.optString(it) }
    }

    private val speakOut =
        listOf(
            "Free dinner at Speak-Out",
            "Weekdays from 20:00",
            "Free meal",
            "Drop in",
            "A warm meal is served from 20:00. Check the visitor page for seasonal Wednesday closures.",
            "Open to everyone",
        )

    @Test
    fun `the Speak-Out dinner reads in French with its times kept`() {
        val fr = dictionary("fr") ?: return
        assertEquals("Repas gratuit chez Speak-Out", TranslateRules.resolveTranslation("Free dinner at Speak-Out", fr))
        assertEquals("En semaine dès 20:00", TranslateRules.resolveTranslation("Weekdays from 20:00", fr))
        assertEquals("Repas gratuit", TranslateRules.resolveTranslation("Free meal", fr))
        val about = TranslateRules.resolveTranslation(speakOut[4], fr)
        assertNotNull(about)
        assertTrue(about, about!!.contains("20:00"))
    }

    @Test
    fun `every Speak-Out field is in German, French and Italian`() {
        for (lang in listOf("de", "fr", "it")) {
            val dict = dictionary(lang) ?: return
            val missing = speakOut.filter { TranslateRules.resolveTranslation(it, dict) == null }
            assertEquals("$lang lacks", emptyList<String>(), missing)
        }
    }

    @Test
    fun translatedTextMatchesAlongsideTheOriginalAndThePinKeepsItsOfficialAddress() {
        val e =
            parseEvents(
                    eventsFile(
                        eventJson("meal", "food", speakOut[0]) {
                            put("when", speakOut[1])
                            put("venue", "Gassenküche Speak-Out, Häringstrasse 3")
                        },
                    ),
                )
                .single()
        val words = mapOf(e.title to "Repas gratuit chez Speak-Out", "Weekdays from {1}" to "En semaine dès {1}")
        val events = listOf(e)
        val index = EventRules.translatedIndex(events, words)
        assertEquals(events, EventRules.search(events, "repas Zurich", index))
        assertEquals(events, EventRules.search(events, "dinner Häringstrasse", index))
        assertTrue(EventRules.search(events, "repas Bern", index).isEmpty())
        val pin = Pins.events(events, 47.37, 8.54, null, words = words).single()
        assertEquals("Repas gratuit chez Speak-Out", pin.name)
        assertEquals("En semaine dès 20:00 · " + e.venue, pin.detail)
        assertEquals(eventPlace(e).id, pin.id)
    }

    @Test
    fun `a venue stays as it is`() {
        val fr = dictionary("fr") ?: return
        assertNull(TranslateRules.resolveTranslation("Gassenküche Speak-Out, Häringstrasse 3", fr))
    }
}
