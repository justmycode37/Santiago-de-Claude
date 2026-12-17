package app.omniroute.santiago.search

import android.content.Context
import android.content.ContextWrapper
import androidx.compose.ui.graphics.vector.PathParser
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.folded
import java.nio.ByteBuffer
import java.time.LocalDateTime
import kante.v1.BBox
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PoiInfo
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sun.misc.Unsafe

class SearchParityTest {

    @Test
    fun foldFastMatchesStorageFoldedAcrossMultilingualInputs() {
        val samples = listOf(
            "",
            "   ",
            "bern",
            "  Bern   HB  ",
            "Zürich, Bellevue",
            "Bahnhofstraße 12",
            "Cafés près de la gare",
            "farmacia più vicina",
            "Öffentliches WC · Bärenplatz",
            "Randonnée & Hôtel",
            "8001\tZürich\nSchweiz",
        )
        for (sample in samples) {
            assertEquals("Mismatch for <$sample>", folded(sample), foldFast(sample))
        }
        assertEquals(listOf("zurich", "bellevue", "12"), tokenizeWords("Zürich, Bellevue · 12!"))
        assertTrue(tokenizeWords("   ...   ").isEmpty())
    }

    @Test
    fun publicToiletsMatchMultilingualQueriesAndRankNamedAheadOfUnnamed() {
        val categories = listOf(
            Category("Toilets", listOf("toilet", "toilets", "wc", "toilette"), listOf("amenity:toilets")),
            Category("Pharmacies", listOf("pharmacy", "apotheke"), listOf("amenity:pharmacy")),
        )
        for (query in listOf(
            "public toilet",
            "public toilets",
            "öffentliches WC",
            "öffentliche Toiletten",
            "toilettes publiques",
            "wc pubblico",
            "bagni pubblici",
            "closest public toilet",
            "WC open now",
        )) {
            assertEquals("Expected Toilets for <$query>", "Toilets", matchCategory(categories, query)?.label)
        }

        fun toilet(id: String, name: String, dist: Int) = Place.newBuilder()
            .setId(id)
            .setName(name)
            .setCategory("Toilets")
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setPos(coord(47.3769, 8.5417))
            .setDistM(dist)
            .build()

        val unnamedClose = toilet("p:1", "Toilets", dist = 55)
        val operatorUnnamed = toilet("p:2", "Toilets (Stadt Zürich)", dist = 70)
        val namedNearby = toilet("p:3", "WC Bürkliplatz", dist = 190)
        val unnamedFar = toilet("p:4", "Toilets", dist = 420)

        val ranked = bestFirst(listOf(unnamedClose, operatorUnnamed, namedNearby, unnamedFar))
        // Named toilet at 190m beats unnamed "Toilets" at 55m (+250m penalty = 305m) and "Toilets (...)" at 70m (+250m = 320m)
        assertEquals(listOf("WC Bürkliplatz", "Toilets", "Toilets (Stadt Zürich)", "Toilets"), ranked.map { it.name })
    }

    @Test
    fun openNowQueriesSplitAndFilterClosedPlacesOut() {
        assertEquals("pharmacy" to true, splitOpenNow("pharmacy open now"))
        assertEquals("apotheke" to true, splitOpenNow("Apotheke jetzt offen"))
        assertEquals("apotheke" to true, splitOpenNow("Apotheke jetzt geöffnet"))
        assertEquals("pharmacie" to true, splitOpenNow("pharmacie ouvert maintenant"))
        assertEquals("farmacia" to true, splitOpenNow("farmacia aperto ora"))
        assertEquals("Bern" to false, splitOpenNow("Bern"))

        fun poi(name: String, hours: String?) = Place.newBuilder()
            .setId("p:$name")
            .setName(name)
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setPos(coord(46.948, 7.447))
            .apply {
                if (hours != null) info = PoiInfo.newBuilder().setOpeningHours(hours).build()
            }
            .build()

        val closed = poi("Closed Shop", "Mo-Fr 08:00-12:00")
        val unknown = poi("Unknown Hours", null)
        val open = poi("Open Pharmacy", "Mo-Su 07:00-22:00")
        // Wednesday 14:30
        val wedAfternoon = LocalDateTime.of(2026, 12, 16, 14, 30)
        assertEquals(listOf("Open Pharmacy", "Unknown Hours"), filterOpenFirst(listOf(closed, unknown, open), wedAfternoon).map { it.name })
    }

