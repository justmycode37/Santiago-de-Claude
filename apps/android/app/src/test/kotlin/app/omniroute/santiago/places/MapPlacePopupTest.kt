package app.omniroute.santiago.places

import app.omniroute.santiago.community.AssetSource
import app.omniroute.santiago.community.GeoBox
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.PlaceStore
import app.omniroute.santiago.community.placeId
import app.omniroute.santiago.kante.coord
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test

class MapPlacePopupTest {
    private class CountingMemoryAssets(private val files: Map<String, String>) : AssetSource {
        val opens = AtomicInteger(0)

        override fun open(path: String): InputStream {
            opens.incrementAndGet()
            val text = files[path] ?: throw FileNotFoundException(path)
            return ByteArrayInputStream(text.toByteArray(Charsets.UTF_8))
        }
    }

    private data class RowFixture(
        val lon: Double,
        val lat: Double,
        val cat: Int,
        val name: String?,
        val details: Map<String, Any> = emptyMap(),
    )

    private fun buildIndexJson(
        version: String,
        cats: List<List<Any>>,
        tiles: List<List<Any>>,
        sources: List<String> = listOf("OpenStreetMap", "Stadt Bern"),
    ): String =
        JSONObject()
            .put("version", version)
            .put("about", "fixture")
            .put("sources", JSONArray(sources))
            .put("cats", JSONArray(cats.map { JSONArray(it) }))
            .put("tiles", JSONArray(tiles.map { JSONArray(it) }))
            .toString()

    private fun buildTileJson(version: String, rows: List<RowFixture>): String {
        val x = JSONArray()
        val y = JSONArray()
        val c = JSONArray()
        val n = JSONArray()
        val d = LinkedHashMap<String, Pair<JSONArray, JSONArray>>()
        val lastRow = HashMap<String, Int>()
        var lx = 0L
        var ly = 0L
        var runCat = -1
        var runCount = 0
        fun flush() {
            if (runCount > 0) {
                c.put(runCat)
                c.put(runCount)
            }
        }
        rows.forEachIndexed { i, r ->
            val mx = Math.round(r.lon * 1e6)
            val my = Math.round(r.lat * 1e6)
            x.put(mx - lx)
            y.put(my - ly)
            lx = mx
            ly = my
            if (runCount > 0 && runCat == r.cat) runCount++
            else {
                flush()
                runCat = r.cat
                runCount = 1
            }
            n.put(r.name ?: 0)
            for ((k, v) in r.details) {
                val field = d.getOrPut(k) { JSONArray() to JSONArray() }
                field.first.put(i - (lastRow[k] ?: 0))
                field.second.put(v)
                lastRow[k] = i
            }
        }
        flush()
        val dObj = JSONObject()
        for ((k, v) in d) dObj.put(k, JSONArray().put(v.first).put(v.second))
        return JSONObject().put("v", version).put("x", x).put("y", y).put("c", c).put("n", n).put("d", dObj).toString()
    }

    private val fixtureCats =
        listOf(
            listOf("toilets", "wc", 2, "Public toilet"),
            listOf("rest", "bench", 5, "Bench"),
            listOf("health", "cross", 2, "Pharmacy"),
        )

    private val fixtureRows =
        listOf(
            // Co-located bench BEFORE toilet at exact same coordinate to verify group disambiguation.
            RowFixture(7.4390, 46.9480, 1, null),
            RowFixture(
                lon = 7.4390,
                lat = 46.9480,
                cat = 0,
                name = "Bahnhofplatz WC",
                details =
                    mapOf(
                        "a" to "Bahnhofplatz 1, 3011 Bern",
                        "f" to "yes",
                        "pr" to "CHF 1.00",
                        "w" to "yes",
                        "tw" to "yes",
                        "e" to 1,
                        "c" to 1,
                        "h" to "24/7",
                        "l" to "-1",
                        "d" to "Near platform 1",
                        "o" to "Stadt Bern",
                        "s" to 1,
                    ),
            ),
            RowFixture(
                lon = 7.4430,
                lat = 46.9520,
                cat = 0,
                name = null,
                details =
                    mapOf(
                        "f" to "mixed",
                        "pr" to "CHF 2.00",
                        "tw" to "yes",
                        "k" to "key",
                        "h" to "Mo-Fr 06:00-22:00",
                    ),
            ),
            RowFixture(
                lon = 7.4410,
                lat = 46.9500,
                cat = 2,
                name = "Apotheke am Bahnhof",
                details =
                    mapOf(
                        "w" to "yes",
                        "tw" to "no",
                        "p" to "+41 31 123 45 67",
                        "u" to "https://www.apotheke.example/bern",
                    ),
            ),
        )

