package app.omniroute.santiago.search

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.folded
import kante.v1.Place
import kante.v1.PlaceKind
import org.junit.Assert.*
import org.junit.Test

class SearchRankTest {
    private fun category(label: String, vararg words: String) =
        Category(label, words.map(::folded), listOf("amenity:" + folded(label)))

    private val categories =
        listOf(
            category("Restaurants", "restaurant", "restaurants", "ristorante", "gaststatte"),
            category("Supermarkets", "supermarket", "supermarkets", "supermarkt", "grocery"),
            category("Pharmacies", "pharmacy", "pharmacies", "apotheke", "pharmacie", "farmacia"),
            category("Toilets", "toilet", "toilets", "wc", "toilette"),
        )

    private fun place(
        name: String,
        kind: PlaceKind,
        lat: Double,
        lon: Double,
        id: String = "",
        detail: String = "",
        dist: Int? = null,
        prominence: Int? = null,
    ): Place =
        Place.newBuilder()
            .setName(name)
            .setKind(kind)
            .setId(id)
            .setDetail(detail)
            .setPos(coord(lat, lon))
            .apply {
                if (dist != null) distM = dist
                if (prominence != null) setProminence(prominence)
            }
            .build()

    private val zurich = coord(47.3769, 8.5417)

    @Test
    fun nearWordsAreReadInEveryLanguage() {
        assertEquals("apotheke" to true, stripNear("nächste Apotheke"))
        assertEquals("apotheke" to true, stripNear("Apotheke in der Nähe"))
        assertEquals("pharmacie" to true, stripNear("pharmacie près de moi"))
        assertEquals("farmacia" to true, stripNear("farmacia qui vicino"))
        assertEquals("toilet" to true, stripNear("closest toilet"))
        assertEquals("zurich hb" to false, stripNear("Zürich HB"))
    }

    @Test
    fun categoriesMatchPluralsSynonymsAndBrandsOnlyWithNearWords() {
        assertEquals("Pharmacies", matchCategory(categories, "Apotheken")?.label)
        assertEquals("Pharmacies", matchCategory(categories, "farmacie")?.label)
        assertEquals("Pharmacies", matchCategory(categories, "nächste Apotheke")?.label)
        assertEquals("Toilets", matchCategory(categories, "closest toilet")?.label)
        assertEquals("Toilets", matchCategory(categories, "WC")?.label)
        assertNull(matchCategory(categories, "Migros"))
        assertEquals("Supermarkets", matchCategory(categories, "Migros in der Nähe")?.label)
        assertNull(matchCategory(categories, "Bern"))
        assertNull(matchCategory(categories, "Ber"))
        assertNull(matchCategory(categories, "Zürich HB"))
        // place and stop names that are also words for a kind of place stay searches by name
        assertNull(matchCategory(categories + category("Swimming", "swimming", "pool"), "Baden"))
        assertNull(matchCategory(categories, "Rathaus"))
    }

    @Test
    fun aCategoryIsSuggestedWhileItIsTyped() {
        assertEquals(listOf("Pharmacies"), suggestCategories(categories, "apoth").map { it.label })
        assertEquals(listOf("Restaurants"), suggestCategories(categories, "Restaurants").map { it.label })
        assertTrue(suggestCategories(categories, "Ber").isEmpty())
        assertTrue(suggestCategories(categories, "Züri").isEmpty())
    }

    @Test
    fun aCategoryInAPlaceIsSplit() {
        assertEquals(
            "Restaurants" to "Bern",
            categoryInPlace(categories, "Restaurants in Bern")?.let { it.first.label to it.second },
        )
        assertEquals(
            "Pharmacies" to "Bahnhof",
            categoryInPlace(categories, "Apotheke beim Bahnhof")?.let { it.first.label to it.second },
        )
        assertNull(categoryInPlace(categories, "Muri bei Bern"))
        assertNull(categoryInPlace(categories, "Bern"))
    }