    @Test
    fun isPlaceDestinationMatchesWebPlaceResultRules() {
        fun buildPlace(
            id: String = "poi:1",
            name: String = "Café Odeon",
            kind: PlaceKind = PlaceKind.PLACE_KIND_POI,
            icon: String = "cafe",
            category: String = "Café",
            detail: String = "Café · Limmatquai 2",
        ): Place = Place.newBuilder()
            .setId(id)
            .setName(name)
            .setKind(kind)
            .setIcon(icon)
            .setCategory(category)
            .setDetail(detail)
            .setPos(coord(47.367, 8.545))
            .build()

        assertTrue(isPlaceDestination(buildPlace()))
        assertTrue(isPlaceDestination(buildPlace(id = "pl:toilet:8.54:47.37", icon = "toilets", category = "Public toilet")))
        assertTrue(isPlaceDestination(buildPlace(id = "ev:123", icon = "star", category = "Event")))

        assertFalse(isPlaceDestination(buildPlace(id = "st:8503000", kind = PlaceKind.PLACE_KIND_STATION, icon = "station")))
        assertFalse(isPlaceDestination(buildPlace(kind = PlaceKind.PLACE_KIND_ADDRESS, icon = "address")))
        assertFalse(isPlaceDestination(buildPlace(kind = PlaceKind.PLACE_KIND_COORD, icon = "pin")))
        assertFalse(isPlaceDestination(buildPlace(id = "swisstopo:1", icon = "pin")))
        assertFalse(isPlaceDestination(buildPlace(icon = "city", category = "", detail = "City · Zürich")))
        assertFalse(isPlaceDestination(buildPlace(icon = "village", category = "", detail = "Village · 6390")))
        assertFalse(isPlaceDestination(buildPlace(icon = "mountain", category = "", detail = "Peak · 3970 m")))
        assertFalse(isPlaceDestination(buildPlace(icon = "water", category = "", detail = "Lake")))
        assertFalse(isPlaceDestination(buildPlace(icon = "postcode", category = "Postcode", detail = "Postcode 8001")))
    }

    @Test
    fun allWebGlyphSvgPathsParseCleanly() {
        assertTrue(SearchGlyphs.ALL_CONSTANTS.size >= 55)
        for (svg in SearchGlyphs.ALL_CONSTANTS) {
            val nodes = PathParser().parsePathString(svg).toNodes()
            assertTrue("Expected non-empty PathNodes for <$svg>", nodes.isNotEmpty())
        }
        for ((key, svg) in PlaceCatalog.glyphs) {
            val nodes = PathParser().parsePathString(svg).toNodes()
            assertTrue("Expected non-empty PathNodes for catalog glyph <$key>", nodes.isNotEmpty())
        }
    }

    @Test
    fun preparePlaceRowsFormatsStationsAddressesAndPoisWithWebColorsAndOpenState() {
        val light = searchPalette(dark = false)
        val dark = searchPalette(dark = true)

        val station = Place.newBuilder()
            .setId("st:8507000")
            .setName("Bern")
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .addModes(Mode.MODE_TRAM)
            .setDistM(240)
            .setPos(coord(46.9488, 7.4391))
            .build()

        val restaurant = Place.newBuilder()
            .setId("poi:zeughaus")
            .setName("Zeughauskeller")
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setIcon("restaurant")
            .setCategory("Restaurant")
            .setDetail("Restaurant · Bahnhofstrasse 28A")
            .setDistM(184)
            .setPos(coord(47.3721, 8.5395))
            .setInfo(PoiInfo.newBuilder().setCuisine("Swiss, Grill").setOpeningHours("Mo-Su 11:30-23:00").build())
            .build()

        val toilet = Place.newBuilder()
            .setId("poi:wc1")
            .setName("ZüriWC Paradeplatz")
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setIcon("toilets")
            .setCategory("Public toilet")
            .setDetail("Public toilet · Paradeplatz")
            .setDistM(92)
            .setPos(coord(47.3697, 8.5389))
            .build()

        val address = Place.newBuilder()
            .setId("addr:kram12")
            .setName("Kramgasse 12")
            .setKind(PlaceKind.PLACE_KIND_ADDRESS)
            .setIcon("address")
            .setDetail("3011 Bern")
            .setDistM(120)
            .setPos(coord(46.9479, 7.4513))
            .build()

        val saved = listOf(SavedPlace("fav1", restaurant, "fav", "Zeughaus", 1_000L))
        val noon = LocalDateTime.of(2026, 12, 16, 12, 30)

        val lightRows = preparePlaceRows("res", listOf(station, restaurant, toilet, address), saved, "en", light, noon)
        assertEquals(4, lightRows.size)

        val stRow = lightRows[0]
        assertTrue(stRow.isStation)
        assertFalse(stRow.isPlaceDest)
        assertEquals(0xFF344D77L, stRow.badge.fill)
        assertEquals(SearchGlyphs.TRAIN, stRow.badge.path)
        assertEquals("Train, Tram", stRow.subtitleText)
        assertEquals("240 m", stRow.distanceText)

        val restRow = lightRows[1]
        assertFalse(restRow.isStation)
        assertTrue(restRow.isPlaceDest)
        assertEquals(0xFFFF7241L, restRow.badge.fill)
        assertEquals(SearchGlyphs.FOOD, restRow.badge.path)
        assertEquals("Restaurant, Swiss", restRow.kindLine)
        assertEquals("Bahnhofstrasse 28A", restRow.addressText)
        assertEquals("180 m", restRow.distanceText)
        assertEquals(true, restRow.openState?.open)
        assertEquals("fav", restRow.savedRole)

        val wcLight = lightRows[2]
        assertEquals(0xFF344D77L, wcLight.badge.fill)
        assertEquals(SearchGlyphs.TOILET, wcLight.badge.path)

        val darkRows = preparePlaceRows("res", listOf(toilet), emptyList(), "de", dark, noon)
        // Dark mode lifts --navy to #4A6AA3 for contrast on dark surfaces, matching index.html
        assertEquals(0xFF4A6AA3L, darkRows[0].badge.fill)

        val addrRow = lightRows[3]
        assertFalse(addrRow.isPlaceDest)
        assertEquals(0xFFFF7241L, addrRow.badge.fill)
        assertEquals(SearchGlyphs.PIN, addrRow.badge.path)
        assertEquals("3011 Bern · 120 m", addrRow.subtitleText)
    }

