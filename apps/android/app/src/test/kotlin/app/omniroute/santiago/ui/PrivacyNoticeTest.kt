package app.omniroute.santiago.ui

import app.omniroute.santiago.i18n.NativeOfflineDictionary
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
}