    private fun fixtureStore(): Pair<PlaceStore, CountingMemoryAssets> {
        val sorted = fixtureRows.sortedBy { it.cat }
        val assets =
            CountingMemoryAssets(
                mapOf(
                    "public/map-places/index.json" to
                        buildIndexJson(
                            "v1",
                            fixtureCats,
                            listOf(listOf("3-1-1", 7.375, 46.875, 7.5, 47.0, sorted.size)),
                        ),
                    "public/map-places/3-1-1.c.json" to buildTileJson("v1", sorted),
                ),
            )
        return PlaceStore(assets) to assets
    }

    private fun toiletPin(
        lon: Double = 7.4390,
        lat: Double = 46.9480,
        name: String = "Bahnhofplatz WC",
        detail: String = "Public toilet · Bahnhofplatz 1, 3011 Bern",
        hours: String = "24/7",
        wheelchair: String = "yes",
    ): Place =
        Place.newBuilder()
            .setId(placeId("toilets", lon, lat))
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setName(name)
            .setCategory("Public toilet")
            .setDetail(detail)
            .setIcon("wc")
            .setPos(coord(lat, lon))
            .setInfo(
                PoiInfo.newBuilder().setOpeningHours(hours).setWheelchair(wheelchair).build(),
            )
            .build()

    @Test
    fun matchesWebOpenPlaceFieldsForPublicToilet() {
        val (store, _) = fixtureStore()
        val popup = loadMapPlacePopup(store, toiletPin())

        assertTrue(popup.enriched)
        assertEquals("Bahnhofplatz WC", popup.title)
        assertFalse(popup.titleIsKind)
        assertEquals("Public toilet", popup.subtitle)
        assertEquals("toilets", popup.groupKey)
        assertEquals("navy", popup.colorName)
        assertEquals(PlaceCatalog.glyphs["wc"], popup.glyphPath)
        assertEquals(0xFF344D77L, popup.fillArgb)
        assertEquals(0xFFFFFFFFL, popup.inkArgb)
        assertEquals(
            listOf("Fee CHF 1.00", "Wheelchair accessible", "Wheelchair toilet", "Eurokey", "Baby changing"),
            popup.tags.map { it.format { w -> w } },
        )
        assertEquals(listOf("Address", "Open", "Floor", "About", "Run by"), popup.rows.map { it.label })
        assertEquals("Day and night", popup.rows[1].value)
        assertTrue(popup.rows[1].translateValue)
        assertNull(popup.rows[1].openingHoursRaw)
        assertEquals("Stadt Bern", popup.source)
    }

    @Test
    fun unnamedToiletDoesNotRepeatKindAndFormatsMixedFee() {
        val (store, _) = fixtureStore()
        val pin =
            toiletPin(
                lon = 7.4430,
                lat = 46.9520,
                name = "Public toilet",
                detail = "",
                hours = "Mo-Fr 06:00-22:00",
                wheelchair = "",
            )
        val popup = loadMapPlacePopup(store, pin)

        assertEquals("Public toilet", popup.title)
        assertTrue(popup.titleIsKind)
        assertNull(popup.subtitle)
        // tw == "yes" without w says "Wheelchair toilet" once (never duplicates "Wheelchair accessible")
        assertEquals(
            listOf("Partly free", "Wheelchair toilet", "Key needed"),
            popup.tags.map { it.format { w -> w } },
        )
        assertEquals(listOf("Opening hours", "Fee"), popup.rows.map { it.label })
        assertEquals("Mo-Fr 06:00-22:00", popup.rows[0].openingHoursRaw)
        assertEquals("CHF 2.00", popup.rows[1].pricePrefix)
        assertEquals("for some of the toilets", popup.rows[1].value)
        assertEquals("OpenStreetMap", popup.source)
    }