    @Test
    fun lookupRunsOffCallerThreadCapsToiletsCategoryAndSupportsSyntheticMapList() = runBlocking {
        val callerThread = Thread.currentThread().name
        var workerThread = callerThread
        val capturedRequests = mutableListOf<SearchRequest>()

        val http = OkHttpClient.Builder().addInterceptor { chain ->
            workerThread = Thread.currentThread().name
            val bodyBuffer = Buffer()
            chain.request().body!!.writeTo(bodyBuffer)
            val reqBytes = bodyBuffer.readByteArray()
            // Skip 5-byte gRPC-Web request frame header
            val searchReq = SearchRequest.parseFrom(reqBytes.copyOfRange(5, reqBytes.size))
            capturedRequests += searchReq

            val items = if (searchReq.tagsCount > 0) {
                (1..42).map { i ->
                    Place.newBuilder()
                        .setId("wc:$i")
                        .setName(if (i == 9) "ZüriWC Bahnhofplatz" else "Toilets")
                        .setCategory("Toilets")
                        .setIcon("toilets")
                        .setKind(PlaceKind.PLACE_KIND_POI)
                        .setDistM(40 + i * 12)
                        .setPos(coord(47.3769 + i * 0.0001, 8.5417))
                        .build()
                }
            } else {
                listOf(
                    Place.newBuilder()
                        .setId("st:1")
                        .setName("Migros Limmatplatz")
                        .setKind(PlaceKind.PLACE_KIND_STATION)
                        .setPos(coord(47.38, 8.53))
                        .build(),
                    Place.newBuilder()
                        .setId("poi:m1")
                        .setName("Migros")
                        .setCategory("Supermarket")
                        .setIcon("grocery")
                        .setKind(PlaceKind.PLACE_KIND_POI)
                        .setPos(coord(47.377, 8.541))
                        .build(),
                    Place.newBuilder()
                        .setId("poi:m2")
                        .setName("Migros City")
                        .setCategory("Supermarket")
                        .setIcon("grocery")
                        .setKind(PlaceKind.PLACE_KIND_POI)
                        .setPos(coord(47.375, 8.538))
                        .build(),
                )
            }

            val payload = SearchResponse.newBuilder().addAllResults(items).build().toByteArray()
            val trailer = "grpc-status: 0\r\n".toByteArray(Charsets.US_ASCII)
            val framed = ByteBuffer.allocate(5 + payload.size + 5 + trailer.size)
                .put(0.toByte()).putInt(payload.size).put(payload)
                .put(0x80.toByte()).putInt(trailer.size).put(trailer)
                .array()

            Response.Builder()
                .request(chain.request())
                .protocol(Protocol.HTTP_1_1)
                .code(200)
                .message("OK")
                .header("Content-Type", "application/grpc-web+proto")
                .body(framed.toResponseBody("application/grpc-web+proto".toMediaType()))
                .build()
        }.build()

        val client = KanteClient("https://example.invalid", http)
        val dummyContext = allocateUninitializedContext()
        val center = coord(47.3769, 8.5417)
        val toilets = Category("Toilets", listOf("toilet", "wc"), listOf("amenity:toilets"))

        val catResult = lookup(client, dummyContext, "", center, category = toilets)
        assertNotEquals("lookup must not block caller thread", callerThread, workerThread)
        assertEquals(24, catResult.items.size)
        assertEquals("ZüriWC Bahnhofplatz", catResult.items.first().name)
        assertNotNull(catResult.category)

        val area = BBox.newBuilder().setSouthWest(coord(47.35, 8.50)).setNorthEast(coord(47.40, 8.58)).build()
        val areaResult = lookup(client, dummyContext, "", center, category = toilets, area = area)
        assertEquals(35, areaResult.items.size)

        // Synthetic "See N places on the map" category (empty tags) queries by name and keeps only POI destinations.
        val synthetic = Category("“Migros”", listOf("Migros"), emptyList())
        val mapListResult = lookup(client, dummyContext, "", center, category = synthetic)
        assertEquals("Migros", capturedRequests.last().q)
        assertEquals(listOf("Migros", "Migros City"), mapListResult.items.map { it.name })
    }

    private fun allocateUninitializedContext(): Context {
        val field = Unsafe::class.java.getDeclaredField("theUnsafe").apply { isAccessible = true }
        val unsafe = field.get(null) as Unsafe
        return unsafe.allocateInstance(ContextWrapper::class.java) as Context
    }
}
