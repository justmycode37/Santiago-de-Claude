package app.omniroute.santiago.incoming

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/** Cases from tools/test_shared_place.mts, including the distinction between the map's view and pin. */
class SharedPlaceTest {
    @get:Rule val rules = SharedRules.use()

    private fun place(text: String = "", title: String? = null, url: String? = null) =
        sharedPlace(SharedFields(title, text, url))

    private fun query(expected: String, text: String = "", name: String? = null, url: String? = null) {
        assertEquals(text, SharedPlace(query = expected, name = name), place(text, url = url))
    }

    private fun point(
        lat: Double,
        lon: Double,
        text: String = "",
        title: String? = null,
        url: String? = null,
    ): SharedPlace {
        val p = requireNotNull(place(text, title, url)) { "No place in $text" }
        val at = requireNotNull(p.at) { "Missing point in $p" }
        assertEquals(lat, at.lat, .000001)
        assertEquals(lon, at.lon, .000001)
        return p
    }

    @Test
    fun geoCoordinatesNamesAndQueries() {
        point(47.3769, 8.5417, "geo:47.3769,8.5417")
        val kunsthaus = point(47.3702, 8.5486, "geo:0,0?q=47.3702,8.5486(Kunsthaus Zürich)")
        assertEquals("Kunsthaus Zürich", kunsthaus.name)
        query("Heimplatz 1, 8001 Zürich", "geo:0,0?q=Heimplatz+1,+8001+Z%C3%BCrich")
        query("Bahnhofstrasse 1, Zürich", "geo:0,0?z=17&q=Bahnhofstrasse%201%2C%20Z%C3%BCrich")
        assertNull(place("geo:0,0"))
        assertNull(place("geo:92.1,8.2"))
        assertNull(place("geo:47.1,180.01"))
    }

    @Test
    fun geoTextLabelsAnExistingPointAndQueryCoordinatesOverrideIt() {
        for (name in listOf("Kunsthaus+Z%C3%BCrich", "Kunsthaus Zürich")) {
            assertEquals("Kunsthaus Zürich", point(47.3702, 8.5486, "geo:47.3702,8.5486?q=$name").name)
        }
        assertEquals("New pin", point(-32.0, 115.5, "geo:47,8?z=17&q=-32,115.5(New pin)").name)
        assertNull(point(47.3769, 8.5417, "Location: geo:47.3769,8.5417?z=17").name)
        assertNull(point(47.3769, 8.5417, "location: https://maps.google.com/?q=47.3769,8.5417").name)
    }

    @Test
    fun googleViewpointAndMapSearch() {
        val hb =
            point(
                47.3779,
                8.5402,
                title = "Zürich HB",
                url = "https://www.google.com/maps/place/Z%C3%BCrich+HB/@47.3779,8.5402,17z/data=!3m1",
            )
        assertEquals("Zürich HB", hb.name)
        point(46.9480, 7.4474, "https://maps.google.com/?q=46.9480,7.4474")
        query("Bundesplatz 3 Bern", "https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern")
        query("Kunsthaus Zürich", "https://www.google.com/maps/search/Kunsthaus+Z%C3%BCrich/@46.1,7.2,13z")
        query(
            "Bundesplatz 3 Bern",
            "https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern",
            url = "https://maps.app.goo.gl/AbCdEf123",
        )
    }

    @Test
    fun googlePinWinsOverTheViewport() {
        val url =
            "https://www.google.com/maps/place/Kunsthaus+Z%C3%BCrich/@47.3705,8.5450,17z/" +
                "data=!3m1!4b1!4m6!3m5!1s0x47900aa5e2f4e1b5:0x2b0c1e8b8f1d5f36!8m2!3d47.3702!4d8.5486!16s%2Fm%2F02r_3k"
        assertEquals("Kunsthaus Zürich", point(47.3702, 8.5486, url = url).name)
    }

    @Test
    fun googleCoordinatesWithDifferentEncodingsAndSeparators() {
        point(47.3769, 8.5417, "https://www.google.com/maps/search/?api=1&query=47.3769%2C%208.5417")
        point(47.3769, 8.5417, "https://maps.google.com/?q=47.3769,+8.5417")
        point(47.37, 8.54, "https://maps.google.com/?q=loc:47.37,8.54")
        point(47.3769, 8.5417, "https://maps.google.com/?q=loc:47.3769+8.5417")
        point(47.37, 8.54, "https://maps.google.ch/?ll=47.37,8.54.")
        point(47.37, 8.54, "https://www.google.com/maps/dir/?api=1&destination=47.37%2C8.54")
    }

    @Test
    fun appleMapsPointOrAddress() {
        val url =
            "https://maps.apple.com/place?address=Heimplatz%201,%208001%20Z%C3%BCrich" +
                "&coordinate=47.370216%2C8.548619&name=Kunsthaus%20Z%C3%BCrich"
        assertEquals("Kunsthaus Zürich", point(47.370216, 8.548619, url = url).name)
        query("Bundesplatz 3, 3005 Bern", url = "https://maps.apple.com/?address=Bundesplatz%203,%203005%20Bern")
    }