    @Test
    fun disambiguatesCoLocatedToiletFromBenchAtExactSameCoordinates() {
        val (store, _) = fixtureStore()
        val toilet = loadMapPlacePopup(store, toiletPin(lon = 7.4390, lat = 46.9480))
        assertEquals("toilets", toilet.groupKey)
        assertEquals("Bahnhofplatz WC", toilet.title)

        val benchPin =
            Place.newBuilder()
                .setId(placeId("rest", 7.4390, 46.9480))
                .setName("Bench")
                .setCategory("Bench")
                .setIcon("bench")
                .setPos(coord(46.9480, 7.4390))
                .build()
        val bench = loadMapPlacePopup(store, benchPin)
        assertEquals("rest", bench.groupKey)
        assertEquals("sun", bench.colorName)
        assertEquals(0xFFFFD34BL, bench.fillArgb)
        assertEquals(0xFF344D77L, bench.inkArgb)
    }

    @Test
    fun wheelchairAndContactLinksMatchWebSafetyRules() {
        val (store, _) = fixtureStore()
        val pharmacyPin =
            Place.newBuilder()
                .setId(placeId("health", 7.4410, 46.9500))
                .setName("Apotheke am Bahnhof")
                .setCategory("Pharmacy")
                .setIcon("cross")
                .setPos(coord(46.9500, 7.4410))
                .build()
        val popup = loadMapPlacePopup(store, pharmacyPin)

        assertEquals(
            listOf("Wheelchair accessible", "No wheelchair toilet"),
            popup.tags.map { it.format { w -> w } },
        )
        val phone = popup.rows.first { it.label == "Phone" }
        assertEquals("+41 31 123 45 67", phone.value)
        assertEquals("tel:+41311234567", phone.link)
        val site = popup.rows.first { it.label == "Website" }
        assertEquals("apotheke.example", site.value)
        assertEquals("https://www.apotheke.example/bern", site.link)
    }

    @Test
    fun coldTapHasImmediateZeroIoPreviewAndWarmTapIsZeroIoEnriched() {
        val (store, assets) = fixtureStore()
        val pin = toiletPin()

        // Cold: cachedMapPlacePopup performs zero asset opens and returns null immediately.
        assertNull(cachedMapPlacePopup(store, pin))
        assertEquals(0, assets.opens.get())

        // Cold Frame-0 preview uses only the tapped Place protobuf (zero I/O).
        val preview = mapPlacePopupFromPin(pin)
        assertFalse(preview.enriched)
        assertEquals(0, assets.opens.get())
        assertEquals("Bahnhofplatz WC", preview.title)
        assertEquals("Public toilet", preview.subtitle)
        assertEquals(PlaceCatalog.glyphs["wc"], preview.glyphPath)
        assertEquals(listOf("Wheelchair accessible"), preview.tags.map { it.format { w -> w } })
        assertEquals(listOf("Address", "Open"), preview.rows.map { it.label })
        assertEquals("Day and night", preview.rows[1].value)

        // Background load reads index + tile once.
        val loaded = loadMapPlacePopup(store, pin)
        assertTrue(loaded.enriched)
        val opensAfterCold = assets.opens.get()
        assertEquals(2, opensAfterCold)

        // Warm tap: cachedMapPlacePopup returns full enriched popup with zero additional I/O!
        val warm = cachedMapPlacePopup(store, pin)
        assertNotNull(warm)
        assertTrue(warm!!.enriched)
        assertEquals(opensAfterCold, assets.opens.get())
        assertEquals(loaded, warm)
    }

