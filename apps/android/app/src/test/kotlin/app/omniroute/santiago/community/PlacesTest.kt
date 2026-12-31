package app.omniroute.santiago.community

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test

class PlacesTest {
    private val cats =
        listOf(
            listOf("toilets", "wc", 2, "Public toilet"),
            listOf("water", "drop", 3, "Drinking water"),
            listOf("transit", "sign", 5, "Platform sector sign"),
            listOf("health", "cross", 2, "Pharmacy"),
            listOf("rest", "bench", 5, "Bench"),
        )
    private val rows =
        listOf(
            SampleRow(
                7.439,
                46.948,
                0,
                "Bahnhofplatz WC",
                mapOf(
                    "a" to "Bahnhofplatz 1, 3011 Bern",
                    "f" to "yes",
                    "pr" to "CHF 1.00",
                    "w" to "yes",
                    "tw" to "yes",
                    "e" to 1,
                    "c" to 1,
                    "h" to "24/7",
                ),
            ),
            SampleRow(7.4430, 46.9520, 0, null, mapOf("f" to "no", "k" to "key")),
            SampleRow(7.4400, 46.9490, 1, null),
            SampleRow(7.4402, 46.9491, 2, "A"),
            SampleRow(
                7.4410,
                46.9500,
                3,
                "Apotheke am Bahnhof",
                mapOf("p" to "+41 31 123 45 67", "u" to "https://www.apotheke.example/bern", "s" to 1),
            ),
            SampleRow(7.4411, 46.9501, 4, null),
        )
    private val tile = PlaceTile("3-1-1", GeoBox(7.375, 46.875, 7.5, 47.0), rows.size)

    private fun store(): PlaceStore {
        val assets = MemoryAssets()
        assets["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf(listOf(tile.key, 7.375, 46.875, 7.5, 47.0, rows.size)),
                listOf("OpenStreetMap", "Stadt Bern"),
            )
        assets["public/map-places/${tile.key}.c.json"] = tileJson("v1", rows)
        return PlaceStore(assets)
    }

    @Test
    fun `a tile gives back the rows it was made from`() {
        val decoded = PlaceFiles.rowsOfTile(tileJson("v1", rows), "v1")!!
        assertEquals(rows.size, decoded.size)
        rows.zip(decoded).forEach { (want, got) ->
            assertEquals(want.lon, got.lon, 1e-9)
            assertEquals(want.lat, got.lat, 1e-9)
            assertEquals(want.category, got.category)
            assertEquals(want.name, got.name)
            assertEquals(want.details.keys, got.details.orEmpty().keys)
        }
        assertEquals("CHF 1.00", decoded[0].text("pr"))
        assertTrue(decoded[0].flag("e"))
        assertFalse(decoded[1].flag("e"))
    }

    @Test
    fun `a tile of another build or a broken one is not read`() {
        assertNull(PlaceFiles.rowsOfTile(tileJson("v1", rows), "v2"))
        val broken = JSONObject(tileJson("v1", rows)).also { it.put("c", JSONArray(listOf(0, 99))) }.toString()
        assertNull(PlaceFiles.rowsOfTile(broken, "v1"))
        val shortNames = JSONObject(tileJson("v1", rows)).also { it.put("n", JSONArray(listOf("x"))) }.toString()
        assertNull(PlaceFiles.rowsOfTile(shortNames, "v1"))
    }

    @Test
    fun `the index lists the tiles and the sources`() {
        val index = store().index()!!
        assertEquals("v1", index.version)
        assertEquals(5, index.cats.size)
        assertEquals(PlaceCategory("toilets", "wc", 2, "Public toilet"), index.cats[0])
        assertEquals(listOf("OpenStreetMap", "Stadt Bern"), index.sources)
        assertEquals(1, index.tiles.size)
    }

    @Test
    fun `places come from the tiles in view only`() {
        val s = store()
        assertEquals(6, s.placesIn(GeoBox(7.43, 46.94, 7.45, 46.96)).size)
        assertEquals(0, s.placesIn(GeoBox(8.0, 47.0, 8.1, 47.1)).size)
        assertEquals(1, s.placesIn(GeoBox(7.4385, 46.9475, 7.4398, 46.9485)).size)
    }

    @Test
    fun `a missing index or tile leaves the layer empty instead of failing`() {
        val empty = PlaceStore(MemoryAssets())
        assertNull(empty.index())
        assertEquals(0, empty.placesIn(GeoBox(7.0, 46.0, 8.0, 47.0)).size)
        assertEquals(emptyList<Any>(), Pins.places(empty, setOf("toilets"), 46.95, 7.44, null))
    }

