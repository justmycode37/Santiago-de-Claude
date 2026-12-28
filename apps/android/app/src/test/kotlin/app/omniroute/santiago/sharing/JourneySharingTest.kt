package app.omniroute.santiago.sharing

import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.kante.ENGINE
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.time.Instant
import java.util.TimeZone
import kante.v1.Hills
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.ShareEnd
import kante.v1.SharedJourney
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.TimeMode
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class JourneySharingTest {
    private lateinit var originalTimeZone: TimeZone

    @Before
    fun saveTimeZone() {
        originalTimeZone = TimeZone.getDefault()
    }

    @After
    fun restoreTimeZone() {
        TimeZone.setDefault(originalTimeZone)
    }

    // Exact fixture from apps/web/tests/test_shared_journey.mts
    private val fixtureAtSec = Instant.parse("2026-12-02T22:59:40Z").epochSecond // 23:59:40 in Europe/Zurich
    private val fixtureRides = "1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 1.TA.31-6-j26-1.12.R|2026-12-02|14|22"
    private val fixtureDescription =
        "23:59 – 00:41 · IC 8 → Tram 6\n" +
            "23:59 Bern → 00:56 Zürich HB · IC 8\n" +
            "01:02 Zürich HB → 01:10 Kunsthaus · Tram 6"

    private fun webFullJson(): JSONObject =
        JSONObject()
            .put(
                "from",
                JSONObject()
                    .put("title", "Bern, Bahnhof")
                    .put("lngLat", JSONArray().put(7.4391346).put(46.9488312))
                    .put("kanteId", "st:8507000"),
            )
            .put(
                "to",
                JSONObject()
                    .put("title", "Café A&B #1 ~ (Nord)")
                    .put("subtitle", "Entrée · Zürich")
                    .put("lngLat", JSONArray().put(8.54021).put(47.37806))
                    .put("kanteId", "st:test"),
            )
            .put("mode", "dep")
            .put("at", fixtureAtSec)
            .put("rides", fixtureRides)
            .put("description", fixtureDescription)

    @Test
    fun webJsonRoundTripStripsUnrelatedFieldsAndLeaksNoCustomKeys() {
        val withExtras =
            webFullJson().apply {
                getJSONObject("from").put("photo", "x.jpg").put("origin", "kante")
                put("extraRoot", "ignored")
            }

        val parsed = parseShareJson(withExtras)
        assertNotNull(parsed)
        shareChecks(parsed!!)

        // Wire round-trip through protobuf binary (SaveShare / GetShare equivalent)
        val fromWire = validShare(SharedJourney.parseFrom(parsed.toByteArray()))
        assertEquals(parsed, fromWire)

        val serialized = shareJson(parsed)
        assertEquals(
            listOf("at", "description", "from", "mode", "rides", "to"),
            serialized.keys().asSequence().toList().sorted(),
        )
        assertEquals(
            listOf("kanteId", "lngLat", "title"),
            serialized.getJSONObject("from").keys().asSequence().toList().sorted(),
        )
        assertEquals(
            listOf("kanteId", "lngLat", "subtitle", "title"),
            serialized.getJSONObject("to").keys().asSequence().toList().sorted(),
        )
        assertEquals("dep", serialized.getString("mode"))
        assertEquals(fixtureAtSec, serialized.getLong("at"))
        assertEquals(fixtureRides, serialized.getString("rides"))
        assertEquals(fixtureDescription, serialized.getString("description"))
    }

    private fun shareChecks(share: SharedJourney) {
        assertEquals("Bern, Bahnhof", share.from.title)
        assertFalse(share.from.hasSubtitle())
        assertEquals("st:8507000", share.from.kanteId)
        assertEquals(7.4391346, share.from.pos.lon, 1e-7)
        assertEquals(46.9488312, share.from.pos.lat, 1e-7)

        assertEquals("Café A&B #1 ~ (Nord)", share.to.title)
        assertEquals("Entrée · Zürich", share.to.subtitle)
        assertEquals("st:test", share.to.kanteId)
        assertEquals(8.54021, share.to.pos.lon, 1e-7)
        assertEquals(47.37806, share.to.pos.lat, 1e-7)

        assertEquals(TimeMode.TIME_MODE_DEPART, share.mode)
        assertEquals(fixtureAtSec, Integer.toUnsignedLong(share.at))
        assertEquals(fixtureRides, share.rides)
        assertEquals(fixtureDescription, share.description)
        assertFalse(share.hasOptions())
        assertFalse(share.hasCore())
    }

    @Test
    fun compactRLinkMatchesWebFormatAndRoundTripsIdempotently() {
        val full = parseShareJson(webFullJson())!!
        val link = shareLink(full)

        assertTrue(link.startsWith("https://justmycode37.github.io/Santiago-de-Claude/#r="))
        assertTrue("link ends in a digit so chat apps keep it", link.last().isDigit())

        val key = ridesKey(fixtureRides)
        assertEquals("1tj1izf", key)
        val expectedHash =
            "#r=dtpfx7g~1tj1izf~Bern,+Bahnhof~~" +
                "Caf%C3%A9+A%26B+%231+%7E+(Nord)~Entr%C3%A9e+%C2%B7+Z%C3%BCrich~st:test~" +
                "7.439135~46.948831~8.54021~47.37806"
        assertEquals("https://justmycode37.github.io/Santiago-de-Claude/$expectedHash", link)

        // Accepted as full URL, URL with query params, #r= fragment, and bare r= fragment
        val fromFullUrl = readShareLink(link)
        val fromOtherPage = readShareLink("https://app.test/sub/?engine=off$expectedHash")
        val fromHash = readShareLink(expectedHash)
        val fromBare = readShareLink(expectedHash.removePrefix("#"))

        assertNotNull(fromFullUrl)
        assertEquals(fromFullUrl, fromOtherPage)
        assertEquals(fromFullUrl, fromHash)
        assertEquals(fromFullUrl, fromBare)

        val opened = fromFullUrl!!
        assertEquals(key, opened.rides)
        assertEquals("", opened.description)
        assertFalse(opened.from.hasKanteId())
        assertEquals("st:test", opened.to.kanteId)
        assertEquals(7.439135, opened.from.pos.lon, 1e-7)
        assertEquals(46.948831, opened.from.pos.lat, 1e-7)

        // Idempotent when re-shared from an opened #r= link
        assertEquals(link, shareLink(opened))
    }

    @Test
    fun walkAndNonStationDestinationInCompactLink() {
        val base = parseShareJson(webFullJson())!!
        val walkShare =
            base
                .toBuilder()
                .setMode(TimeMode.TIME_MODE_ARRIVE)
                .setRides("")
                .setTo(base.to.toBuilder().setKanteId("poi:42").build())
                .build()

        val url = shareLink(walkShare)
        val opened = readShareLink(url)
        assertNotNull(opened)
        assertEquals(TimeMode.TIME_MODE_ARRIVE, opened!!.mode)
        assertEquals("", opened.rides)
        assertFalse("non-station kanteId is not included in #r= links", opened.to.hasKanteId())
    }

    @Test
    fun distanceStrippedFromSubtitlesOnBuildJsonAndLegacyLinks() {
        assertEquals("Train", withoutDistance("Train · 158.8 km"))
        assertEquals("Restaurant · Spitalgasse 4, Bern", withoutDistance("Restaurant · 620 m · Spitalgasse 4, Bern"))
        assertNull(withoutDistance("1'250 m"))
        assertNull(withoutDistance(""))
        assertNull(withoutDistance(null))

        val base = parseShareJson(webFullJson())!!
        val withDistances =
            base
                .toBuilder()
                .setFrom(base.from.toBuilder().setSubtitle("Train · 158.8 km"))
                .setTo(base.to.toBuilder().setSubtitle("Restaurant · 620 m · Spitalgasse 4, Bern"))
                .build()

        val fromLink = readShareLink(shareLink(withDistances))!!
        assertEquals("Train", fromLink.from.subtitle)
        assertEquals("Restaurant · Spitalgasse 4, Bern", fromLink.to.subtitle)

        // Link crafted by an older build that still carried a distance in field 5
        val fields = shareLink(base).substringAfter('#').split('~').toMutableList()
        fields[5] = "Train+%C2%B7+1.2+km"
        val legacyOpened = readShareLink("#" + fields.joinToString("~"))!!
        assertEquals("Train", legacyOpened.to.subtitle)
    }

    @Test
    fun legacyJourneyJsonLinksOpenWithOrWithoutUrlAndPreserveLiteralPlus() {
        val jsonWithExtras =
            webFullJson().apply {
                getJSONObject("from").put("photo", "x.jpg")
                put("description", "14:05 +3 min · IC 8")
            }
        // encodeURIComponent leaves '+' as '%2B', or raw '+' in an unencoded JSON fragment must stay '+'
        val percentEncoded =
            URLEncoder.encode(jsonWithExtras.toString(), StandardCharsets.UTF_8.name()).replace("+", "%20")

        val fromHash = readShareLink("#journey=$percentEncoded")
        val fromBare = readShareLink("journey=$percentEncoded")
        val fromUrl = readShareLink("https://justmycode37.github.io/Santiago-de-Claude/#journey=$percentEncoded")
        val fromRawPlus = readShareLink("#journey=" + jsonWithExtras.toString().replace(" ", "%20"))

        assertNotNull(fromHash)
        assertEquals(fromHash, fromBare)
        assertEquals(fromHash, fromUrl)
        assertEquals(fromHash, fromRawPlus)
        assertEquals("14:05 +3 min · IC 8", fromHash!!.description)
        assertEquals("st:8507000", fromHash.from.kanteId)
    }

    @Test
    fun savedJourneysV1FixtureCompatibilityAndInvalidEntriesRejected() {
        val s0 = Instant.parse("2026-12-13T08:00:00Z").epochSecond
        val hour = 3600L

        fun savedTripJson(rides: String): JSONObject =
            JSONObject()
                .put(
                    "from",
                    JSONObject()
                        .put("title", "Bern")
                        .put("lngLat", JSONArray().put(7.4391).put(46.9490))
                        .put("kanteId", "st:8507000"),
                )
                .put(
                    "to",
                    JSONObject()
                        .put("title", "Zürich HB")
                        .put("lngLat", JSONArray().put(8.5402).put(47.3782))
                        .put("kanteId", "st:8503000"),
                )
                .put("mode", "dep")
                .put("at", s0 + hour)
                .put("rides", rides)
                .put("description", "$rides · IC 8\n…")
                .put(
                    "options",
                    JSONObject()
                        .put("walkSpeed", 1.2)
                        .put("transferMarginS", 0)
                        .put("modes", JSONArray().put(Mode.MODE_RAIL_VALUE)),
                )
                .put("core", "ic|1")

        val parsed = parseShareJson(savedTripJson("ic|1"))
        assertNotNull(parsed)
        assertEquals(1.2f, parsed!!.options.walkSpeed, 1e-6f)
        assertTrue(parsed.options.hasTransferMarginS())
        assertEquals(0, parsed.options.transferMarginS)
        assertEquals(listOf(Mode.MODE_RAIL), parsed.options.modesList)
        assertFalse(parsed.options.hasMaxTransfers())
        assertEquals("ic|1", parsed.core)

        // Re-encoding walkSpeed 1.2f must produce clean 1.2 in JSON, not float32->64 noise 1.2000000476837158
        val reencoded = shareJson(parsed)
        val optsOut = reencoded.getJSONObject("options")
        assertEquals("1.2", optsOut.get("walkSpeed").toString())
        assertEquals(0, optsOut.getInt("transferMarginS"))
        assertFalse(optsOut.has("maxTransfers"))

        // Legacy string mode names from shares.rs fixture ("modes": ["rail", "ondemand"])
        val legacyModesJson =
            savedTripJson("ic|1").apply {
                put("options", JSONObject().put("walkSpeed", 1.5).put("modes", JSONArray().put("rail").put("ondemand")))
            }
        val legacyParsed = parseShareJson(legacyModesJson)
        assertNotNull(legacyParsed)
        assertEquals(listOf(Mode.MODE_RAIL, Mode.MODE_ON_DEMAND), legacyParsed!!.options.modesList)

        // Invalid JSON fixtures (from test_shared_journey.mts and test_saved_journeys.mts)
        val badJsons =
            listOf(
                JSONObject(),
                savedTripJson("ic|1").apply { put("mode", "x") },
                savedTripJson("ic|1").apply { put("mode", 1) },
                savedTripJson("ic|1").apply { put("at", s0 + 0.5) },
                savedTripJson("ic|1").apply { put("at", -1) },
                savedTripJson("ic|1").apply { put("at", 1e16) },
                savedTripJson("ic|1").apply { put("at", "soon") },
                savedTripJson("ic|1").apply { put("rides", JSONObject.NULL) },
                savedTripJson("ic|1").apply { put("description", 42) },
                savedTripJson("ic|1").apply { put("options", JSONObject.NULL) },
                savedTripJson("ic|1").apply { put("options", JSONArray()) },
                savedTripJson("ic|1").apply { put("options", "fast") },
                savedTripJson("ic|1").apply { put("core", 123) },
                savedTripJson("ic|1").apply { getJSONObject("from").put("title", "   ") },
                savedTripJson("ic|1").apply { getJSONObject("from").put("lngLat", JSONArray().put(999).put(46)) },
                savedTripJson("ic|1").apply { getJSONObject("to").put("lngLat", JSONArray().put(200).put(95)) },
                savedTripJson("ic|1").apply { getJSONObject("to").put("lngLat", JSONArray().put(8.5)) },
                savedTripJson("ic|1").apply { getJSONObject("to").put("subtitle", JSONObject.NULL) },
                savedTripJson("ic|1").apply { getJSONObject("to").put("kanteId", 8503000) },
            )
        for (bad in badJsons) {
            assertNull("Expected null for invalid JSON: $bad", parseShareJson(bad))
        }

        // Invalid link fixtures from test_shared_journey.mts
        val validUrl = shareLink(parseShareJson(webFullJson())!!)
        val validHash = "#" + validUrl.substringAfter('#')
        val key = ridesKey(fixtureRides)
        val badLinks =
            listOf(
                "",
                "#settings",
                "#s=Ab3dE6fG9h",
                "$ENGINE/s/Ab3dE6fG9h",
                "#journey=%",
                "#journey=null",
                "#journey={}",
                "#journey=[]",
                "#r=",
                "#r=d1~a",
                validHash.dropLast(12),
                validHash.replace("~$key~", "~X~"),
                "$validHash~1",
                "not a url $validHash",
                "#r=dtpb6es~~%FF~sub~To~~st:1~7.4~46.9~8.5~47.3",
                "#r=dtpb6es~~From~~To~~~200~95~8.5~47.3",
            )
        for (bad in badLinks) {
            assertNull("Expected null for invalid link: $bad", readShareLink(bad))
        }

        // Invalid protobuf records (sharedFromRecord checks)
        assertNull(validShare(null))
        assertNull(validShare(parsed.toBuilder().setMode(TimeMode.TIME_MODE_UNSPECIFIED).build()))
        assertNull(validShare(parsed.toBuilder().clearTo().build()))
        val outOfBoundsPos = kante.v1.Coord.newBuilder().setLatE7(950_000_000).setLonE7(2_000_000_000).build()
        assertNull(
            validShare(
                parsed.toBuilder().setTo(ShareEnd.newBuilder().setTitle("x").setPos(outOfBoundsPos)).build(),
            ),
        )
    }

    @Test
    fun buildShareCoreOptionsMatchingAndPlaceConversion() {
        TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))

        val fromPlace =
            Place.newBuilder()
                .setId("addr:bern-1")
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setName("Kramgasse 49")
                .setDetail("Address · 340 m · Bern")
                .setPos(coord(46.94798, 7.45142))
                .build()
        val toPlace =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:3000")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setName("Zürich, Kunsthaus")
                .setDetail("Stop · 96.4 km")
                .setPos(coord(47.37025, 8.54842))
                .build()

        val t0 = Instant.parse("2026-12-02T13:00:00Z").epochSecond.toInt() // 14:00 Swiss
        val busLeg =
            rideLeg(
                tripId = "bus12",
                date = "2026-12-02",
                mode = Mode.MODE_BUS,
                category = "B",
                name = "00012",
                fromName = "Bern, Zytglogge",
                fromId = "st:Parentch:1:sloid:7001",
                fromSeq = 4,
                dep = t0 + 120, // 14:02
                toName = "Bern",
                toId = "st:Parentch:1:sloid:7000",
                toSeq = 6,
                arr = t0 + 360, // 14:06
            )
        val trainLeg1 =
            rideLeg(
                tripId = "ic8a",
                date = "2026-12-02",
                mode = Mode.MODE_RAIL,
                category = "IC",
                name = "IC8",
                fromName = "Bern",
                fromId = "st:Parentch:1:sloid:7000",
                fromSeq = 3,
                dep = t0 + 600, // 14:10
                toName = "Olten",
                toId = "st:Parentch:1:sloid:213",
                toSeq = 4,
                arr = t0 + 2160, // 14:36
            )
        val trainLeg2Stay =
            rideLeg(
                tripId = "ic8b",
                date = "2026-12-02",
                mode = Mode.MODE_RAIL,
                category = "IC",
                name = "IC81",
                fromName = "Olten",
                fromId = "st:Parentch:1:sloid:213",
                fromSeq = 1,
                dep = t0 + 2280, // 14:38
                toName = "Zürich HB",
                toId = "st:Parentch:1:sloid:3000",
                toSeq = 5,
                arr = t0 + 4080, // 15:08
                stayOnBoard = true,
            )
        val tramLeg =
            rideLeg(
                tripId = "tram6",
                date = "2026-12-02",
                mode = Mode.MODE_TRAM,
                category = "T",
                name = "6",
                fromName = "Zürich, Bahnhofplatz/HB",
                fromId = "st:Parentch:1:sloid:3001",
                fromSeq = 14,
                dep = t0 + 4440, // 15:14
                toName = "Zürich, Kunsthaus",
                toId = "st:Parentch:1:sloid:3099",
                toSeq = 18,
                arr = t0 + 4920, // 15:22
            )

        val accessWalk =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setKind(WalkKind.WALK_KIND_ACCESS)
                        .setDep(t0)
                        .setArr(t0 + 120)
                        .setDurationS(120)
                        .setDistanceM(140)
                        .setFrom(WalkPoint.newBuilder().setName("Kramgasse 49").setPos(fromPlace.pos)),
                )
                .build()

        val zeroTransferWalk =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setKind(WalkKind.WALK_KIND_TRANSFER)
                        .setDep(t0 + 360)
                        .setArr(t0 + 360)
                        .setDurationS(0)
                        .setDistanceM(0),
                )
                .build()

        val journey =
            Journey.newBuilder()
                .setId("j1")
                .setDep(t0)
                .setArr(t0 + 4920)
                .setTransfers(2)
                .addLegs(accessWalk)
                .addLegs(busLeg)
                .addLegs(zeroTransferWalk)
                .addLegs(trainLeg1)
                .addLegs(trainLeg2Stay)
                .addLegs(tramLeg)
                .build()

        val options =
            PlanOptions.newBuilder()
                .setWalkSpeed(1.306f)
                .setStairs(Stairs.STAIRS_AVOID)
                .setEscalators(true)
                .setWheelchair(false)
                .setHills(Hills.HILLS_NORMAL)
                .setFlatterChanges(true)
                .setTransferMarginS(60)
                .setMaxWalkMin(20f)
                .addModes(Mode.MODE_RAIL)
                .addModes(Mode.MODE_TRAM)
                .addModes(Mode.MODE_BUS)
                .setMaxTransfers(4)
                .build()

        val share = buildShare(fromPlace, toPlace, journey, arriveBy = false, options = options)

        assertEquals(
            "bus12|2026-12-02|4|6 ic8a|2026-12-02|3|4 ic8b|2026-12-02|1|5 tram6|2026-12-02|14|18",
            share.rides,
        )
        assertTrue(share.hasCore())
        assertEquals("ic8a|2026-12-02|3|4 ic8b|2026-12-02|1|5", share.core)
        assertEquals(
            "14:00 – 15:22 · 12 → IC 8 → 6\n" +
                "14:02 Bern, Zytglogge → 14:06 Bern · 12\n" +
                "14:10 Bern → 15:08 Zürich HB · IC 8\n" +
                "15:14 Zürich, Bahnhofplatz/HB → 15:22 Zürich, Kunsthaus · 6",
            share.description,
        )
        assertEquals("Address · Bern", share.from.subtitle)
        assertEquals("Stop", share.to.subtitle)
        assertEquals(options, share.options)

        // shareFrom / shareTo reconstruct Places without distance clutter
        val rebuiltFrom = shareFrom(share)
        assertEquals("Kramgasse 49", rebuiltFrom.name)
        assertEquals("Address · Bern", rebuiltFrom.detail)
        assertEquals("addr:bern-1", rebuiltFrom.id)
        assertEquals(PlaceKind.PLACE_KIND_ADDRESS, rebuiltFrom.kind)
        assertEquals(fromPlace.pos, rebuiltFrom.pos)

        val rebuiltTo = shareTo(share)
        assertEquals("Zürich, Kunsthaus", rebuiltTo.name)
        assertEquals("Stop", rebuiltTo.detail)
        assertEquals("st:Parentch:1:sloid:3000", rebuiltTo.id)
        assertEquals(PlaceKind.PLACE_KIND_STATION, rebuiltTo.kind)
        assertEquals(toPlace.pos, rebuiltTo.pos)

        // Matching: exact, extra feeder, core replacement feeder, compact link, and non-matches
        assertTrue(matchesShare(journey, share))

        val compactShare = readShareLink(shareLink(share))!!
        assertTrue(matchesShare(journey, compactShare))

        val differentFeederBus =
            rideLeg(
                tripId = "bus10",
                date = "2026-12-02",
                mode = Mode.MODE_BUS,
                category = "B",
                name = "10",
                fromName = "Bern, Rathaus",
                fromId = "st:Parentch:1:sloid:7002",
                fromSeq = 2,
                dep = t0 + 60,
                toName = "Bern",
                toId = "st:Parentch:1:sloid:7000",
                toSeq = 5,
                arr = t0 + 300,
            )
        val coreMatchedJourney =
            Journey.newBuilder()
                .setDep(t0 + 60)
                .setArr(t0 + 4800)
                .setTransfers(1)
                .addLegs(differentFeederBus)
                .addLegs(trainLeg1)
                .addLegs(trainLeg2Stay)
                .build()
        assertTrue(
            "different local bus to the same core train matches full share",
            matchesShare(coreMatchedJourney, share),
        )
        assertFalse("compact #r= link matches only the exact rides", matchesShare(coreMatchedJourney, compactShare))

        val extraLeadingWalkBusJourney =
            Journey.newBuilder()
                .setDep(t0 - 300)
                .setArr(t0 + 4920)
                .setTransfers(3)
                .addLegs(differentFeederBus)
                .addLegs(busLeg)
                .addLegs(trainLeg1)
                .addLegs(trainLeg2Stay)
                .addLegs(tramLeg)
                .build()
        assertTrue(matchesShare(extraLeadingWalkBusJourney, share))

        val otherTrainJourney =
            Journey.newBuilder()
                .setDep(t0 + 600)
                .setArr(t0 + 4500)
                .addLegs(
                    rideLeg(
                        tripId = "ir15",
                        date = "2026-12-02",
                        mode = Mode.MODE_RAIL,
                        category = "IR",
                        name = "IR15",
                        fromName = "Bern",
                        fromId = "st:Parentch:1:sloid:7000",
                        fromSeq = 1,
                        dep = t0 + 600,
                        toName = "Zürich HB",
                        toId = "st:Parentch:1:sloid:3000",
                        toSeq = 4,
                        arr = t0 + 4500,
                    ),
                )
                .build()
        assertFalse(matchesShare(otherTrainJourney, share))

        // Selection priority: exact rides > all shared rides with extra feeder > core rides
        assertEquals(
            journey,
            selectSharedJourney(listOf(coreMatchedJourney, extraLeadingWalkBusJourney, journey), share),
        )
        assertEquals(
            extraLeadingWalkBusJourney,
            selectSharedJourney(listOf(coreMatchedJourney, extraLeadingWalkBusJourney), share),
        )
        assertEquals(
            coreMatchedJourney,
            selectSharedJourney(listOf(otherTrainJourney, coreMatchedJourney), share),
        )

        // All-local journey has no separate core; default options are omitted
        val localOnly = Journey.newBuilder().setDep(t0).setArr(t0 + 360).addLegs(busLeg).build()
        val localShare =
            buildShare(fromPlace, toPlace, localOnly, arriveBy = true, options = PlanOptions.getDefaultInstance())
        assertFalse(localShare.hasCore())
        assertFalse(localShare.hasOptions())
        assertEquals(TimeMode.TIME_MODE_ARRIVE, localShare.mode)
        assertEquals(t0 + 360, localShare.at)

        // Walk-only journey
        val walkOnly = Journey.newBuilder().setDep(t0).setArr(t0 + 600).addLegs(accessWalk).build()
        val walkShare =
            buildShare(fromPlace, toPlace, walkOnly, arriveBy = false, options = PlanOptions.getDefaultInstance())
        assertEquals("", walkShare.rides)
        assertFalse(walkShare.hasCore())
        assertEquals("14:00 – 14:10 · On foot", walkShare.description)
        assertTrue(matchesShare(walkOnly, walkShare))
        assertFalse(matchesShare(localOnly, walkShare))
        assertFalse(matchesShare(walkOnly, localShare))

        // Sender pace options merge pace fields without overriding receiver accessibility needs
        val receiverBase =
            PlanOptions.newBuilder()
                .setWalkSpeed(0.9f)
                .setStairs(Stairs.STAIRS_NEVER)
                .setWheelchair(true)
                .setEscalators(false)
                .setHills(Hills.HILLS_AVOID)
                .setMaxWalkMin(10f)
                .build()
        val mergedPace = sharePaceOptions(share, receiverBase)
        assertNotNull(mergedPace)
        assertEquals(1.306f, mergedPace!!.walkSpeed, 1e-4f)
        assertEquals(20f, mergedPace.maxWalkMin, 1e-4f)
        assertEquals(60, mergedPace.transferMarginS)
        assertEquals(Stairs.STAIRS_NEVER, mergedPace.stairs)
        assertTrue(mergedPace.wheelchair)
        assertFalse(mergedPace.escalators)
        assertEquals(Hills.HILLS_AVOID, mergedPace.hills)
    }

    @Test
    fun swissTimezoneShiftingAndAutumnDstFallbackMatchWebFixtures() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))

        val full = parseShareJson(webFullJson())!!
        val fullArr = full.toBuilder().setMode(TimeMode.TIME_MODE_ARRIVE).build()

        // Unshifted outward minute rounding (23:59:40 -> 23:59 for dep, 00:00 next day for arr)
        assertEquals(
            SharedQuery(false, "2026-12-02", "23:59", Instant.parse("2026-12-02T22:59:00Z").epochSecond),
            sharedQuery(full),
        )
        assertEquals(
            SharedQuery(true, "2026-12-03", "00:00", Instant.parse("2026-12-02T23:00:00Z").epochSecond),
            sharedQuery(fullArr),
        )

        // Shifted queries from apps/web/tests/test_shared_journey.mts (10 min earlier for dep, 30 min later for arr)
        assertEquals(
            SharedQuery(false, "2026-12-02", "23:49", Instant.parse("2026-12-02T22:49:00Z").epochSecond),
            sharedQuery(full, shiftMinutes = 10),
        )
        assertEquals(
            SharedQuery(true, "2026-12-03", "00:30", Instant.parse("2026-12-02T23:30:00Z").epochSecond),
            sharedQuery(fullArr, shiftMinutes = 30),
        )

        // Second 02:45 of the autumn DST night (2026-10-25 01:45 UTC = 02:45 CET after clocks went back)
        val second0245 = Instant.parse("2026-10-25T01:45:00Z").epochSecond
        for (mode in listOf(TimeMode.TIME_MODE_DEPART, TimeMode.TIME_MODE_ARRIVE)) {
            val dstShare = full.toBuilder().setMode(mode).setAt(second0245.toInt()).build()
            val q = sharedQuery(dstShare, shiftMinutes = 0)
            assertEquals("2026-10-25", q.date)
            assertEquals("02:45", q.time)
            assertEquals(second0245, q.epochSeconds)
        }
    }

    @Test
    fun unicodeAndNearZeroCoordinatesRoundTripWithoutScientificNotation() {
        val origin =
            Place.newBuilder()
                .setName("Genève-Aéroport · Quai 1+2 ~ 🚆")
                .setDetail("Gare / Voie: 3, Süd")
                .setPos(coord(0.000001, -0.0005))
                .build()
        val dest =
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:7000")
                .setName("Zürich (Hardbrücke) 'Nord' ! *")
                .setDetail("Bahnhof ~ Ost · 12.4 km")
                .setPos(coord(47.0, 8.0))
                .build()

        val walk =
            Journey.newBuilder()
                .setDep(1_800_000_000)
                .setArr(1_800_000_600)
                .addLegs(
                    Leg.newBuilder()
                        .setWalk(
                            Walk.newBuilder()
                                .setKind(WalkKind.WALK_KIND_DIRECT)
                                .setDep(1_800_000_000)
                                .setArr(1_800_000_600)
                                .setDurationS(600),
                        ),
                )
                .build()

        val share = buildShare(origin, dest, walk, arriveBy = false, options = PlanOptions.getDefaultInstance())
        val link = shareLink(share)

        val coordFields = link.substringAfter("#r=").split('~').takeLast(4)
        assertEquals(listOf("-0.0005", "0.000001", "8", "47"), coordFields)
        assertTrue("must not contain scientific notation", coordFields.none { it.contains('e', ignoreCase = true) })

        val decoded = readShareLink(link)
        assertNotNull(decoded)
        assertEquals(origin.name, decoded!!.from.title)
        assertEquals("Gare / Voie: 3, Süd", decoded.from.subtitle)
        assertEquals(dest.name, decoded.to.title)
        assertEquals("Bahnhof ~ Ost", decoded.to.subtitle)
        assertEquals("st:Parentch:1:sloid:7000", decoded.to.kanteId)
        assertEquals(-0.0005, decoded.from.pos.lon, 1e-7)
        assertEquals(0.000001, decoded.from.pos.lat, 1e-7)
        assertEquals(8.0, decoded.to.pos.lon, 1e-7)
        assertEquals(47.0, decoded.to.pos.lat, 1e-7)
    }

    @Test
    fun sbbTicketUrlUsesTimetabledSwissTimeAndFirstToLastStopUic() {
        TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))

        val fromHome = Place.newBuilder().setName("Kramgasse 12").setPos(coord(46.9480, 7.4510)).build()
        val toMuseum = Place.newBuilder().setName("Kunsthaus").setPos(coord(47.3702, 8.5484)).build()

        // Aimed departure: 2026-12-02 23:58 Swiss (22:58 UTC), delayed 9 min to 00:07 next day (23:07 UTC)
        val aimedDep = Instant.parse("2026-12-02T22:58:00Z").epochSecond.toInt()
        val delayedDep = Instant.parse("2026-12-02T23:07:00Z").epochSecond.toInt()
        val arr1 = Instant.parse("2026-12-02T23:56:00Z").epochSecond.toInt()
        val dep2 = Instant.parse("2026-12-03T00:02:00Z").epochSecond.toInt()
        val arr2 = Instant.parse("2026-12-03T00:10:00Z").epochSecond.toInt()

        val firstRide =
            Leg.newBuilder()
                .setRide(
                    RideLeg.newBuilder()
                        .setTripId("t1")
                        .setServiceDate("2026-12-02")
                        .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC8"))
                        .setFrom(
                            StopCall.newBuilder()
                                .setSeq(1)
                                .setAimedDep(aimedDep)
                                .setDep(delayedDep)
                                .setLive(true)
                                .setQuay(
                                    Quay.newBuilder().setStationId("st:Parentch:1:sloid:7000").setStationName("Bern"),
                                ),
                        )
                        .setTo(
                            StopCall.newBuilder()
                                .setSeq(5)
                                .setArr(arr1)
                                .setQuay(
                                    Quay.newBuilder()
                                        .setStationId("st:Parentch:1:sloid:3000")
                                        .setStationName("Zürich HB"),
                                ),
                        ),
                )
                .build()

        val secondRide =
            Leg.newBuilder()
                .setRide(
                    RideLeg.newBuilder()
                        .setTripId("t2")
                        .setServiceDate("2026-12-02")
                        .setLine(Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("6"))
                        .setFrom(
                            StopCall.newBuilder()
                                .setSeq(10)
                                .setDep(dep2)
                                .setQuay(
                                    Quay.newBuilder()
                                        .setStationId("08591053")
                                        .setStationName("Zürich, Bahnhofplatz/HB"),
                                ),
                        )
                        .setTo(
                            StopCall.newBuilder()
                                .setSeq(14)
                                .setArr(arr2)
                                .setQuay(
                                    Quay.newBuilder()
                                        .setSloid("ch:1:sloid:91234:0:1")
                                        .setStationName("Zürich_Kunsthaus~Ost"),
                                ),
                        ),
                )
                .build()

        val walkAccess =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setKind(WalkKind.WALK_KIND_ACCESS)
                        .setDep(aimedDep - 300)
                        .setArr(aimedDep)
                        .setDurationS(300),
                )
                .build()
        val walkEgress =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setKind(WalkKind.WALK_KIND_EGRESS)
                        .setDep(arr2)
                        .setArr(arr2 + 120)
                        .setDurationS(120),
                )
                .build()

        val journey =
            Journey.newBuilder()
                .setDep(aimedDep - 300)
                .setArr(arr2 + 120)
                .addLegs(walkAccess)
                .addLegs(firstRide)
                .addLegs(secondRide)
                .addLegs(walkEgress)
                .build()

        val url = ticketUrl(fromHome, toMuseum, journey)
        // Reserved '_' and '~' in stop name replaced with space; 8500000 + 91234 = 8591234; aimedDep 23:58 on
        // 2026-12-02
        assertEquals(
            "https://www.sbb.ch/en/offer?" +
                "stops=Bern_I8507000%7EZ%C3%BCrich+Kunsthaus+Ost_I8591234" +
                "&day=2026-12-02&time=23_58&moment=dep&trip=0_0",
            url,
        )

        // Walk-only journey has no ticket URL
        val walkOnly = Journey.newBuilder().setDep(aimedDep).setArr(aimedDep + 300).addLegs(walkAccess).build()
        assertEquals("", ticketUrl(fromHome, toMuseum, walkOnly))

        // Foreign stop without Swiss 7-digit SBB stop ID returns ""
        val foreignRide =
            Leg.newBuilder()
                .setRide(
                    firstRide.ride
                        .toBuilder()
                        .setTo(
                            StopCall.newBuilder()
                                .setSeq(8)
                                .setArr(arr1)
                                .setQuay(
                                    Quay.newBuilder()
                                        .setStationId("st:Parentfr:1:sloid:1234")
                                        .setStationName("Mulhouse"),
                                ),
                        ),
                )
                .build()
        val foreignJourney = Journey.newBuilder().setDep(aimedDep).setArr(arr1).addLegs(foreignRide).build()
        assertEquals("", ticketUrl(fromHome, toMuseum, foreignJourney))
    }

    private val privateStart =
        Place.newBuilder()
            .setName("Your location")
            .setDetail("12 m · GPS")
            .setKind(PlaceKind.PLACE_KIND_COORD)
            .setPos(coord(46.942111, 7.422222))
            .build()
    private val boarding = coord(46.949, 7.439)
    private val target =
        Place.newBuilder()
            .setName("Zürich HB")
            .setId("st:Parentch:1:sloid:3000")
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setPos(coord(47.377, 8.540))
            .build()
    private val exampleDep = Instant.parse("2026-12-16T14:31:00Z").epochSecond.toInt()

    private fun testJourney(quayPos: Boolean = true): Journey {
        val train =
            rideLeg(
                "t1",
                "2026-12-16",
                Mode.MODE_RAIL,
                "IC",
                "1",
                "Bern",
                "st:Parentch:1:sloid:7000",
                4,
                exampleDep,
                "Zürich HB",
                target.id,
                5,
                exampleDep + 3360,
            )
        val stop = train.ride.from.toBuilder().setDep(exampleDep + 120)
        if (quayPos) stop.setQuay(stop.quay.toBuilder().setPos(boarding))
        return Journey.newBuilder()
            .setDep(exampleDep - 600)
            .setArr(exampleDep + 3360)
            .addLegs(
                Leg.newBuilder()
                    .setWalk(
                        Walk.newBuilder()
                            .setKind(WalkKind.WALK_KIND_ACCESS)
                            .setDep(exampleDep - 600)
                            .setArr(exampleDep - 180)
                            .setFrom(WalkPoint.newBuilder().setPos(privateStart.pos)),
                    ),
            )
            .addLegs(train.toBuilder().setRide(train.ride.toBuilder().setFrom(stop)))
            .build()
    }

    @Test
    fun aSavedTripArrivesInTheMinuteTheTripSays() {
        val trip = testJourney()
        val home =
            trip
                .toBuilder()
                .setArr(trip.arr + 45)
                .addLegs(
                    Leg.newBuilder()
                        .setWalk(
                            Walk.newBuilder()
                                .setKind(WalkKind.WALK_KIND_EGRESS)
                                .setDep(trip.arr)
                                .setArr(trip.arr + 45)
                                .setDurationS(45),
                        ),
                )
                .build()
        val saved =
            requireNotNull(
                bookmarkFor(
                    buildShare(privateStart, target, home, false, PlanOptions.getDefaultInstance()),
                    home,
                    false,
                ),
            )
        assertEquals(home.shownArr, saved.arr)
        assertEquals(0, saved.arr % 60)
    }

    @Test
    fun bookmarkUsesBoardingStationAndScheduledTimeWithoutPersistingGps() {
        val journey = testJourney()
        val settings = PlanOptions.newBuilder().setWalkSpeed(1.15f).build()
        val original = buildShare(privateStart, target, journey, false, settings)
        val saved = requireNotNull(bookmarkFor(original, journey, false))
        assertEquals("Bern", saved.share.from.title)
        assertEquals("st:Parentch:1:sloid:7000", saved.share.from.kanteId)
        assertEquals(boarding, saved.share.from.pos)
        assertEquals(PlaceKind.PLACE_KIND_STATION, shareFrom(saved.share).kind)
        assertEquals(exampleDep - 60, saved.share.at)
        assertEquals(exampleDep + 120, saved.dep)
        assertEquals(journey.arr, saved.arr)
        assertTrue(saved.share.description.startsWith("15:33 – "))
        assertFalse(saved.share.hasOptions())
        val text = shareJson(saved.share).toString()
        assertFalse(text.contains("GPS") || text.contains("46.942111") || text.contains("7.422222"))
        assertEquals(original.from.pos, privateStart.pos)
        assertTrue(original.hasOptions())
        val elsewhere = privateStart.toBuilder().setName("Map centre").setPos(coord(46.96, 7.46)).build()
        val second = buildShare(elsewhere, target, journey, false, settings)
        assertEquals(saved, bookmarkFor(second, journey, false))
    }

    @Test
    fun arrivalBookmarkAndSenderPaceArePreservedAndExplicitStartStaysPut() {
        val journey = testJourney()
        val options = PlanOptions.newBuilder().setWalkSpeed(1.25f).build()
        val arrival = buildShare(privateStart, target, journey, true, options)
        val saved = requireNotNull(bookmarkFor(arrival, journey, true))
        assertEquals(journey.arr, saved.share.at)
        assertEquals(options, saved.share.options)
        val explicit =
            buildShare(
                privateStart.toBuilder().setName("Dropped pin").build(),
                target,
                journey,
                false,
                options,
            )
        val kept = requireNotNull(bookmarkFor(explicit, journey, false))
        assertEquals(explicit.from, kept.share.from)
        assertEquals(journey.dep, kept.dep)
        assertEquals(journey.dep, kept.share.at)
    }

    @Test
    fun aMissingBoardingPointCannotCauseTheGpsFixToBePersistedInstead() {
        val journey = testJourney(quayPos = false)
        val share = buildShare(privateStart, target, journey, false, PlanOptions.getDefaultInstance())
        assertNull(bookmarkFor(share, journey, false))
        val walk = journey.getLegs(0).walk.toBuilder().setTo(WalkPoint.newBuilder().setPos(boarding))
        val withEnd = journey.toBuilder().setLegs(0, Leg.newBuilder().setWalk(walk)).build()
        assertEquals(boarding, bookmarkFor(share, withEnd, false)?.share?.from?.pos)
    }

    @Test
    fun aSharedJourneyStartsAndEndsAtItsStopsAndNotWhereTheSenderIs() {
        val journey = testJourney()
        val sent =
            shareForAll(buildShare(privateStart, target, journey, false, PlanOptions.getDefaultInstance()), journey)
        assertEquals("Bern", sent.from.title)
        assertEquals(boarding, sent.from.pos)
        assertEquals(exampleDep - 60, sent.at)
        assertFalse(shareLink(sent).contains("46.942111"))
        // nowhere to board: the name at least is not the reader's own location
        val walk =
            shareForAll(
                buildShare(
                    privateStart,
                    target,
                    Journey.newBuilder().setDep(exampleDep).setArr(exampleDep + 600).build(),
                    false,
                    PlanOptions.getDefaultInstance(),
                ),
                Journey.getDefaultInstance(),
            )
        assertEquals("Shared start", walk.from.title)
        val home =
            shareForAll(buildShare(target, privateStart, journey, false, PlanOptions.getDefaultInstance()), journey)
        assertFalse(home.to.title == "Your location")
        val named = buildShare(target, target, journey, false, PlanOptions.getDefaultInstance())
        assertEquals(named, shareForAll(named, journey))
    }

    /** The links are the website's own (sharedJourneyUrl()). */
    @Test
    fun theStopInBetweenOfASharedJourneyIsKept() {
        val ends = "d1k2~abc~A~~B~~st:Parentch:1:sloid:3000~7.4~46.9~8.5~47.3"
        val stop = "Olten~st:Parentch:1:sloid:218~xc~7.9~47.35"
        val one = requireNotNull(readShareLink("#r=$ends~$stop"))
        assertEquals("Olten", one.via.title)
        assertEquals("st:Parentch:1:sloid:218", one.via.kanteId)
        assertEquals(1200, one.viaStayS)
        assertTrue(shareLink(one).endsWith("~$stop"))
        assertEquals(one, parseShareJson(shareJson(one)))
        assertEquals(one, validShare(one))
        assertEquals(one, readShareLink("#r=" + "$ends~$stop".replace("~", "%7E")))
        assertEquals(
            "st:Parentch:1:sloid:7000",
            readShareLink("#r=" + ends.replace("~7.4~", "~st:Parentch:1:sloid:7000~7.4~") + "~$stop")!!.from.kanteId,
        )
        // several: only the web app can open those, and a saved one is not read (and so not rewritten) without them
        assertNull(readShareLink("#r=$ends~$stop~$stop"))
        assertTrue(hasSeveralVias("r=$ends~$stop~$stop"))
        assertFalse(hasSeveralVias("r=$ends~$stop") || hasSeveralVias("r=$ends"))
        val several =
            shareJson(one).apply { getJSONObject("via").put("next", getJSONObject("via").toString().let(::JSONObject)) }
        assertNull(parseShareJson(several))
    }

    private fun rideLeg(
        tripId: String,
        date: String,
        mode: Mode,
        category: String,
        name: String,
        fromName: String,
        fromId: String,
        fromSeq: Int,
        dep: Int,
        toName: String,
        toId: String,
        toSeq: Int,
        arr: Int,
        stayOnBoard: Boolean = false,
    ): Leg =
        Leg.newBuilder()
            .setRide(
                RideLeg.newBuilder()
                    .setTripId(tripId)
                    .setServiceDate(date)
                    .setStayOnBoard(stayOnBoard)
                    .setLine(Line.newBuilder().setMode(mode).setCategory(category).setName(name))
                    .setFrom(
                        StopCall.newBuilder()
                            .setSeq(fromSeq)
                            .setDep(dep)
                            .setAimedDep(dep)
                            .setQuay(Quay.newBuilder().setStationId(fromId).setStationName(fromName)),
                    )
                    .setTo(
                        StopCall.newBuilder()
                            .setSeq(toSeq)
                            .setArr(arr)
                            .setAimedArr(arr)
                            .setQuay(Quay.newBuilder().setStationId(toId).setStationName(toName)),
                    ),
            )
            .build()
}