    @Test
    fun recognizesBundledMapPlacesOnly() {
        assertTrue(isBundledMapPlace(toiletPin()))
        val poi = Place.newBuilder().setId("poi:123").setName("Café").build()
        assertFalse(isBundledMapPlace(poi))
        val event = Place.newBuilder().setId("ev:abc").setName("Event").build()
        assertFalse(isBundledMapPlace(event))
    }

    @Test
    fun realBernAndZurichTilesWarmLookupIsSubMillisecond() {
        var dir: File? = File("").absoluteFile
        var root: File? = null
        repeat(5) {
            if (root == null && dir != null && File(dir, "data/map-places/index.json").isFile) root = dir
            dir = dir?.parentFile
        }
        assumeNotNull(root)

        val store =
            PlaceStore(AssetSource { path -> File(root!!, "data/" + path.removePrefix("public/")).inputStream() })
        val bernBox = GeoBox.around(46.9489, 7.4391, 0.5)
        val toilet = store.placesIn(bernBox).firstOrNull { it.category.group == "toilets" }
        assertNotNull("Expected at least one toilet in central Bern", toilet)

        val pin =
            Place.newBuilder()
                .setId(placeId(toilet!!.category.group, toilet.row.lon, toilet.row.lat))
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setName(toilet.row.name ?: toilet.category.label)
                .setCategory(toilet.category.label)
                .setIcon(toilet.category.glyph)
                .setPos(coord(toilet.row.lat, toilet.row.lon))
                .build()

        // Warm up JIT slightly, then measure 100 warm lookups & 100 cold previews.
        repeat(10) {
            assertNotNull(cachedMapPlacePopup(store, pin))
            mapPlacePopupFromPin(pin)
        }
        // (the fastest one: a busy computer makes some of them slow, not all)
        var warmNs = Long.MAX_VALUE
        repeat(100) {
            val startNs = System.nanoTime()
            val res = cachedMapPlacePopup(store, pin)
            warmNs = minOf(warmNs, System.nanoTime() - startNs)
            assertNotNull(res)
            assertTrue(res!!.enriched)
        }
        val warmMs = warmNs / 1e6

        var coldPreviewNs = Long.MAX_VALUE
        repeat(100) {
            val startNs = System.nanoTime()
            val preview = mapPlacePopupFromPin(pin)
            coldPreviewNs = minOf(coldPreviewNs, System.nanoTime() - startNs)
            assertFalse(preview.enriched)
        }
        val coldPreviewMs = coldPreviewNs / 1e6

        // Both must be comfortably well under a single 120 Hz frame (8.33 ms on S25 Ultra).
        assertTrue("Warm cachedMapPlacePopup too slow: ${warmMs} ms", warmMs < 2.0)
        assertTrue("Cold mapPlacePopupFromPin too slow: ${coldPreviewMs} ms", coldPreviewMs < 1.0)
    }

    @Test
    fun wrongGroupAtExistingCoordinateFailsLookupAndFallsBackToPin() {
        val (store, assets) = fixtureStore()
        // Warm tile 3-1-1, which has a toilet & bench at (7.4390, 46.9480) but NO drinking water.
        assertNotNull(loadMapPlacePopup(store, toiletPin(lon = 7.4390, lat = 46.9480)))
        val opensAfterWarm = assets.opens.get()

        val wrongGroupPin =
            Place.newBuilder()
                .setId(placeId("water", 7.4390, 46.9480))
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setName("Bahnhofplatz WC")
                .setCategory("Drinking water")
                .setIcon("drop")
                .setPos(coord(46.9480, 7.4390))
                .build()

        // Must NOT return the co-located toilet or bench; cached returns null, load falls back to pin preview.
        assertNull(cachedMapPlacePopup(store, wrongGroupPin))
        assertEquals(opensAfterWarm, assets.opens.get())

        val fallback = loadMapPlacePopup(store, wrongGroupPin)
        assertFalse(fallback.enriched)
        assertEquals("water", fallback.groupKey)
        assertEquals("Drinking water", fallback.subtitle)
    }

