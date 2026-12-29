package app.omniroute.santiago.search

import android.content.Context
import android.content.ContextWrapper
import androidx.compose.ui.graphics.vector.PathParser
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.folded
import java.nio.ByteBuffer
import java.time.LocalDateTime
import kante.v1.BBox
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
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
import org.junit.Rule
import org.junit.Test
import sun.misc.Unsafe

class SearchParityTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun foldFastMatchesStorageFoldedAcrossMultilingualInputs() {
        val samples =
            listOf(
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
        val categories =
            listOf(
                Category("Toilets", listOf("toilet", "toilets", "wc", "toilette"), listOf("amenity:toilets")),
                Category("Pharmacies", listOf("pharmacy", "apotheke"), listOf("amenity:pharmacy")),
            )
        for (query in
            listOf(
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

        fun toilet(id: String, name: String, dist: Int) =
            Place.newBuilder()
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
        // Named toilet at 190m beats unnamed "Toilets" at 55m (+250m penalty = 305m) and "Toilets (...)" at 70m (+250m
        // = 320m)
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

        fun poi(name: String, hours: String?) =
            Place.newBuilder()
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
        assertEquals(
            listOf("Open Pharmacy", "Unknown Hours"),
            filterOpenFirst(listOf(closed, unknown, open), wedAfternoon).map { it.name },
        )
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
        ): Place =
            Place.newBuilder()
                .setId(id)
                .setName(name)
                .setKind(kind)
                .setIcon(icon)
                .setCategory(category)
                .setDetail(detail)
                .setPos(coord(47.367, 8.545))
                .build()

        assertTrue(isPlaceDestination(buildPlace()))
        assertTrue(
            isPlaceDestination(buildPlace(id = "pl:toilet:8.54:47.37", icon = "toilets", category = "Public toilet")),
        )
        assertTrue(isPlaceDestination(buildPlace(id = "ev:123", icon = "star", category = "Event")))

        assertFalse(
            isPlaceDestination(buildPlace(id = "st:8503000", kind = PlaceKind.PLACE_KIND_STATION, icon = "station")),
        )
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

        val station =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_RAIL)
                .addModes(Mode.MODE_TRAM)
                .setDistM(240)
                .setPos(coord(46.9488, 7.4391))
                .build()

        val restaurant =
            Place.newBuilder()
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

        val toilet =
            Place.newBuilder()
                .setId("poi:wc1")
                .setName("ZüriWC Paradeplatz")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setIcon("toilets")
                .setCategory("Public toilet")
                .setDetail("Public toilet · Paradeplatz")
                .setDistM(92)
                .setPos(coord(47.3697, 8.5389))
                .build()

        val address =
            Place.newBuilder()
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

        val http =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    workerThread = Thread.currentThread().name
                    val bodyBuffer = Buffer()
                    chain.request().body!!.writeTo(bodyBuffer)
                    val reqBytes = bodyBuffer.readByteArray()
                    // Skip 5-byte gRPC-Web request frame header
                    val searchReq = SearchRequest.parseFrom(reqBytes.copyOfRange(5, reqBytes.size))
                    capturedRequests += searchReq

                    val items =
                        if (searchReq.tagsCount > 0) {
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
                            (1..24).map { n ->
                                Place.newBuilder()
                                    .setId("poi:far$n")
                                    .setName("Migros $n")
                                    .setProminence(100)
                                    .setKind(PlaceKind.PLACE_KIND_POI)
                                    .setPos(coord(47.4 + n * 0.001, 8.52))
                                    .build()
                            } +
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
                    val framed =
                        ByteBuffer.allocate(5 + payload.size + 5 + trailer.size)
                            .put(0.toByte())
                            .putInt(payload.size)
                            .put(payload)
                            .put(0x80.toByte())
                            .putInt(trailer.size)
                            .put(trailer)
                            .array()

                    Response.Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .header("Content-Type", "application/grpc-web+proto")
                        .body(framed.toResponseBody("application/grpc-web+proto".toMediaType()))
                        .build()
                }
                .build()

        val client = KanteClient("https://example.invalid", http)
        val dummyContext = allocateUninitializedContext()
        val center = coord(47.3769, 8.5417)
        val toilets = Category("Toilets", listOf("toilet", "wc"), listOf("amenity:toilets"))

        val catResult = lookup(client, dummyContext, "", center, category = toilets, publicMap = center)
        assertNotEquals("lookup must not block caller thread", callerThread, workerThread)
        assertEquals(24, catResult.items.size)
        assertEquals("ZüriWC Bahnhofplatz", catResult.items.first().name)
        assertNotNull(catResult.category)

        val area = BBox.newBuilder().setSouthWest(coord(47.35, 8.50)).setNorthEast(coord(47.40, 8.58)).build()
        val areaResult = lookup(client, dummyContext, "", center, category = toilets, area = area, publicMap = center)
        assertEquals(35, areaResult.items.size)
        assertEquals(area, capturedRequests.last().within)

        val sent = capturedRequests.size
        lookup(client, dummyContext, "", center, category = toilets, area = area, here = center, publicMap = center)
        lookup(client, dummyContext, "", center, category = toilets, area = area)
        assertEquals("GPS and private viewports must stay local", sent, capturedRequests.size)

        // Synthetic "See N places on the map" category (empty tags) queries by name and keeps only POI destinations.
        val synthetic = Category("“Migros”", listOf("Migros"), emptyList())
        val mapListResult = lookup(client, dummyContext, "", center, category = synthetic, here = center)
        assertFalse(capturedRequests.last().hasNear())
        assertFalse(capturedRequests.last().hasWithin())
        assertEquals("Migros", capturedRequests.last().q)
        assertEquals(24, mapListResult.items.size)
        assertEquals(listOf("Migros", "Migros City"), mapListResult.items.take(2).map { it.name })
    }

