package app.omniroute.santiago.i18n

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DeviceLanguageSuggestionTest {
    private val catalog =
        linkedMapOf(
            "en" to "English",
            "de" to "German",
            "fr" to "French",
            "it" to "Italian",
            "es" to "Spanish",
            "iw" to "Hebrew",
            "zh-CN" to "Chinese (Simplified)",
        )

    @Test
    fun swissAndRegionalTagsMapToBundledLanguagesWithoutConsent() {
        assertEquals(DeviceLanguageSuggestion("de", true), suggestDeviceLanguage(listOf("de-CH"), catalog))
        assertEquals(DeviceLanguageSuggestion("fr", true), suggestDeviceLanguage(listOf("fr_CH"), catalog))
        assertEquals(DeviceLanguageSuggestion("it", true), suggestDeviceLanguage(listOf("it-IT"), catalog))
        assertEquals(DeviceLanguageSuggestion("de", true), suggestDeviceLanguage(listOf("gsw-CH"), catalog))
        assertEquals(DeviceLanguageSuggestion("de", true), suggestDeviceLanguage(listOf("rm-CH", "en-US"), catalog))
        assertEquals(DeviceLanguageSuggestion("en", true), suggestDeviceLanguage(listOf("en-GB", "de-CH"), catalog))
    }

    @Test
    fun otherLanguagesAreSuggestionsThatStillNeedUserConsent() {
        assertEquals(DeviceLanguageSuggestion("es", false), suggestDeviceLanguage(listOf("es-ES", "de-CH"), catalog))
        assertEquals(DeviceLanguageSuggestion("iw", false), suggestDeviceLanguage(listOf("he-IL"), catalog))
        assertEquals(DeviceLanguageSuggestion("zh-CN", false), suggestDeviceLanguage(listOf("zh-Hans-CN"), catalog))
        // Offline-capable second choice can be preferred when the caller wants to avoid machine translation.
        assertEquals(
            DeviceLanguageSuggestion("de", true),
            suggestDeviceLanguage(listOf("es-ES", "de-CH"), catalog, preferOffline = true),
        )
        assertEquals(
            DeviceLanguageSuggestion("es", false),
            suggestDeviceLanguage(listOf("es-ES"), catalog, preferOffline = true),
        )
    }

    @Test
    fun unknownOrEmptyDeviceLanguagesGiveNoSuggestion() {
        assertNull(suggestDeviceLanguage(emptyList(), catalog))
        assertNull(suggestDeviceLanguage(listOf("xx-YY", ""), catalog))
        assertNull(suggestDeviceLanguage(listOf("de-CH"), mapOf("en" to "English")))
    }
}