    @Test
    fun disambiguatesSameGroupCoLocatedAndDuplicateNamePins() {
        val rows =
            listOf(
                RowFixture(7.4390, 46.9480, 0, "West WC", mapOf("a" to "West entrance", "f" to "no")),
                RowFixture(
                    7.4390,
                    46.9480,
                    0,
                    "East WC",
                    mapOf("a" to "East entrance", "f" to "yes", "pr" to "CHF 1.00"),
                ),
                // Duplicate name at a different coordinate in the same tile.
                RowFixture(7.4420, 46.9510, 0, "East WC", mapOf("a" to "North plaza", "f" to "no")),
            )
        val assets =
            CountingMemoryAssets(
                mapOf(
                    "public/map-places/index.json" to
                        buildIndexJson(
                            "v1",
                            fixtureCats,
                            listOf(listOf("3-1-1", 7.375, 46.875, 7.5, 47.0, rows.size)),
                        ),
                    "public/map-places/3-1-1.c.json" to buildTileJson("v1", rows),
                ),
            )
        val store = PlaceStore(assets)

        val eastPin = toiletPin(lon = 7.4390, lat = 46.9480, name = "East WC")
        val westPin = toiletPin(lon = 7.4390, lat = 46.9480, name = "West WC")
        val dupEastPin = toiletPin(lon = 7.4420, lat = 46.9510, name = "East WC")

        val east = loadMapPlacePopup(store, eastPin)
        assertEquals("East WC", east.title)
        assertEquals("East entrance", east.rows.first { it.label == "Address" }.value)

        val opensAfterLoad = assets.opens.get()
        val west = cachedMapPlacePopup(store, westPin)
        assertNotNull(west)
        assertEquals("West WC", west!!.title)
        assertEquals("West entrance", west.rows.first { it.label == "Address" }.value)

        val dupEast = cachedMapPlacePopup(store, dupEastPin)
        assertNotNull(dupEast)
        assertEquals("North plaza", dupEast!!.rows.first { it.label == "Address" }.value)
        assertEquals(opensAfterLoad, assets.opens.get())
    }

    @Test
    fun realBernDenseTileResolvesCoLocatedPopupsWithZeroIo() {
        var dir: File? = File("").absoluteFile
        var root: File? = null
        repeat(5) {
            if (root == null && dir != null && File(dir, "data/map-places/index.json").isFile) root = dir
            dir = dir?.parentFile
        }
        assumeNotNull(root)
        val bernFile = File(root!!, "data/map-places/6-476-3004.c.json")
        assumeNotNull(if (bernFile.isFile) bernFile else null)

        val opens = AtomicInteger(0)
        val store =
            PlaceStore(
                AssetSource { path ->
                    opens.incrementAndGet()
                    File(root!!, "data/" + path.removePrefix("public/")).inputStream()
                },
            )
        val idx = store.index()!!
        val rows = store.tile("6-476-3004")!!
        val opensAfterWarm = opens.get()

        val coLocatedSpot =
            rows
                .groupBy { Math.round(it.lon * 1e6) to Math.round(it.lat * 1e6) }
                .values
                .firstOrNull { spot -> spot.map { idx.cats[it.category].group }.toSet().size > 1 }
        assertNotNull("Expected a multi-group co-located spot in central Bern tile 6-476-3004", coLocatedSpot)

        for (row in coLocatedSpot!!) {
            val cat = idx.cats[row.category]
            val pin =
                Place.newBuilder()
                    .setId(placeId(cat.group, row.lon, row.lat))
                    .setKind(PlaceKind.PLACE_KIND_POI)
                    .setName(row.name ?: cat.label)
                    .setCategory(cat.label)
                    .setIcon(cat.glyph)
                    .setPos(coord(row.lat, row.lon))
                    .build()
            val popup = cachedMapPlacePopup(store, pin)
            assertNotNull("Expected warm popup for ${cat.group} '${row.name}'", popup)
            assertTrue(popup!!.enriched)
            assertEquals(cat.group, popup.groupKey)
            assertEquals(row.name ?: cat.label, popup.title)
        }
        assertEquals("Warm Bern co-located lookups must do zero I/O", opensAfterWarm, opens.get())
    }
}