    @Test
    fun addressesStopsAndPlatformsAreRead() {
        assertEquals("12", parseQuery("Kramgasse 12").houseNumber)
        assertEquals("Kramgasse 12", parseQuery("Kramgasse 12").text)
        val full = parseQuery("Bahnhofstrasse 10, 8001 Zürich")
        assertEquals("10", full.houseNumber)
        assertEquals("8001", full.postcode)
        assertEquals("Bahnhofstrasse 10 8001 Zürich", full.text)
        assertNull(parseQuery("Rue du 1 Mai").houseNumber)
        assertNull(parseQuery("Zürich HB").houseNumber)
        val platform = parseQuery("Bern Gleis 7")
        assertEquals("bern", platform.platformOf)
        assertEquals("7", platform.platform)
        assertNull(platform.houseNumber)
        val stop = parseQuery("Haltestelle Zytglogge")
        assertTrue(stop.stop)
        assertEquals("zytglogge", stop.text)
        assertFalse(parseQuery("Bern").stop)
        assertEquals("Ber", parseQuery("Ber").text)
    }

    @Test
    fun fillLeavesOutTheHouseNumberUntilOneIsTyped() {
        assertEquals("Kramgasse ", fillText("Kramgasse 12", true, "Kramg"))
        assertEquals("Kramgasse 12 ", fillText("Kramgasse 12", true, "Kramgasse 1"))
        assertEquals("Rue du 31-Décembre ", fillText("Rue du 31-Décembre", true, "rue du 31"))
        assertEquals("Zürich HB ", fillText("Zürich HB", false, "Zur"))
        assertEquals("8001 Zürich", placeOf(true, "Address · 8001 Zürich"))
        assertEquals("8001 Zürich", placeOf(true, "8001 Zürich"))
        assertNull(placeOf(false, "8001 Zürich"))
        assertEquals("Bahnhofstrasse 10 8001 Zürich", withPlace("Bahnhofstrasse 10", "Bahnhofstrasse", "8001 Zürich"))
        assertEquals("Bahnhofstrasse West", withPlace("Bahnhofstrasse West", "Bahnhofstrasse", "8001 Zürich"))
        assertEquals("Bahnhof 10", withPlace("Bahnhof 10", "Bahnhofstrasse", "8001 Zürich"))
    }

    @Test
    fun theStationNamedAsTypedLeadsAndAFarNameIsPulledDown() {
        val bern = place("Bern", PlaceKind.PLACE_KIND_STATION, 46.9487, 7.4392, "st:7000")
        val poi = place("Bern Bärengraben", PlaceKind.PLACE_KIND_POI, 46.948, 7.459, "poi:1")
        assertEquals(listOf(bern, poi), rankResults("Bern", listOf(poi, bern), zurich))
        val village = place("Bellevue", PlaceKind.PLACE_KIND_POI, 46.257, 6.155, "poi:2", "Village · 1293")
        val stop = place("Zürich, Bellevue", PlaceKind.PLACE_KIND_STATION, 47.3667, 8.5450, "st:8576")
        assertEquals(listOf(stop, village), rankResults("Bellevue", listOf(village, stop), zurich))
        // without a GPS position nothing is pulled
        assertEquals(listOf(village, stop), rankResults("Bellevue", listOf(village, stop), null))
    }

    @Test
    fun theHouseNumberTypedLeadsItsStreet() {
        val one = place("Kramgasse 1", PlaceKind.PLACE_KIND_ADDRESS, 46.9478, 7.4500, "addr:1")
        val twelve = place("Kramgasse 12", PlaceKind.PLACE_KIND_ADDRESS, 46.9479, 7.4510, "addr:12")
        assertEquals(listOf(twelve, one), rankResults("Kramgasse 12", listOf(one, twelve), null))
    }