    @Test
    fun openStreetMapAndOsmAnd() {
        point(46.2044, 6.1432, url = "https://www.openstreetmap.org/?mlat=46.2044&mlon=6.1432#map=17/46.2/6.1")
        point(47.3702, 8.5486, url = "https://www.openstreetmap.org/#map=17.5/47.3702/8.5486")
        point(47.3702, 8.5486, url = "https://osmand.net/go.html?lat=47.3702&lon=8.5486")
        point(47.37, 8.54, url = "https://osmand.net/map?pin=47.37,8.54")
    }

    @Test
    fun proseAndDroppedPinsInDegreesMinutesAndSeconds() {
        point(47.376889, 8.541694, "47°22'36.8\"N 8°32'30.1\"E\nhttps://maps.app.goo.gl/x")
        point(47.376889, 8.541694, "47°22’36.8”N 8°32’30.1”E")
        point(-47.376889, -8.541694, "47°22′36.8″S, 8°32′30.1″W")
        point(47.0502, 8.3093, "Meet me here: 47.0502, 8.3093 at 14:30")
        point(47.0502, 8.3093, "47.0502; 8.3093")
    }

    @Test
    fun ignorePricesDatesFlatSizesAndTimesAsCoordinates() {
        query("Bern 14.30, 12.50 CHF", "Bern 14.30, 12.50 CHF")
        query("Meet @14.30, 1204 Genève", "Meet @14.30, 1204 Genève")
        query("Kramgasse 12, 3011 Bern", "Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern")
        for (value in listOf("3,5-Zimmer+Bern", "12,50+CHF", "3.5,4.5-Zimmer+Bern", "12.50,13.20+CHF")) {
            assertNull(place("https://example.ch/search?q=$value")?.at)
        }
    }

    @Test
    fun textOnlyAndShortLinks() {
        query("Spitalgasse 4, 3011 Bern", "Spitalgasse 4, 3011 Bern")
        query("Zytglogge", "Zytglogge")
        query("Café 3 Könige", "Café 3 Könige")
        query("Bundesplatz 3, 3005 Bern", "Bundesplatz 3, 3005 Bern:https://maps.app.goo.gl/x")
        query(
            "Heimplatz 1, 8001 Zürich",
            "Kunsthaus Zürich\nHeimplatz 1, 8001 Zürich, Switzerland\nhttps://maps.app.goo.gl/AbCdEf123",
            "Kunsthaus Zürich",
        )
        assertNull(place("https://maps.app.goo.gl/AbCdEf123"))
        assertNull(place(""))
        assertNull(place("  \n"))
        assertEquals(120, place("x".repeat(500))?.query?.length)
    }

    @Test
    fun streetPostcodeAndTownCanOccupyDifferentLines() {
        query("Bahnhofstrasse 1, 3011 Bern", "Bahnhofstrasse 1\n3011 Bern")
        query("Heimplatz 1, 8001 Zürich", "Kunsthaus Zürich\nHeimplatz 1\n8001 Zürich\nSwitzerland", "Kunsthaus Zürich")
        query(
            "Rue du Rhône 42, 1204 Genève",
            "Café Bar 1900\nRue du Rhône 42, 1204 Genève\nhttps://maps.app.goo.gl/xyz",
            "Café Bar 1900",
        )
        query("Heimplatz 1, 8001 Zürich", "Kunsthaus Zürich, Heimplatz 1, 8001 Zürich", "Kunsthaus Zürich")
        query("Seestrasse 2, CH-8002 Zürich", "Seestrasse 2, CH-8002 Zürich, Stock 3, Schweiz")
    }

    @Test
    fun regionalStreetAndNumberFormats() {
        query("Rue de Carouge 42 bis, 1205 Genève", "Rue de Carouge 42 bis\n1205 Genève")
        query("Seestrasse 12-14, 8002 Zürich", "Seestrasse 12-14\n8002 Zürich")
        query("Hauptstrasse 12/14, 4500 Solothurn", "Hauptstrasse 12/14\n4500 Solothurn")
        query(
            "Place du Petit-Saconnex 6, 1209 Genève",
            "Salle communale\n6, Place du Petit-Saconnex\n1209 Genève",
            "Salle communale",
        )
        query("Via Nassa 22, 6900 Lugano", "22 Via Nassa\n6900 Lugano, Svizzera")
    }

    @Test(timeout = 2_000)
    fun boundsLongMessagesBeforeSearchingAndHandlesMalformedEscapes() {
        assertNull(place("-".repeat(100_000) + "x"))
        assertNull(place(", ".repeat(50_000) + "Switzerland!"))
        assertNull(place(" ".repeat(4_000) + "geo:47.3,8.5"))
        assertEquals("Bär %FF, Zürich", decodeShareField("B%C3%A4r+%FF,+Z%C3%BCrich"))
        assertEquals("%xx%1", decodeShareField("%xx%1"))
        assertEquals("T+M", decodeShareField("T%2BM"))
        assertEquals(120, place("geo:0,0?q=" + "%41".repeat(50_000))?.query?.length)
    }
}