    @Test
    fun unnamedFallbackNamesLocalizeWithoutDuplicatingKindOrChangingActualNames() {
        val light = searchPalette(dark = false)
        val noon = LocalDateTime.of(2026, 12, 16, 12, 30)

        val unnamedWc =
            Place.newBuilder()
                .setId("poi:wc1")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setDetail("Toilets · Rue de la Gare 4")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(80)
                .setPos(coord(46.517, 6.629))
                .build()

        val operatorWc =
            Place.newBuilder()
                .setId("poi:wc2")
                .setName("Toilets (Stadt Zürich)")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setDetail("Toilets · Bahnhofplatz")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(70)
                .setPos(coord(47.377, 8.540))
                .build()

        val netteWc =
            Place.newBuilder()
                .setId("pl:toilets:1")
                .setName("Public toilet (Nette Toilette)")
                .setCategory("Public toilet (Nette Toilette)")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(110)
                .setPos(coord(46.948, 7.447))
                .build()

        val unnamedAtm =
            Place.newBuilder()
                .setId("poi:atm1")
                .setName("Cash machine (UBS)")
                .setCategory("Cash machine")
                .setIcon("bank")
                .setDetail("Cash machine · Marktgasse 10")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(140)
                .setPos(coord(46.948, 7.448))
                .build()

        val blankNameWc =
            Place.newBuilder()
                .setId("poi:wc3")
                .setName("")
                .setCategory("Public toilet")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(50)
                .setPos(coord(46.949, 7.449))
                .build()

        val namedWc =
            Place.newBuilder()
                .setId("poi:wc4")
                .setName("WC Bürkliplatz")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setDetail("Toilets · Bürkliplatz")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(190)
                .setPos(coord(47.366, 8.541))
                .build()

        // Actual venue whose proper name happens to be a known kind word for a different category must stay untouched.
        val parkRestaurant =
            Place.newBuilder()
                .setId("poi:rest1")
                .setName("Park")
                .setCategory("Restaurant")
                .setIcon("restaurant")
                .setDetail("Restaurant · Seestrasse 2")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(210)
                .setPos(coord(47.365, 8.532))
                .build()

        val modelessStation =
            Place.newBuilder()
                .setId("st:8500001")
                .setName("Bern, Zytglogge")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setDistM(95)
                .setPos(coord(46.948, 7.448))
                .build()

        val singleKindLake =
            Place.newBuilder()
                .setId("swisstopo:gaz:1")
                .setName("Lac de Thoune")
                .setDetail("Lake")
                .setIcon("water")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(46.70, 7.72))
                .build()

        val frRows =
            preparePlaceRows(
                "res",
                listOf(
                    unnamedWc,
                    operatorWc,
                    netteWc,
                    unnamedAtm,
                    blankNameWc,
                    namedWc,
                    parkRestaurant,
                    modelessStation,
                    singleKindLake,
                ),
                emptyList(),
                "fr",
                light,
                noon,
            )

        // Unnamed WC: localized French title, NO English "Toilets", NO repeated "Toilettes", distance & address
        // preserved.
        assertEquals("Toilettes", frRows[0].titleText)
        assertEquals("80 m · Rue de la Gare 4", frRows[0].subtitleText)
        assertEquals("", frRows[0].kindLine)
        assertEquals("Rue de la Gare 4", frRows[0].addressText)
        assertEquals("Toilets", unnamedWc.name) // underlying protobuf stays immutable

        // Operator-suffixed unnamed WC: prefix localized, operator verbatim, kind not repeated.
        assertEquals("Toilettes (Stadt Zürich)", frRows[1].titleText)
        assertEquals("70 m · Bahnhofplatz", frRows[1].subtitleText)
        assertEquals("", frRows[1].kindLine)

