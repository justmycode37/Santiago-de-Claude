package app.omniroute.santiago.ui

import app.omniroute.santiago.i18n.NativeOfflineDictionary
import app.omniroute.santiago.i18n.TranslateRules
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrivacyNoticeTest {
    @Test
    fun listsAndroidRuntimeHostsOnlyAndCoversAllFourLanguages() {
        val domains = PrivacyNotice.others.flatMap { it.domains }.toSet()
        assertTrue("vectortiles.geo.admin.ch" in domains)
        assertTrue("tiles.mapterhorn.com" in domains)
        assertTrue("transport.opendata.ch" in domains)
        assertTrue("translate.googleapis.com" in domains)
        assertTrue("liftradar.eu" in domains)
        assertTrue("maps.app.goo.gl" in domains)
        // Android packages offline explore/stop photos and camera models in the APK.
        assertFalse("photon.komoot.io" in domains)
        assertFalse("commons.wikimedia.org" in domains)

        assertTrue(PrivacyNotice.serverHost.isNotBlank())
        assertFalse(PrivacyNotice.serverHost.startsWith("https://"))

        for (host in PrivacyNotice.others) {
            assertTrue(
                "missing description translation for ${host.name}",
                host.description in NativeOfflineDictionary.keys,
            )
            if (host.translateName) {
                assertTrue("missing name translation for ${host.name}", host.name in NativeOfflineDictionary.keys)
            }
        }
        val rows = NativeOfflineDictionary.rows
        for (row in rows) {
            assertFalse("Swiss German must use ss: ${row.de}", 'ß' in row.de)
        }
    }

    @Test
    fun theAreaRoundYouReadsAsInEachLanguage() {
        val swisstopo = PrivacyNotice.others.single { it.km != null }
        val row = NativeOfflineDictionary.rows.single { it.english == swisstopo.description }
        for ((language, area) in
            mapOf(
                "en" to "up to about 2.5 km around you",
                "de" to "bis etwa 2,5 km um Sie herum",
                "fr" to "jusqu’à environ 2,5 km autour de vous",
                "it" to "fino a circa 2,5 km intorno a te",
            )) {
            val text = if (language == "en") row.english else row.forLanguage(language)!!
            val read = TranslateRules.formatTemplate(text, { it }, kilometres(swisstopo.km!!, language))
            assertTrue("$language: $read", area in read && '{' !in read)
        }
    }
}