    @Test
    fun `pins show only the groups that are on and never platform signs`() {
        val view = GeoBox(7.43, 46.94, 7.45, 46.96)
        val toilets = Pins.places(store(), setOf("toilets"), 46.949, 7.44, view)
        assertEquals(2, toilets.size)
        assertTrue(toilets.all { it.id.startsWith("pl:toilets:") })
        val all = Pins.places(store(), setOf("toilets", "water", "transit", "health", "rest"), 46.949, 7.44, view)
        assertFalse(all.any { it.icon == "sign" })
        assertTrue(all.any { it.icon == "cross" })
        assertEquals(emptyList<Any>(), Pins.places(store(), emptySet(), 46.949, 7.44, view))
    }

    @Test
    fun `a map too wide for places shows none`() {
        assertEquals(
            emptyList<Any>(),
            Pins.places(store(), setOf("toilets"), 46.95, 7.44, GeoBox(7.0, 46.5, 8.0, 47.5)),
        )
    }

    @Test
    fun `where pins would crowd the higher ranks keep the room`() {
        val a = SampleRow(7.4400, 46.9490, 4, null) // bench, rank 5
        val b = SampleRow(7.44001, 46.94901, 3, "Pharmacy next door") // pharmacy, rank 2
        val assets = MemoryAssets()
        assets["public/map-places/index.json"] = indexJson("v1", cats, listOf(listOf("t", 7.375, 46.875, 7.5, 47.0, 2)))
        assets["public/map-places/t.c.json"] = tileJson("v1", listOf(a, b).sortedBy { it.category })
        val pins =
            Pins.places(PlaceStore(assets), setOf("rest", "health"), 46.949, 7.44, GeoBox(7.43, 46.94, 7.45, 46.96))
        assertEquals(1, pins.size)
        assertEquals("Pharmacy next door", pins[0].name)
    }

    @Test
    fun `a place pin has what the sheet and the map need`() {
        val pins = Pins.places(store(), setOf("toilets"), 46.949, 7.44, GeoBox(7.43, 46.94, 7.45, 46.96))
        val named = pins.first { it.name == "Bahnhofplatz WC" }
        assertEquals(placeId("toilets", 7.439, 46.948), named.id)
        assertEquals("Public toilet · Bahnhofplatz 1, 3011 Bern", named.detail)
        assertEquals("wc", named.icon)
        assertEquals("Public toilet", named.category)
        assertEquals("24/7", named.info.openingHours)
        assertEquals("yes", named.info.wheelchair)
        assertEquals(46.948, named.pos.lat, 1e-6)
        assertEquals(7.439, named.pos.lon, 1e-6)
        val unnamed = pins.first { it.name == "Public toilet" }
        assertEquals("", unnamed.detail)
        assertTrue(named.hasDistM())
    }

    @Test
    fun `place ids go there and back`() {
        val id = placeId("toilets", 7.439, 46.948)
        assertEquals("pl:toilets:7439000:46948000", id)
        assertEquals(PlaceId("toilets", 7.439, 46.948), parsePlaceId(id))
        assertNull(parsePlaceId("ev:abc"))
        assertNull(parsePlaceId("pl:toilets:x:y"))
        assertNull(parsePlaceId("pl:toilets:1"))
        assertEquals("abc", eventIdOf("ev:abc"))
        assertNull(eventIdOf("pl:toilets:1:2"))
    }

    @Test
    fun `a pin finds its place again for the card`() {
        val s = store()
        val found = s.placeAt(7.439, 46.948)!!
        assertEquals("Public toilet", found.category.label)
        assertEquals("Bahnhofplatz WC", found.row.name)
        assertNull(s.placeAt(7.5, 46.9))
    }

    @Test
    fun `the card says what the web card says`() {
        val s = store()
        val card = placeCard(s.placeAt(7.439, 46.948)!!, s.sourceOf(s.placeAt(7.439, 46.948)!!.row))
        assertEquals("Bahnhofplatz WC", card.title)
        assertEquals("Public toilet", card.subtitle)
        assertEquals(
            listOf("Fee CHF 1.00", "Wheelchair accessible", "Wheelchair toilet", "Eurokey", "Baby changing"),
            card.tags,
        )
        assertEquals(listOf("Address", "Open"), card.lines.map { it.label })
        assertEquals("Day and night", card.lines[1].value)
        assertEquals("OpenStreetMap", card.source)

        val key = s.placeAt(7.4430, 46.9520)!!
        val keyCard = placeCard(key, s.sourceOf(key.row))
        assertEquals("Public toilet", keyCard.title)
        assertNull(keyCard.subtitle)
        assertEquals(listOf("Free", "Key needed"), keyCard.tags)

        val pharmacy = s.placeAt(7.4410, 46.9500)!!
        val pharmacyCard = placeCard(pharmacy, s.sourceOf(pharmacy.row))
        assertEquals("tel:+41311234567", pharmacyCard.lines.first { it.label == "Phone" }.link)
        val site = pharmacyCard.lines.first { it.label == "Website" }
        assertEquals("apotheke.example", site.value)
        assertEquals("https://www.apotheke.example/bern", site.link)
        assertEquals("Stadt Bern", pharmacyCard.source)
    }

