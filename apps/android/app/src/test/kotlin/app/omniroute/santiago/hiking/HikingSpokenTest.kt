package app.omniroute.santiago.hiking

import app.omniroute.santiago.kante.lat
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HikingSpokenTest {

    private val national2 = RouteSign(number = 2, kind = RouteKind.NATIONAL)

    @Test
    fun rowIsOneLineWithEachPartOnce() {
        // what a TalkBack user heard: the sign, the name and the stretch, each twice
        val line = spokenLine("National route 2", "Trans Swiss Trail", "Laupen – Bern")
        assertEquals("National route 2, Trans Swiss Trail, Laupen – Bern", line)
        assertEquals(1, Regex("Trans Swiss Trail").findAll(line).count())
        assertEquals(1, Regex("Laupen – Bern").findAll(line).count())
    }

    @Test
    fun spokenLineSkipsBlanksRepeatsAndMiddleDots() {
        assertEquals("Gurten, 4.2 km", spokenLine(null, "Gurten", "", "4.2 km", "  "))
        assertEquals("Gurten, Laupen – Bern, 12.3 km", spokenLine("Gurten", "Laupen – Bern · 12.3 km"))
        // a stretch that repeats the name is not said twice, whatever its case
        assertEquals("Säntis", spokenLine("Säntis", "SÄNTIS"))
        assertEquals("", spokenLine())
    }

    @Test
    fun routeSignLabelsAreOnePhraseInGermanFrenchAndItalian() {
        assertEquals("Nationale Route 2", localizedRouteLabel(national2, "de"))
        assertEquals("Itinéraire national 2", localizedRouteLabel(national2, "fr"))
        assertEquals("Percorso nazionale 2", localizedRouteLabel(national2, "it"))
        val regional = routeSign("s:12.01")!!
        assertEquals("Regionale Route 12", localizedRouteLabel(regional, "de"))
        assertEquals("Itinéraire régional 12", localizedRouteLabel(regional, "fr"))
        assertEquals("Percorso regionale 12", localizedRouteLabel(regional, "it"))
        val local = routeSign("s:123.4")!!
        assertEquals("Lokale Route 123", localizedRouteLabel(local, "de"))
        assertEquals("Itinéraire local 123", localizedRouteLabel(local, "fr"))
        assertEquals("Percorso locale 123", localizedRouteLabel(local, "it"))
    }

    @Test
    fun otherLanguagesComposeFromTheDictionaryWords() {
        assertNull(localizedRouteLabel(national2, "en"))
        assertNull(localizedRouteLabel(national2, "es"))
        assertEquals("National route 2", englishRouteLabel(national2))
    }

    @Test
    fun noGermanLabelStaysEnglish() {
        for (id in listOf("s:2.09", "s:50.1", "s:101.3")) {
            val label = localizedRouteLabel(routeSign(id)!!, "de")!!
            assertTrue(label, !label.contains("route ", ignoreCase = false))
            assertTrue(label, label.endsWith("Route ${routeSign(id)!!.number}"))
        }
    }

    @Test
    fun trailTextHasEveryLanguageAndKeepsItsPlaceholder() {
        fun lookup(key: String, lang: String) = app.omniroute.santiago.i18n.NativeOfflineDictionary.words(lang)[key]
        for (key in
            listOf(
                "Trail start",
                "Trail end",
                "To start",
                "Not available",
                "Delete “{1}” from this device?",
                "Height profile: drag or swipe up and down to move along the trail",
            )) {
            for (lang in listOf("de", "fr", "it")) {
                val text = lookup(key, lang)
                assertNotNull("$key / $lang", text)
                assertTrue("$key / $lang", text!!.isNotBlank() && text != key)
                assertEquals("$key / $lang placeholder", key.contains("{1}"), text.contains("{1}"))
            }
            assertNull(lookup(key, "en"))
        }
        assertNull(lookup("Not a key", "de"))
        assertEquals("Ende", lookup("Trail end", "de"))
    }

    @Test
    fun pointAtFractionWalksTheTrailByDistance() {
        // a short leg then a long leg: the middle of the length is in the long leg, not at the middle point
        val pts =
            listOf(
                HikePoint(lon = 7.000, lat = 46.0, ele = 500.0),
                HikePoint(lon = 7.001, lat = 46.0, ele = 510.0),
                HikePoint(lon = 7.011, lat = 46.0, ele = 610.0),
            )
        assertEquals(pts.first(), pointAtFraction(pts, 0.0))
        assertEquals(pts.last(), pointAtFraction(pts, 1.0))
        val mid = pointAtFraction(pts, 0.5)!!
        assertEquals(7.0055, mid.lon, 1e-6)
        assertEquals(46.0, mid.lat, 1e-9)
        assertEquals(555.0, mid.ele!!, 0.5)
    }

    @Test
    fun pointAtFractionClampsAndRefusesBadInput() {
        val pts = listOf(HikePoint(7.0, 46.0), HikePoint(7.01, 46.01))
        assertEquals(pts.first(), pointAtFraction(pts, -3.0))
        assertEquals(pts.last(), pointAtFraction(pts, 9.0))
        assertNull(pointAtFraction(pts, Double.NaN))
        assertNull(pointAtFraction(emptyList(), 0.5))
        assertNull(pointAtFraction(listOf(HikePoint(7.0, 46.0)), 0.5))
        // all points the same place: the first, never a division by zero
        val same = listOf(HikePoint(7.0, 46.0), HikePoint(7.0, 46.0), HikePoint(7.0, 46.0))
        assertEquals(same.first(), pointAtFraction(same, 0.4))
        // no height on one end: none is made up
        assertNull(pointAtFraction(pts, 0.5)!!.ele)
    }

    @Test
    fun pointAtFractionIsMonotoneAlongAStraightTrail() {
        val pts = (0..10).map { HikePoint(lon = 7.0 + it * 0.001, lat = 46.0) }
        var last = -1.0
        for (i in 0..20) {
            val p = pointAtFraction(pts, i / 20.0)!!
            assertTrue(p.lon >= last - 1e-12)
            last = p.lon
        }
        assertTrue(abs(last - 7.01) < 1e-9)
        val c = pointAtFraction(pts, 0.25)!!.toCoord()
        assertEquals(46.0, c.lat, 1e-9)
    }

    @Test
    fun statAndProfileAnnouncementsExpandPlaceholdersAndScrubReadout() {
        assertEquals("Distance: 12.3 km", spokenStatLine("Distance", "12.3 km", "Loading…", "Not available"))
        assertEquals("Aufwärts: Lädt…", spokenStatLine("Aufwärts", "…", "Lädt…", "Nicht verfügbar"))
        assertEquals("Abwärts: Nicht verfügbar", spokenStatLine("Abwärts", "–", "Lädt…", "Nicht verfügbar"))
        assertEquals("Höhenprofil: 540 m – 1420 m", profileAccessibilitySummary("Höhenprofil", 539.6, 1420.4))
        assertEquals("1420 m, 6.4 km", profileScrubAnnouncement(1420.2, 6.38))
        assertEquals("540 m, 0.0 km", profileScrubAnnouncement(540.0, -0.2))
    }
}
