package app.omniroute.santiago.widget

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
    fun englishSnapshotAndSpokenRows() {
        val t = WidgetText.of("en")
        assertEquals("Open a stop’s departures in Santiago first: this then shows them.", t.noStop())
        assertEquals("At 05:02", t.at("05:02"))
        assertEquals("Cancelled", t.cancelledNote())
        assertEquals("+5′", t.lateNote(5))
        assertEquals("−2′", t.lateNote(-2))
        assertEquals("Tap for current departures", t.openBoard())
        assertEquals("Departures", t.departures())
        assertEquals(
            "05:02, S7 to Thun, 5 min late, 12 not 11",
            t.spoken("05:02", "S7", "Thun", false, 5, "12", "11", true),
        )
        assertEquals(
            "05:02, S7 to Thun, 2 min early, 12",
            t.spoken("05:02", "S7", "Thun", false, -2, "12", "", false),
        )
        assertEquals("05:02, S7 to Thun, 1 min early", t.spoken("05:02", "S7", "Thun", false, -1, "", "", false))
        assertEquals("05:02, S7 to Thun, cancelled, 12", t.spoken("05:02", "S7", "Thun", true, 0, "12", "", false))
        assertEquals("05:02, 63 to Bern", t.spoken("05:02", "63", "Bern", false, 0, "", "", false))
    }

    @Test
    fun everyLanguageSaysEverythingAndKeepsTheEnginesWordsAsTheyAre() {
        for (lang in listOf("de", "fr", "it")) {
            val t = WidgetText.of(lang)
            val en = WidgetText.of("en")
            fun labels(words: WidgetText.Texts) =
                listOf(words.noStop(), words.openBoard(), words.departures(), words.cancelledNote(), words.at("05:02"))
            val all = labels(t)
            val english = labels(en)
            for ((i, word) in all.withIndex()) {
                assertTrue("$lang #$i is empty", word.isNotBlank())
                assertFalse("$lang #$i still English: $word", word == english[i])
                assertFalse("$lang #$i has a placeholder: $word", word.contains("{") || word.contains("%s"))
            }
            // the times and names go in as they came
            assertTrue(t.at("05:02").endsWith("05:02"))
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