        // Nette Toilette exact localized kind.
        assertEquals("Toilettes publiques (Nette Toilette)", frRows[2].titleText)
        assertEquals("", frRows[2].kindLine)

        // ATM operator fallback.
        assertEquals("Bancomat (UBS)", frRows[3].titleText)
        assertEquals("140 m · Marktgasse 10", frRows[3].subtitleText)

        // Blank name falls back to localized kind.
        assertEquals("Toilettes publiques", frRows[4].titleText)
        assertEquals("50 m", frRows[4].subtitleText)

        // Actual names stay untouched, with localized kind shown in subtitle & kindLine.
        assertEquals("WC Bürkliplatz", frRows[5].titleText)
        assertEquals("Toilettes · 190 m · Bürkliplatz", frRows[5].subtitleText)
        assertEquals("Toilettes", frRows[5].kindLine)

        assertEquals("Park", frRows[6].titleText)
        assertEquals("Restaurant · 210 m · Seestrasse 2", frRows[6].subtitleText)

        // Station without modes falls back to localized "Stop".
        assertEquals("Bern, Zytglogge", frRows[7].titleText)
        assertEquals("Arrêt", frRows[7].subtitleText)

        // Single-part gazetteer kind localizes cleanly.
        assertEquals("Lac de Thoune", frRows[8].titleText)
        assertEquals("Lac", frRows[8].subtitleText)

        // German & Italian localization checks for unnamed WC.
        assertEquals("Toiletten", localizedPlaceTitle(unnamedWc, "de"))
        assertEquals("Servizi igienici", localizedPlaceTitle(unnamedWc, "it"))
        assertEquals("Toilets", localizedPlaceTitle(unnamedWc, "en"))
        assertEquals("Rue de la Gare 4", localizedPlaceSubtitle(unnamedWc, "Toilettes", "fr"))
    }

    @Test
    fun crossSourceDeduplicationRemovesDuplicatesWhilePreservingDistinctSameSourcePlaces() {
        val kanteWc1 =
            Place.newBuilder()
                .setId("poi:wc1")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(47.3769, 8.5417))
                .build()
        val kanteWc2 =
            Place.newBuilder()
                .setId("poi:wc2")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(47.3770, 8.5417))
                .build()
        val bundledWcSameSpot =
            Place.newBuilder()
                .setId("pl:toilets:8541700:47376900")
                .setName("Public toilet")
                .setCategory("Public toilet")
                .setIcon("toilets")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(47.37691, 8.54171))
                .build()
        val kanteStop =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:7000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.9488, 7.4391))
                .build()
        val offlineStop =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.94885, 7.43915))
                .build()
        val kanteAddr =
            Place.newBuilder()
                .setId("addr:1")
                .setName("Kramgasse 12")
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setPos(coord(46.9479, 7.4513))
                .build()
        val swisstopoAddr =
            Place.newBuilder()
                .setId("swisstopo:address:46.947900,7.451300")
                .setName("Kramgasse 12")
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setPos(coord(46.94792, 7.45132))
                .build()

        // Distinct same-source Kante toilets stay distinct; bundled toilet at same spot deduplicates.
        assertFalse(sameSearchPlace(kanteWc1, kanteWc2))
        assertTrue(sameSearchPlace(kanteWc1, bundledWcSameSpot))
        assertEquals(listOf(kanteWc1, kanteWc2), distinctPlaces(listOf(kanteWc1, kanteWc2, bundledWcSameSpot)))

        // Offline stop & Kante station deduplicate; swisstopo & Kante address deduplicate.
        assertTrue(sameSearchPlace(kanteStop, offlineStop))
        assertTrue(sameSearchPlace(kanteAddr, swisstopoAddr))
        assertFalse(sameSearchPlace(kanteAddr, swisstopoAddr.toBuilder().setName("Kramgasse 14").build()))
        assertFalse(sameSearchPlace(kanteWc2, bundledWcSameSpot.toBuilder().setName("Toilets").build()))
        assertEquals(
            listOf(kanteStop, kanteAddr),
            distinctPlaces(listOf(kanteStop, offlineStop, kanteAddr, swisstopoAddr)),
        )

        // Matching engine row keeps its details and star.
        val savedWc = listOf(SavedPlace("s1", bundledWcSameSpot, "fav", "Near HB", 1_000L))
        assertTrue(suggestions("Near HB", listOf(kanteWc1, kanteWc2), savedWc, emptyList(), 2_000).first.isEmpty())
    }

    private fun allocateUninitializedContext(): Context {
        val field = Unsafe::class.java.getDeclaredField("theUnsafe").apply { isAccessible = true }
        val unsafe = field.get(null) as Unsafe
        return unsafe.allocateInstance(ContextWrapper::class.java) as Context
    }
}
