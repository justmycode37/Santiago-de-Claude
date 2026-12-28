package app.omniroute.santiago.i18n

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TranslateRulesAndLanguagesTest {

    @Test
    fun masksStandaloneNumbersWithoutTouchingLineCodesOrdinalsOrPlaceholders() {
        val m1 = TranslateRules.maskNumbers("in 4 min")
        assertEquals("in {1} min", m1.masked)
        assertEquals(listOf("4"), m1.numbers)
        assertEquals("dans 4 min", TranslateRules.unmaskNumbers("dans {1} min", m1.numbers))

        val m2 = TranslateRules.maskNumbers("Reminder set for 14:35")
        assertEquals("Reminder set for {1}", m2.masked)
        assertEquals(listOf("14:35"), m2.numbers)

        // Line codes, ordinals, 3D, and existing {1} templates stay untouched.
        assertEquals("S1", TranslateRules.maskNumbers("S1").masked)
        assertEquals("1st", TranslateRules.maskNumbers("1st").masked)
        assertEquals("2nd class", TranslateRules.maskNumbers("2nd class").masked)
        assertEquals("3D stations", TranslateRules.maskNumbers("3D stations").masked)
        assertEquals("{1} escalators", TranslateRules.maskNumbers("{1} escalators").masked)
        assertTrue(TranslateRules.maskNumbers("{1} escalators").numbers.isEmpty())
    }

    @Test
    fun unmaskRejectsMissingOrDuplicatedPlaceholders() {
        assertNull(TranslateRules.unmaskNumbers("Recordatorio configurado", listOf("14:35")))
        assertNull(TranslateRules.unmaskNumbers("{1} y {1}", listOf("14:35")))
        assertNull(TranslateRules.unmaskNumbers("en {1} h", listOf("1", "05")))
        assertEquals("en 1 h 05 min", TranslateRules.unmaskNumbers("en {1} h {2} min", listOf("1", "05")))
    }

    @Test
    fun skipsUnitsAndShortTransitCodes() {
        val unitsAndCodes = listOf("620 m", "1 h 04 min", "CHF 16", "4.7 km/h", "S26", "IC 8", "WC", "A")
        for (sample in unitsAndCodes) {
            val masked = TranslateRules.maskNumbers(sample).masked
            assertTrue("Expected units/code skip for: $sample ($masked)", TranslateRules.isUnitsOrCodeOnly(masked))
        }
        assertFalse(TranslateRules.isUnitsOrCodeOnly("Try again"))
        assertFalse(TranslateRules.isUnitsOrCodeOnly("{1} escalators"))
    }

    @Test
    fun appliesSwissTransportTerminologyFixesAndDecodesEntities() {
        assertEquals(
            "Gleis & Kante · Billett · Billette · Fussweg · Velo · Velos · Strasse",
            TranslateRules.cleanMachineTranslation(
                "de",
                "Bahnsteig &amp; Bucht · Fahrkarte · Fahrkarten · Wanderung · Fahrrad · Fahrräder · Straße",
            ),
        )
        assertEquals(
            "Voie & Quai · voie & quai · 'test'",
            TranslateRules.cleanMachineTranslation(
                "fr",
                "Plate-forme &amp; Baie · plate-forme &amp; baie · &#39;test&#39;",
            ),
        )
        assertEquals(
            "Binario & Corsia · binario & corsia",
            TranslateRules.cleanMachineTranslation("it", "Piattaforma &amp; Baia · piattaforma &amp; baia"),
        )
    }

    @Test
    fun resolvesExactTemplatesAndMaskedNumbersOnlyFromAllowlist() {
        val allowlist = setOf("Saved", "{1} escalators", "in {1} min", "Reminder set for {1}", "CHF {1}")
        assertEquals("Saved", TranslateRules.allowlistedQueryKey("  Saved ", allowlist))
        assertEquals("{1} escalators", TranslateRules.allowlistedQueryKey("{1} escalators", allowlist))
        assertEquals("in {1} min", TranslateRules.allowlistedQueryKey("in 12 min", allowlist))
        assertEquals("Reminder set for {1}", TranslateRules.allowlistedQueryKey("Reminder set for 08:15", allowlist))

        // "CHF {1}" is purely currency unit + number, so it must not be sent to machine translation.
        assertNull(TranslateRules.allowlistedQueryKey("CHF 16", allowlist))

        // Private, stop, and non-allowlisted strings never resolve to a query key.
        assertNull(TranslateRules.allowlistedQueryKey("Zürich HB", allowlist))
        assertNull(TranslateRules.allowlistedQueryKey("Bahnhofstrasse 42", allowlist))
        assertNull(TranslateRules.allowlistedQueryKey("Walk to Bern", allowlist))
    }

    @Test
    fun resolvesLanguageTagsAliasesSelfNamesAndSuggestions() {
        val catalog =
            parseLanguagesJson(
                """
                {
                  "en": "English",
                  "de": "German",
                  "fr": "French",
                  "it": "Italian",
                  "es": "Spanish",
                  "iw": "Hebrew",
                  "no": "Norwegian",
                  "tl": "Filipino",
                  "zh-CN": "Chinese (Simplified)",
                  "zh-TW": "Chinese (Traditional)",
                  "ar": "Arabic"
                }
                """
                    .trimIndent(),
            )
        val supported = catalog.keys

        assertEquals("de", resolveLanguageCode("de-CH", supported))
        assertEquals("zh-TW", resolveLanguageCode("zh-Hant-TW", supported))
        assertEquals("zh-TW", resolveLanguageCode("zh-HK", supported))
        assertEquals("zh-CN", resolveLanguageCode("zh-Hans-CN", supported))
        assertEquals("iw", resolveLanguageCode("he-IL", supported))
        assertEquals("no", resolveLanguageCode("nb-NO", supported))
        assertEquals("tl", resolveLanguageCode("fil-PH", supported))
        assertNull(resolveLanguageCode("xx-YY", supported))

        assertEquals("he", languageTagOf("iw"))
        assertEquals("zh-Hans", languageTagOf("zh-CN"))
        assertTrue(isRtlLanguage("ar"))
        assertTrue(isRtlLanguage("iw"))
        assertFalse(isRtlLanguage("de"))

        assertEquals("de", pickServiceLanguage("de", listOf("de", "fr", "it", "en")))
        assertEquals("zh", pickServiceLanguage("zh-TW", listOf("en", "zh")))
        assertEquals("en", pickServiceLanguage("es", listOf("de", "fr", "it", "en")))

        val suggestions =
            suggestedLanguageCodes(catalog, currentLanguage = "es", deviceLanguageTags = listOf("he-IL", "de-CH"))
        assertEquals(listOf("en", "iw", "de", "es", "fr", "it"), suggestions)

        val entries = buildLanguageEntries(catalog, appLanguage = "en")
        val german = entries.first { it.code == "de" }
        assertEquals("German", german.localizedName)
        assertTrue(german.selfName.isNotBlank())
        assertTrue(german.searchKey.contains(foldLanguageSearch("Deutsch")) || german.searchKey.contains("german"))
    }
}
