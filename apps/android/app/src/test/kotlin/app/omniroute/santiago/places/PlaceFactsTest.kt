package app.omniroute.santiago.places

import kante.v1.Line
import kante.v1.Place
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaceFactsTest {
    @Test
    fun photoIsHttpsOnlyAndCreditsCommons() {
        val p = placePhoto("https://upload.wikimedia.org/a.jpg", "https://logo.example/l.png")!!
        assertFalse(p.logo)
        assertTrue(p.fromCommons)
        assertEquals("Places © OpenStreetMap contributors · Photo: Wikimedia Commons", attributionLine(p, true))
        assertEquals("Places © OpenStreetMap contributors", attributionLine(p, false))
        val logo = placePhoto("http://insecure.example/a.jpg", "https://commons.example.org/l.svg")!!
        assertTrue(logo.logo)
        assertFalse(logo.fromCommons)
        assertNull(placePhoto("", "javascript:alert(1)"))
    }

    @Test
    fun websiteAndPhone() {
        assertEquals("https://www.example.ch/x", websiteUrl(" https://www.example.ch/x;https://other.ch"))
        assertNull(websiteUrl("javascript:alert(1)"))
        assertNull(websiteUrl("www.example.ch"))
        assertEquals("example.ch", websiteHost("https://www.example.ch/x"))
        assertEquals("tel:+41441234567", phoneUri("+41 44 123 45 67; +41 44 000 00 00"))
        assertEquals("+41 44 123 45 67", phoneText("+41 44 123 45 67; +41 44 000 00 00"))
        assertNull(phoneUri("n/a"))
    }

    @Test
    fun kindAddressAndSummary() {
        val k = kindAndAddress("Pizzeria Roma", "Restaurant", "Restaurant · Bahnhofstrasse 1, Bern")
        assertEquals("Restaurant", k.kind)
        assertEquals("Bahnhofstrasse 1, Bern", k.address)
        assertEquals("Bern", kindAndAddress("Bahnhof", "", "Bern").address)
        assertEquals(
            "Restaurant · Italian · 4 ★ · 250 m",
            summaryLine("Roma", "Restaurant", "Italian", "", "4", "250 m"),
        )
        assertEquals("", summaryLine("Hotel", "hotel", "", "", "", ""))
        assertEquals("Limited access", wheelchairLabel("limited"))
        assertNull(wheelchairLabel("unknown"))
    }

    @Test
    fun distancesAsTheWeb() {
        assertEquals("10 m", placeDistance(3))
        assertEquals("250 m", placeDistance(247))
        assertEquals("1.0 km", placeDistance(960))
        assertEquals("9.9 km", placeDistance(9_900))
        assertEquals("12 km", placeDistance(12_345))
    }

    private fun coord(lat: Double, lon: Double) = app.omniroute.santiago.kante.coord(lat, lon)

    private fun stop(id: String, name: String, dist: Int) =
        Place.newBuilder().setId(id).setName(name).setDistM(dist).build()

    @Test
    fun departuresRequireAKnownPlatformDistanceWithinOneKilometre() {
        assertTrue(stop("1", "At the stop", 0).withinBoardRange())
        assertTrue(stop("2", "On the boundary", 1_000).withinBoardRange())
        assertFalse(stop("3", "Too far", 1_001).withinBoardRange())
        assertFalse(stop("4", "Other end of the country", 180_000).withinBoardRange())
        assertFalse(Place.getDefaultInstance().withinBoardRange())
    }

    @Test
    fun stopsNearLeaveThePlaceOut() {
        val station = Place.newBuilder().setId("8507000").setName("Bern").build()
        val got =
            stopsNear(
                station,
                listOf(
                    stop("8507000", "Bern", 0),
                    stop("2", "Bern, Bahnhof", 120),
                    stop("3", "Far", 2500),
                    stop("2", "Bern, Bahnhof", 120),
                    stop("4", "Hirschengraben", 300),
                ),
            )
        assertEquals(listOf("2", "4"), got.map { it.id })
    }

    @Test
    fun ridableVehiclesEachTripOnceNearestFirst() {
        fun v(trip: String, lat: Double) =
            Vehicle.newBuilder()
                .setTripId(trip)
                .setServiceDate("20261216")
                .setLine(Line.newBuilder().setName("S 3"))
                .setHeadsign("Biel")
                .setPoint(coord(lat, 7.0))
                .build()
        val hop =
            Vehicle.newBuilder()
                .setTripId("c")
                .setServiceDate("20261216")
                .setFrom(coord(46.0, 7.0))
                .setTo(coord(46.002, 7.0))
                .setFrac(.5f)
                .build()
        val all = listOf(v("a", 46.005), v("a", 46.001), v("", 46.0), v("b", 46.1), hop)
        val got = ridableVehicles(all, { (lat, _) -> (lat - 46.0) * 111_000 })
        assertEquals(listOf("a" to 111, "c" to 111), got.map { it.first.tripId to it.second })
        assertTrue(vehicleMatches("s 3 biel bern", "biel s"))
        assertFalse(vehicleMatches("s 3 biel", "thun"))
        assertTrue(vehicleMatches("s 3 biel", ""))
        assertEquals("S 3 · Biel", rideLabel("S 3", " Biel "))
        assertEquals("S 3", rideLabel("S 3", ""))
    }
}
