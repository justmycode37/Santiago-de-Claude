package app.omniroute.santiago.widget

import app.omniroute.santiago.widget.WidgetText.Phase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetTextTest {
    @Test
    fun resolvesTheAppLanguageToABundledOneOrEnglish() {
        assertEquals("de", WidgetText.resolve("de"))
        assertEquals("de", WidgetText.resolve("de-CH"))
        assertEquals("de", WidgetText.resolve(" DE_ch "))
        assertEquals("de", WidgetText.resolve("gsw"))
        assertEquals("fr", WidgetText.resolve("fr"))
        assertEquals("it", WidgetText.resolve("\"it\""))
        // not bundled, unreadable, missing: English, never a request to anyone
        for (other in listOf("en", "es", "zh-CN", "ar", "", "x", "d", "de-" + "x".repeat(20), null)) {
            assertEquals("en for $other", "en", WidgetText.resolve(other))
        }
    }

    @Test
    fun englishIsWordForWordWhatTheWidgetAlwaysSaid() {
        val t = WidgetText.of("en")
        assertEquals("Updating…", t.updating())
        assertEquals("Loading departures…", t.loading())
        assertEquals("Open a stop’s departures in Santiago first: this then shows them.", t.noStop())
        assertEquals("No departures in the next hours.", t.noDepartures())
        assertEquals("Departures could not be loaded.", t.couldNotLoad())
        assertEquals("At 05:02", t.at("05:02"))
        assertEquals("No connection", t.status(Phase.FAILED, ""))
        assertEquals("No connection · as at 05:02", t.status(Phase.FAILED, "05:02"))
        assertEquals("Not known to the engine", t.status(Phase.REFUSED, ""))
        assertEquals("Santiago’s engine has no departures for this stop.", t.empty(Phase.REFUSED))
        assertEquals("Cancelled", t.cancelledNote())
        assertEquals("+5′", t.lateNote(5))
        assertEquals("Ask for the departures again", t.refresh())
        assertEquals("Departures", t.departures())
        assertEquals(
            "05:02, S7 to Thun, 5 min late, 12 not 11",
            t.spoken("05:02", "S7", "Thun", false, 5, "12", "11", true),
        )
        assertEquals("05:02, S7 to Thun, cancelled, 12", t.spoken("05:02", "S7", "Thun", true, 0, "12", "", false))
        assertEquals("05:02, 63 to Bern", t.spoken("05:02", "63", "Bern", false, 0, "", "", false))
    }

    @Test
    fun everyLanguageSaysEverythingAndKeepsTheEnginesWordsAsTheyAre() {
        for (lang in listOf("de", "fr", "it")) {
            val t = WidgetText.of(lang)
            val en = WidgetText.of("en")
            assertEquals(lang, t.language)
            val all =
                listOf(
                    t.updating(),
                    t.loading(),
                    t.noStop(),
                    t.noDepartures(),
                    t.couldNotLoad(),
                    t.refresh(),
                    t.departures(),
                    t.cancelledNote(),
                    t.at("05:02"),
                    t.status(Phase.FAILED, ""),
                    t.status(Phase.FAILED, "05:02"),
                    t.status(Phase.REFUSED, ""),
                    t.empty(Phase.REFUSED),
                    t.refreshWithTime("05:02"),
                )
            val english =
                listOf(
                    en.updating(),
                    en.loading(),
                    en.noStop(),
                    en.noDepartures(),
                    en.couldNotLoad(),
                    en.refresh(),
                    en.departures(),
                    en.cancelledNote(),
                    en.at("05:02"),
                    en.status(Phase.FAILED, ""),
                    en.status(Phase.FAILED, "05:02"),
                    en.status(Phase.REFUSED, ""),
                    en.empty(Phase.REFUSED),
                    en.refreshWithTime("05:02"),
                )
            for ((i, word) in all.withIndex()) {
                assertTrue("$lang #$i is empty", word.isNotBlank())
                assertFalse("$lang #$i still English: $word", word == english[i])
                assertFalse("$lang #$i has a placeholder: $word", word.contains("{") || word.contains("%s"))
            }
            // the times and names go in as they came
            assertTrue(t.at("05:02").endsWith("05:02"))
            assertTrue(t.status(Phase.FAILED, "05:02").endsWith("05:02"))
            val said = t.spoken("05:02", "S 7", "Zürich HB {1} %s", false, 3, "Gleis 12 A–C", "Gleis 11", true)
            assertTrue(said, said.startsWith("05:02, S 7 "))
            assertTrue(said, said.contains("Zürich HB {1} %s"))
            assertTrue(said, said.contains("3"))
            assertTrue(said, said.contains(", Gleis 12 A–C ") && said.endsWith(" Gleis 11"))
            assertEquals("+3′", t.lateNote(3))
        }
    }

    @Test
    fun germanReadsWell() {
        val t = WidgetText.of("de")
        assertEquals("Stand 05:02", t.at("05:02"))
        assertEquals("Keine Verbindung · Stand 05:02", t.status(Phase.FAILED, "05:02"))
        assertEquals("Fällt aus", t.cancelledNote())
        assertEquals(
            "05:02, S7 nach Thun, 1 Minute Verspätung, 12 statt 11",
            t.spoken("05:02", "S7", "Thun", false, 1, "12", "11", true),
        )
        assertEquals(
            "05:02, S7 nach Thun, 7 Minuten Verspätung",
            t.spoken("05:02", "S7", "Thun", false, 7, "", "", false),
        )
        assertEquals("05:02, IC 8 nach Chur, fällt aus", t.spoken("05:02", "IC 8", "Chur", true, 0, "", "", false))
    }

    @Test
    fun frenchAndItalianReadWell() {
        val fr = WidgetText.of("fr")
        assertEquals(
            "05:02, S7 vers Thoune, 4 minutes de retard, 12 au lieu de 11",
            fr.spoken("05:02", "S7", "Thoune", false, 4, "12", "11", true),
        )
        assertEquals("Supprimé", fr.cancelledNote())
        val ita = WidgetText.of("it")
        assertEquals(
            "05:02, S7 per Thun, 4 minuti di ritardo, 12 anziché 11",
            ita.spoken("05:02", "S7", "Thun", false, 4, "12", "11", true),
        )
        assertEquals("Soppresso", ita.cancelledNote())
    }

    @Test
    fun phaseComesFromTheKindOrFromWhatAnOlderAppKept() {
        assertEquals(Phase.REFUSED, Phase.of("refused", null, 0, 0))
        assertEquals(Phase.FAILED, Phase.of("fail", "At 05:02", 5, 0))
        assertEquals(Phase.OK, Phase.of("ok", "No connection", 5, 3))
        // an older app kept the words only
        assertEquals(Phase.REFUSED, Phase.of(null, "Not known to the engine", 0, 1))
        assertEquals(Phase.FAILED, Phase.of(null, "No connection", 100, 2))
        assertEquals(Phase.OK, Phase.of(null, "At 05:02", 100, 0))
        assertEquals(Phase.LOADING, Phase.of(null, null, 0, 0))
        assertEquals(Phase.LOADING, Phase.of("nonsense", null, 0, 0))
    }

    @Test
    fun shortcutLabelsFollowTheAppLanguage() {
        assertEquals("Departures", ShortcutText.departures("en").short)
        assertEquals("Abfahrten", ShortcutText.departures("de-CH").short)
        assertEquals("Départs", ShortcutText.departures("fr").short)
        assertEquals("Partenze", ShortcutText.departures("it").short)
        assertEquals("Home", ShortcutText.home("es").short)
        for (lang in listOf("en", "de", "fr", "it")) {
            for (l in listOf(ShortcutText.home(lang), ShortcutText.work(lang), ShortcutText.departures(lang))) {
                assertTrue("${l.short} is too long for a launcher", l.short.length <= 10)
                assertTrue(l.long.length <= 30)
            }
        }
    }
}