    @Test
    fun duplicatesAndTwiceMappedTownsAreShownOnce() {
        val a = place("Engelberg", PlaceKind.PLACE_KIND_POI, 46.82, 8.40, "poi:a", "Village · 6390")
        val b = place("Engelberg", PlaceKind.PLACE_KIND_POI, 46.83, 8.41, "poi:b", "Village · 6390")
        val shop = place("Coop", PlaceKind.PLACE_KIND_POI, 46.82, 8.40, "poi:c", "Supermarket · Dorfstrasse")
        val shop2 = place("Coop", PlaceKind.PLACE_KIND_POI, 46.83, 8.41, "poi:d", "Supermarket · Dorfstrasse")
        assertEquals(listOf(a, shop, shop2), rankResults("x", listOf(a, b, shop, shop2, shop), null))
    }

    @Test
    fun aWellKnownPlaceCountsAsNearer() {
        val aviary = place("Aviary", PlaceKind.PLACE_KIND_POI, 47.37, 8.54, "poi:1", dist = 1700, prominence = 72)
        val zoo = place("Zoo Zürich", PlaceKind.PLACE_KIND_POI, 47.38, 8.57, "poi:2", dist = 2800, prominence = 86)
        val shop = place("Pharmacy", PlaceKind.PLACE_KIND_POI, 47.37, 8.54, "poi:3", dist = 300)
        assertEquals(listOf(shop, zoo, aviary), bestFirst(listOf(aviary, zoo, shop)))
    }

    @Test
    fun savedPlacesAndHistoryAreMatchedOnTheDevice() {
        val hb = place("Zürich HB", PlaceKind.PLACE_KIND_STATION, 47.3782, 8.5402, "st:3000")
        val flat = place("Kramgasse 12", PlaceKind.PLACE_KIND_ADDRESS, 46.9479, 7.4510, "addr:12")
        val home = SavedPlace("h", flat, "home", "", 0)
        val mum =
            SavedPlace("m", place("Seestrasse 3", PlaceKind.PLACE_KIND_ADDRESS, 47.3, 8.5, "addr:3"), "fav", "Mum", 0)
        assertEquals(listOf(home), savedMatches(listOf(mum, home), "zuh"))
        assertEquals(listOf(home), savedMatches(listOf(mum, home), "kram"))
        assertEquals(listOf(mum), savedMatches(listOf(mum, home), "mu"))
        assertTrue(savedMatches(listOf(mum, home), "").isEmpty())

        val recent = Recent("r", hb, null, null, "", 1_000, 1.0)
        val trip = Recent("t", hb, flat, null, "", 1_000, 3.0)
        assertEquals(listOf(recent), recentMatches(listOf(trip, recent), "zur hb", emptyList(), emptyList(), 2_000))
        assertTrue(recentMatches(listOf(recent), "zur hb", listOf(hb), emptyList(), 2_000).isEmpty())
        assertTrue(typedMatch("Zürich HB", "hb zur"))
        assertFalse(typedMatch("Bern", "zur"))
        assertEquals(listOf(hb), withoutSaved(listOf(flat, hb), listOf(home)))
    }

    @Test
    fun nameFitOrdersExactPrefixAndWords() {
        assertEquals(0, nameFit("Bern", "bern"))
        assertEquals(0, nameFit("Zürich, Bellevue", "Bellevue"))
        assertEquals(1, nameFit("Bern Wankdorf", "Bern"))
        assertEquals(2, nameFit("Zürich HB", "hb zur"))
        assertEquals(3, nameFit("Basel SBB", "Bern"))
    }

    @Test
    fun swissGridCoordinatesBecomeAPin() {
        val bern = swissGrid("2600000 1200000")!!
        assertEquals(46.95108, bern.pos.lat, 1e-4)
        assertEquals(7.43864, bern.pos.lon, 1e-4)
        assertEquals(bern.pos.lat, swissGrid("600000 200000")!!.pos.lat, 1e-9)
        assertNull(swissGrid("46.948, 7.439"))
        assertEquals(46.948, parseCoordinate("46.948, 7.439")!!.pos.lat, 1e-6)
        assertNull(parseCoordinate("Bern 7"))
    }
}
