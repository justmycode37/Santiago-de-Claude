package app.omniroute.santiago

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.SwissFormat
import kante.v1.Mode
import kante.v1.QuayNoun
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FormatTest {
    @Test
    fun formatsSwissTimeAcrossWinterCetAndSummerCest() {
        // 2025-01-15 12:00:00 UTC = 13:00 CET (UTC+1)
        assertEquals("13:00", SwissFormat.formatTime(1736942400L))
        // 2025-07-15 12:00:00 UTC = 14:00 CEST (UTC+2)
        assertEquals("14:00", SwissFormat.formatTime(1752580800L))
        assertEquals("--:--", SwissFormat.formatTime(0L))
    }

    @Test
    fun formatsDurationDistanceDelayAndCountdown() {
        assertEquals("0 min", SwissFormat.formatDuration(0))
        assertEquals("45 s", SwissFormat.formatDuration(45))
        assertEquals("12 min", SwissFormat.formatDuration(720))
        assertEquals("1 h", SwissFormat.formatDuration(3600))
        assertEquals("1 h 25 min", SwissFormat.formatDuration(5100))

        assertEquals("80 m", SwissFormat.formatDistance(80))
        assertEquals("1.4 km", SwissFormat.formatDistance(1420))

        assertEquals(3, SwissFormat.delayMinutes(1000L + 180L, 1000L))
        assertEquals(-2, SwissFormat.delayMinutes(1000L - 120L, 1000L))
        assertEquals("+3′", SwissFormat.formatDelay(3))
        assertEquals("-1′", SwissFormat.formatDelay(-1))
        assertEquals("0′", SwissFormat.formatDelay(0))

        assertEquals("Now", SwissFormat.formatCountdown(1000L, 1000L))
        assertEquals("7′", SwissFormat.formatCountdown(1000L + 420L, 1000L))
    }

    @Test
    fun formatsPlatformWithSectorsAndChangeDetection() {
        val track = TestFixtures.quay(label = "7", sectors = "A-D", noun = QuayNoun.QUAY_NOUN_TRACK)
        val unchanged = SwissFormat.formatPlatform(track, plannedLabel = "7")
        assertNotNull(unchanged)
        assertEquals("Pl. 7 A-D", unchanged!!.text)
        assertFalse(unchanged.changed)

        val changed = SwissFormat.formatPlatform(track, plannedLabel = "5")
        assertNotNull(changed)
        assertTrue(changed!!.changed)
        assertEquals("5", changed.plannedText)

        val pier = TestFixtures.quay(label = "2", sectors = "", noun = QuayNoun.QUAY_NOUN_PIER)
        assertEquals("Pier 2", SwissFormat.formatPlatform(pier)?.text)

        val empty = TestFixtures.quay(label = "", sectors = "")
        assertNull(SwissFormat.formatPlatform(empty))
    }

    @Test
    fun decodesAndEncodesPolylineAtPrecision7AndPrecision5() {
        val points =
            listOf(
                LatLon(46.9488123, 7.4391234),
                LatLon(47.3519456, 7.9077567),
                LatLon(47.3778901, 8.5401892),
            )

        val enc7 = SwissFormat.encodePolyline(points, precision = 7)
        val dec7 = SwissFormat.decodePolyline(enc7, precision = 7)
        assertEquals(points.size, dec7.size)
        for (i in points.indices) {
            assertEquals(points[i].lat, dec7[i].lat, 1e-6)
            assertEquals(points[i].lon, dec7[i].lon, 1e-6)
        }

        val enc5 = SwissFormat.encodePolyline(points, precision = 5)
        val dec5 = SwissFormat.decodePolyline(enc5, precision = 5)
        assertEquals(points.size, dec5.size)
        for (i in points.indices) {
            assertEquals(points[i].lat, dec5[i].lat, 1e-4)
            assertEquals(points[i].lon, dec5[i].lon, 1e-4)
        }

        // Standard Google precision-5 example
        val google = SwissFormat.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision = 5)
        assertEquals(3, google.size)
        assertEquals(38.5, google[0].lat, 1e-4)
        assertEquals(-120.2, google[0].lon, 1e-4)

        assertTrue(SwissFormat.decodePolyline("", precision = 7).isEmpty())
    }

    @Test
    fun resolvesLineColorsIncludingExplicitTextWildcardAndHeadsignBranches() {
        val sampleJson =
            """
            {
              "schweizerische bundesbahnen sbb": {
                "IC8": "1A8FCE",
                "S7": "FCBF10 000000",
                "S3": "3C71B8@Olten;Basel SBB|F5821F@Luzern;Brunnen|1E90CF@Wetzikon ZH;Zürich HB"
              },
              "postauto ag": {
                "*": "FFCC00"
              }
            }
            """
                .trimIndent()
        val catalog = LineColorCatalog.fromJson(sampleJson)

        val ic8 = catalog.styleFor("Schweizerische Bundesbahnen SBB", "IC 8", Mode.MODE_RAIL)
        assertEquals(0x1A8FCE, ic8.backgroundRgb)
        assertEquals(0xFFFFFF, ic8.foregroundRgb)

        val s7 = catalog.styleFor("Schweizerische Bundesbahnen SBB", "S7", Mode.MODE_RAIL)
        assertEquals(0xFCBF10, s7.backgroundRgb)
        assertEquals(0x000000, s7.foregroundRgb)

        val s3Basel = catalog.styleFor("Schweizerische Bundesbahnen SBB", "S3", Mode.MODE_RAIL, "Basel SBB")
        assertEquals(0x3C71B8, s3Basel.backgroundRgb)

        val s3Luzern = catalog.styleFor("Schweizerische Bundesbahnen SBB", "S3", Mode.MODE_RAIL, "Luzern")
        assertEquals(0xF5821F, s3Luzern.backgroundRgb)

        val s3Zurich = catalog.styleFor("Schweizerische Bundesbahnen SBB", "S3", Mode.MODE_RAIL, "Zürich HB")
        assertEquals(0x1E90CF, s3Zurich.backgroundRgb)

        val postAuto = catalog.styleFor("PostAuto AG", "123", Mode.MODE_BUS)
        assertEquals(0xFFCC00, postAuto.backgroundRgb)
        assertEquals(0x14161A, postAuto.foregroundRgb)

        // Unknown operator falls back to mode color
        val fallback = catalog.styleFor("Unknown Operator", "99", Mode.MODE_TRAM)
        assertEquals(0x0068B3, fallback.backgroundRgb)
    }

    @Test
    fun loadsBundledLineColorsJsonAssetFromGradleTask() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val catalog = LineColorCatalog.loadFromAssets(app)
        val ic1 = catalog.styleFor("Schweizerische Bundesbahnen SBB", "IC1", Mode.MODE_RAIL)
        assertEquals(0xDD3327, ic1.backgroundRgb)

        val blsS6Bern = catalog.styleFor("BLS AG (bls)", "S6", Mode.MODE_RAIL, "Schwarzenburg")
        assertEquals(0xE64C50, blsS6Bern.backgroundRgb)

        val blsS6Luzern = catalog.styleFor("BLS AG (bls)", "S6", Mode.MODE_RAIL, "Luzern")
        assertEquals(0x0066B3, blsS6Luzern.backgroundRgb)
    }

    @Test
    fun computesReasonableSwissDistance() {
        val d = SwissFormat.distanceMeters(LatLon(46.9488, 7.4391), LatLon(47.3779, 8.5402))
        assertTrue("Bern to Zurich straight line should be ~95 km, got $d", d in 90_000.0..100_000.0)
    }
}
