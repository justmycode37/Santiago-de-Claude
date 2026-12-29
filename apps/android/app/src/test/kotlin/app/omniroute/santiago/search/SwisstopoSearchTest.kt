package app.omniroute.santiago.search

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.storage.folded
import java.net.URI
import kante.v1.BBox
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class SwisstopoSearchTest {
    // shaped like api3.geo.admin.ch SearchServer answers (type=locations, sr=4326)
    private val answer =
        """
        {"results":[
         {"attrs":{"origin":"address","label":"Kramgasse 12 <b>3011 Bern</b>","lat":46.94785,"lon":7.45130}},
         {"attrs":{"origin":"address","label":"Kramgasse 12 <b>3011 Bern</b>","lat":46.94785,"lon":7.45130}},
         {"attrs":{"origin":"zipcode","label":"<b>8001 - Zürich</b>","lat":47.3717,"lon":8.5423}},
         {"attrs":{"origin":"gg25","label":"<b>Thun (BE)</b>","lat":46.7580,"lon":7.6280}},
         {"attrs":{"origin":"gazetteer","label":"<i>See</i> <b>Thunersee</b> (BE) - Thun,Spiez,Oberhofen","lat":46.69,"lon":7.72,"objectclass":"TLM_STEHENDES_GEWAESSER"}},
         {"attrs":{"origin":"gazetteer","label":"<i>Hauptgipfel</i> <b>Eiger</b> (BE) - Grindelwald","lat":46.5776,"lon":8.0053}},
         {"attrs":{"origin":"address","label":"Somewhere <b>Paris</b>","lat":48.85,"lon":2.35}},
         {"attrs":{"origin":"kantone","label":"<b>Bern</b>","lat":46.9,"lon":7.4}},
         {"attrs":{"origin":"gg25","label":"<b></b>","lat":46.9,"lon":7.4}},
         {"attrs":{"origin":"address","label":"Broken","lat":"x"}}
        ]}
        """
            .trimIndent()

    @Test
    fun parsesEveryOriginLikeTheWeb() {
        val places = parseSwisstopo(answer)
        assertEquals(listOf("Kramgasse 12", "Zürich", "Thun", "Thunersee", "Eiger"), places.map { it.name })
        assertEquals("3011 Bern", places[0].detail)
        assertEquals(PlaceKind.PLACE_KIND_ADDRESS, places[0].kind)
        assertEquals("Postcode 8001", places[1].detail)
        assertEquals("Municipality · Bern", places[2].detail)
        assertEquals("See · Thun +2, Bern", places[3].detail)
        assertEquals("water", places[3].icon)
        assertEquals("mountain", places[4].icon)
        assertTrue(places.all { it.id.startsWith("swisstopo:") && it.hasPos() })
    }

    @Test
    fun dropsOutsideSwitzerlandAndOutsideTheArea() {
        val bern = BBox.newBuilder().setSouthWest(coord(46.9, 7.4)).setNorthEast(coord(47.0, 7.5)).build()
        assertEquals(listOf("Kramgasse 12"), parseSwisstopo(answer, bern).map { it.name })
        assertFalse(inSwitzerland(48.85, 2.35))
        assertTrue(inSwitzerland(47.14, 9.52)) // Vaduz
    }

    @Test
    fun badAnswersGiveNothing() {
        assertTrue(parseSwisstopo("").isEmpty())
        assertTrue(parseSwisstopo("<html>").isEmpty())
        assertTrue(parseSwisstopo("{}").isEmpty())
        assertTrue(parseSwisstopo("""{"results":"no"}""").isEmpty())
    }

    @Test
    fun urlCarriesOnlyTheTextOverHttps() {
        val url = swisstopoUrl("  Kramgasse 12 & co=1#x\n", "de-CH")!!
        val uri = URI(url)
        assertEquals("https", uri.scheme)
        assertEquals(SWISSTOPO_HOST, uri.host)
        assertEquals("/rest/services/api/SearchServer", uri.path)
        val params =
            uri.rawQuery.split('&').associate {
                it.substringBefore('=') to java.net.URLDecoder.decode(it.substringAfter('='), "UTF-8")
            }
        assertEquals(setOf("searchText", "type", "origins", "sr", "limit", "lang"), params.keys)
        assertEquals("Kramgasse 12 & co=1#x", params["searchText"])
        assertEquals("zipcode,gg25,gazetteer,address", params["origins"])
        assertEquals("de", params["lang"])
        assertEquals("en", URI(swisstopoUrl("Bern", "xx")!!).rawQuery.substringAfter("lang="))
        assertNull(swisstopoUrl(" a ", "en"))
        assertEquals(
            120,
            java.net.URLDecoder.decode(
                    URI(swisstopoUrl("b".repeat(500), "en")!!)
                        .rawQuery
                        .substringAfter("searchText=")
                        .substringBefore('&'),
                    "UTF-8",
                )
                .length,
        )
    }

    @Test
    fun offeredOnlyForPlacesSwisstopoKnows() {
        val cats = listOf(Category("Restaurants", listOf("restaurant", "restaurants"), listOf("amenity:restaurant")))
        assertTrue(swisstopoCanAnswer("Kramgasse 12", cats))
        assertTrue(swisstopoCanAnswer("8001", cats))
        assertTrue(swisstopoCanAnswer("Thunersee", cats))
        assertFalse(swisstopoCanAnswer("restaurants", cats))
        assertFalse(swisstopoCanAnswer("restaurant near me", cats))
        assertFalse(swisstopoCanAnswer("46.948, 7.439", cats))
        assertFalse(swisstopoCanAnswer("x", cats))
        assertFalse(swisstopoCanAnswer("!!!", cats))
    }

    @Test
    fun fakeFetcherSeesTheOneUrlAndNothingElse() = runBlocking {
        val asked = mutableListOf<String>()
        val places =
            searchSwisstopo("Thun", "fr", null) { url ->
                asked += url
                answer
            }
        assertEquals(1, asked.size)
        assertTrue(asked[0].contains("searchText=Thun&"))
        assertFalse(asked[0].contains("lat") || asked[0].contains("lon=") || asked[0].contains("bbox"))
        assertEquals(5, places.size)
    }

    @Test(expected = java.io.IOException::class)
    fun outageReachesTheScreen() =
        runBlocking<Unit> {
            searchSwisstopo("Thun", "en", null) { throw java.io.IOException("down") }
        }

    @Test
    fun bundledPlacesOnlyOfTheAskedKind() {
        fun poi(name: String, category: String) =
            Place.newBuilder()
                .setId("p:$name")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setName(name)
                .setCategory(category)
                .setPos(coord(46.95, 7.44))
                .build()
        val bundle =
            listOf(
                poi("WC Bärenplatz", "Public toilet"),
                poi("Coop WC", "Customer toilet"),
                poi("Nette", "Public toilet (Nette Toilette)"),
                poi("Amavita", "Pharmacy"),
                poi("Brunnen", "Drinking water"),
                poi("Kornhauskeller", "Restaurant"),
                poi("Postomat", "Cash machine (ATM)"),
            )
        val toilets = Category("Toilets", listOf("toilet", "wc"), listOf("amenity:toilets"))
        val restaurants = Category("Restaurants", listOf("restaurant"), listOf("amenity:restaurant"))
        val pharmacies = Category("Pharmacies", listOf(folded("Apotheke")), listOf("amenity:pharmacy"))
        val atms = Category("Cash machines", listOf("atm", "bancomat"), listOf("amenity:atm"))
        val cinemas = Category("Cinemas", listOf("kino"), listOf("amenity:cinema"))
        assertEquals(listOf("WC Bärenplatz", "Nette"), bundledOfKind(toilets, bundle).map { it.name })
        assertEquals(listOf("Amavita"), bundledOfKind(pharmacies, bundle).map { it.name })
        assertEquals(listOf("Kornhauskeller"), bundledOfKind(restaurants, bundle).map { it.name })
        assertEquals(listOf("Postomat"), bundledOfKind(atms, bundle).map { it.name })
        assertTrue(bundledOfKind(cinemas, bundle).isEmpty()) // none in the bundle: nothing invented
        assertEquals("restaurant", bundleWord(restaurants))
        assertEquals("cash machine", bundleWord(atms))
        assertTrue(bundle.first().pos.lat > 46)
    }
}