    @Test
    fun `search understands wc, apotheke and plain words offline`() {
        val s = store()
        assertEquals(
            listOf("Bahnhofplatz WC", "Public toilet"),
            Pins.searchPlaces(s, "wc", 46.949, 7.44).map { it.name }.sortedBy { it != "Bahnhofplatz WC" },
        )
        assertEquals(listOf("Apotheke am Bahnhof"), Pins.searchPlaces(s, "apotheke", 46.949, 7.44).map { it.name })
        assertEquals(listOf("Pharmacy"), Pins.searchPlaces(s, "pharmacy", 46.949, 7.44).map { it.category })
        assertEquals(
            listOf("Bahnhofplatz WC"),
            Pins.searchPlaces(s, "bahnhofplatz toilet", 46.949, 7.44).map { it.name },
        )
        assertTrue(Pins.searchPlaces(s, "trinkwasser", 46.949, 7.44).all { it.category == "Drinking water" })
        assertTrue(Pins.searchPlaces(s, "", 46.949, 7.44).isEmpty())
        assertEquals(listOf("toilet"), Pins.expandQuery("WC"))
        assertEquals(listOf("drinking", "water"), Pins.expandQuery("Trinkwasser"))
    }

    @Test
    fun `the generated catalog has the groups the web has`() {
        val keys = PlaceCatalog.groups.map { it.key }
        assertEquals("events", keys.first())
        assertTrue(keys.containsAll(listOf("toilets", "water", "health", "help", "food", "culture", "business")))
        assertEquals(20, keys.size)
        assertEquals(keys.size, keys.toSet().size)
        for (g in PlaceCatalog.groups) {
            assertNotNull("glyph of ${g.key}", PlaceCatalog.glyphs[g.glyph])
            assertNotNull("colour of ${g.key}", PlaceCatalog.colors[g.color])
        }
        assertEquals(19, placeGroups.size)
    }

    @Test
    fun aVenuesPinKnowsHowManyEventsAreThere() {
        val event = parseEvents(eventsFile(eventJson("e", "sport"))).first()
        val more = mapOf("more event" to "weitere Veranstaltung", "more events" to "weitere Veranstaltungen")
        for (n in 1..3) for (words in listOf(emptyMap(), more)) assertEquals(
            n,
            eventCount(eventPlace(Venue(event.lon, event.lat, List(n) { event }), words = words)),
        )
    }

    @Test
    fun `pin styles come from the group and the kind`() {
        val place = Pins.places(store(), setOf("toilets"), 46.949, 7.44, GeoBox(7.43, 46.94, 7.45, 46.96)).first()
        val style = communityPinStyle(place)!!
        assertEquals(0xFF344D77L, style.fill)
        assertEquals(PlaceCatalog.glyphs["wc"], style.glyph)
        val event = eventPlace(parseEvents(eventsFile(eventJson("e", "sport"))).first())
        val eventStyle = communityPinStyle(event)!!
        assertEquals(EventKind.SPORT.fill, eventStyle.fill)
        assertEquals(EventKind.SPORT.ink, eventStyle.ink)
        assertNull(communityPinStyle(testPlace("st:1")))
        assertTrue(isCommunityPin(place) && isCommunityPin(event) && !isCommunityPin(testPlace("st:1")))
    }

    @Test
    fun `the real Bern tiles load and have toilets near the station`() {
        val root = repoRoot()
        assumeNotNull(root)
        val real = PlaceStore(RepoAssets(root!!))
        val index = real.index()!!
        assertTrue(index.tiles.size > 100)
        val box = GeoBox.around(46.9489, 7.4391, 0.5)
        val found = real.placesIn(box)
        assertTrue("places in the middle of Bern: ${found.size}", found.size > 200)
        val pins = Pins.places(real, setOf("toilets", "water", "health"), 46.9489, 7.4391, box)
        assertTrue(pins.isNotEmpty())
        assertTrue(pins.size <= PLACE_PIN_LIMIT)
        assertTrue("toilets near the station", pins.any { it.id.startsWith("pl:toilets:") })
        val any = real.placeAt(pins[0].pos.lon, pins[0].pos.lat)
        assertNotNull(any)
        assertTrue(Pins.searchPlaces(real, "toilet", 46.9489, 7.4391).isNotEmpty())
    }
}

internal fun testPlace(id: String): kante.v1.Place =
    kante.v1.Place.newBuilder().setId(id).setName("x").setPos(coord(46.9, 7.4)).build()
