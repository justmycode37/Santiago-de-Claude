package app.omniroute.santiago.sharing

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.incoming.previewKey
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import java.io.IOException
import java.time.Instant
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

class JourneySharingTest {
    @get:Rule val rules = SharedRules.use()
    private lateinit var originalTimeZone: TimeZone

    @Before
    fun saveTimeZone() {
        originalTimeZone = TimeZone.getDefault()
    }

    @After
    fun restoreTimeZone() {
        TimeZone.setDefault(originalTimeZone)
    }

    // The trips and links of engine/rust/crates/share/src/tests.rs: whoever changes these breaks the links that were
    // sent.
    private val now = 1_798_400_000
    private val dep = 1_798_461_900

    private fun station(n: Int) =
        Place.newBuilder()
            .setId("$SLOID$n")
            .setName("Stop $n")
            .setPos(coord(47.0, 8.0))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .build()

    private fun ride(from: Int, at: Int, to: Int, line: String, late: Int = 0): Leg {
        val leg =
            rideLeg(
                "t$from",
                "20261228",
                Mode.MODE_RAIL,
                "IC",
                line,
                "Stop $from",
                "$SLOID$from",
                1,
                at,
                "Stop $to",
                "$SLOID$to",
                2,
                at + 1200,
            )
        val from = leg.ride.from.toBuilder().setDep(at + late)
        return leg.toBuilder().setRide(leg.ride.toBuilder().setFrom(from)).build()
    }

    private fun journey(vararg legs: Leg): Journey =
        Journey.newBuilder()
            .setDep(legs.first().ride.from.dep)
            .setArr(legs.last().ride.to.arr)
            .addAllLegs(legs.asList())
            .build()

    private val three =
        arrayOf(ride(3000, dep, 218, "IC 8"), ride(218, dep + 2400, 7000, "IC1"), ride(7000, dep + 6000, 8590, "12"))

    private fun link(from: Place, to: Place, journey: Journey, vararg vias: Pair<Place, Int>) =
        sentTrip(buildShare(from, to, journey, vias = vias.map { viaOf(it.first, it.second) }), journey).link

    @Test
    fun aRideIsCalledByItsStopsItsTimetabledTimeAndItsLine() {
        assertEquals("${SLOID}3000|$dep|${SLOID}218|IC8", ride(3000, dep, 218, "IC 8", late = 300).ride.rideName())
        val unnamed = ride(1, dep, 2, "").ride
        assertEquals("${SLOID}1|$dep|${SLOID}2|IC", unnamed.rideName())
        assertEquals("", ridesOf(Journey.getDefaultInstance()))
        assertEquals(three.joinToString(" ") { it.ride.rideName() }, ridesOf(journey(*three)))
    }

    @Test
    fun theLinksAreThoseOfAllApps() {
        for ((n, said) in listOf("Jsru3aQDnx5", "RFZc5nLA2Kx5D4nM", "1fF1mzIXP0Qw9FW6LhfwYX").withIndex()) {
            val rides = three.copyOf(n + 1).requireNoNulls()
            val to = rides.last().ride.to.quay.stationId
            val goal = station(1).toBuilder().setId(to).build()
            // (no client is asked: a link is written without a connection)
            val url = requireNotNull(link(station(3000), goal, journey(*rides)))
            assertEquals("${BuildConfig.SHARE_SERVER}/j/$said", url)
            assertEquals(said, previewKey(url))
            val read = requireNotNull(readShareLink(said, now))
            assertEquals(
                "${SLOID}3000" to to,
                read.getJSONObject("from").getString("id") to read.getJSONObject("to").getString("id"),
            )
            assertEquals(dep - 60, read.getInt("at"))
            assertEquals(n + 1, read.getString("rides").split(' ').size)
        }
    }

    @Test
    fun viasAndPlacesThatAreNoStationsAreInTheLink() {
        val home = Place.newBuilder().setName("Home").setPos(coord(46.9481, 7.447425)).build()
        val trip = journey(three[0], three[1])
        val url = requireNotNull(link(home, station(7000), trip, station(218) to 600))
        assertEquals("${BuildConfig.SHARE_SERVER}/j/RFZc5nLA2Kx5D4nM", url.substringBefore('#'))
        val read = requireNotNull(readShareLink(requireNotNull(previewKey(url)), now))
        assertEquals(46.9481, read.getJSONObject("from").getDouble("lat"), 1e-6)
        val via = read.getJSONArray("via").getJSONObject(0)
        assertEquals("${SLOID}218" to 600, via.getString("id") to via.getInt("stay"))
    }

    @Test
    fun aMissingLocalLabelKeepsTheSharedPointAndEveryStayWithoutCallingTheServer() = runBlocking {
        val calls = AtomicInteger()
        val http =
            OkHttpClient.Builder()
                .addInterceptor {
                    calls.incrementAndGet()
                    throw IOException("offline")
                }
                .build()
        val client = KanteClient(http = http)
        fun point(lat: Double, lon: Double) = JSONObject().put("lat", lat).put("lon", lon)
        val link =
            JSONObject()
                .put("from", point(47.0, 7.5))
                .put("to", point(47.1, 7.6))
                .put("at", dep)
                .put("rides", "")
                .put("via", JSONArray().put(point(47.05, 7.55).put("stay", 300)))
        val trip = requireNotNull(client.sharedTrip(link))
        assertEquals(0, calls.get())
        assertEquals("Dropped pin", trip.from.name)
        assertEquals(coord(47.0, 7.5), trip.from.pos)
        assertEquals(coord(47.1, 7.6), trip.to.pos)
        val via = trip.vias.single()
        assertEquals(coord(47.05, 7.55), via.place.pos)
        assertEquals("Dropped pin", via.place.name)
        assertEquals(300, via.stayS)
    }

    @Test
    fun whatNoLinkCanSayIsSentWithoutOne() {
        val abroad = Place.newBuilder().setName("Oslo").setPos(coord(60.0, 8.0)).build()
        val sent = sentTrip(buildShare(abroad, station(218), journey(three[0])), journey(three[0]))
        assertNull(sent.link)
        assertTrue(sent.description.contains("Stop 3000 → "))
        Rules.forTests = { null } // (a build without their library)
        assertNull(link(station(3000), station(218), journey(three[0])))
        assertNull(readShareLink("Jsru3aQDnx5", now))
    }

    @Test
    fun aLinkThatIsNotWholeIsNotRead() {
        for (bad in
            listOf("", "-", "a b", "s=Ab3dE6fG9h", "r=", "r=d1~2", "journey=%7B%7D", "z".repeat(5000))) assertNull(
            bad,
            readShareLink(bad, now),
        )
    }

    @Test
    fun anOlderLinkBringsItsNamesAndAsksNobody() = runBlocking {
        val old =
            "r=dtqqrk0~1549ulj~Bern+Bahnhof~Bern~Z%C3%BCrich%2C+HB~~st:Parentch:1:sloid:3000~7.439~46.949~8.54~47.378" +
                "~Olten~~5k~7.9~47.35"
        val silent = KanteClient(http = OkHttpClient.Builder().addInterceptor { throw IOException("asked") }.build())
        val trip = requireNotNull(silent.sharedTrip(requireNotNull(readShareLink(old, now))))
        assertNull("it does not say which trains", trip.rides)
        assertEquals("Bern Bahnhof" to "Zürich, HB", trip.from.name to trip.to.name)
        assertEquals("${SLOID}3000" to PlaceKind.PLACE_KIND_STATION, trip.to.id to trip.to.kind)
        assertEquals("Olten" to 200, trip.vias.single().let { it.place.name to it.stayS })
        assertEquals("tqqrk0".toInt(36), trip.at)
    }

    @Test
    fun aKeptTripIsReadAsItWasWrittenAndOneOfTheOldNamesIsNot() {
        val from = station(3000).toBuilder().setDetail("Train · 158.8 km").build()
        val vias = listOf(viaOf(station(218), 0), viaOf(station(1), 600))
        val trip = buildShare(from, station(8590), journey(*three), arriveBy = true, vias = vias)
        val json = JSONObject(trip.json().toString())
        assertFalse(json.toString().contains("158.8"))
        val read = requireNotNull(readTrip(json))
        assertEquals("Train", read.from.detail)
        assertEquals(trip.copy(from = read.from), read)
        assertEquals(vias.map { it.place.id to it.stayS }, read.vias.map { it.place.id to it.stayS })
        assertEquals("", readTrip(JSONObject(json.toString()).put("rides", ""))?.rides)
        for (old in listOf("1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5", "1549ulj", "train|20270115|1|4")) assertNull(
            old,
            readTrip(JSONObject(json.toString()).put("rides", old)),
        )
        assertNull(readTrip(JSONObject(json.toString()).apply { remove("to") }))
        assertNull(readTrip(JSONObject()))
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
        val saved = requireNotNull(bookmarkFor(buildShare(privateStart, target, home), home))
        assertEquals(home.shownArr, saved.arr)
        assertEquals(0, saved.arr % 60)
    }

    @Test
    fun bookmarkUsesBoardingStationAndScheduledTimeWithoutPersistingGps() {
        val journey = testJourney()
        val original = buildShare(privateStart, target, journey)
        val saved = requireNotNull(bookmarkFor(original, journey))
        assertNull(bookmarkFor(original.copy(vias = listOf(viaOf(station(7000), 600))), journey))
        assertEquals("Bern", saved.trip.from.name)
        assertEquals("${SLOID}7000", saved.trip.from.id)
        assertEquals(boarding, saved.trip.from.pos)
        assertEquals(PlaceKind.PLACE_KIND_STATION, saved.trip.from.kind)
        assertEquals(exampleDep - 60, saved.trip.at)
        assertEquals(exampleDep + 120, saved.dep)
        assertEquals(journey.arr, saved.arr)
        val text = saved.trip.json().toString()
        assertFalse(text.contains("GPS") || text.contains("46.942111") || text.contains("7.422222"))
        assertEquals(original.from.pos, privateStart.pos)
        // The website lists none without a description (saved-places.ts), and would then remove it from here too.
        val lines = saved.trip.json().getString("description").lines()
        assertTrue(lines[0], lines[0].startsWith("${swissTime(exampleDep + 120)} – ${swissTime(journey.arr)} · "))
        assertEquals(2, lines.size)
        assertEquals(saved.trip, readTrip(saved.trip.json()))
        val elsewhere = privateStart.toBuilder().setName("Map centre").setPos(coord(46.96, 7.46)).build()
        assertEquals(saved, bookmarkFor(buildShare(elsewhere, target, journey), journey))
    }

    @Test
    fun aTripPlannedFromOnBoardStartsAtTheStopPassedLast() {
        val ride = testJourney().legsList.last()
        val journey =
            Journey.newBuilder()
                .setDep(exampleDep + 600)
                .setArr(exampleDep + 3360)
                .addLegs(ride.toBuilder().setRide(ride.ride.toBuilder().setOnboard(true)))
                .build()
        val aboard = Place.newBuilder().setName("On board IC 1 to Zürich").setPos(coord(47.2, 7.9)).build()
        val trip = buildShare(aboard, target, journey)
        assertEquals("Bern" to "${SLOID}7000", trip.from.name to trip.from.id)
        // off at the next stop, which is where the ride on board begins: the link goes on from there
        val next = journey.legsList.first { it.hasRide() }.ride
        val off = next.toBuilder().setOnboard(true).setTo(next.from)
        val on = journey(Leg.newBuilder().setRide(off).build(), ride(7000, exampleDep + 600, 3000, "IC 8"))
        assertEquals("${SLOID}7000|${exampleDep + 600}|${SLOID}3000|IC8", ridesOf(on))
        requireNotNull(sentTrip(buildShare(aboard, station(3000), on), on).link)
    }

    @Test
    fun arrivalBookmarkIsPreservedAndAnExplicitStartStaysPut() {
        val journey = testJourney()
        val arrival = buildShare(privateStart, target, journey, arriveBy = true)
        assertEquals(journey.arr, bookmarkFor(arrival, journey)?.trip?.at)
        val explicit = buildShare(privateStart.toBuilder().setName("Dropped pin").build(), target, journey)
        val kept = requireNotNull(bookmarkFor(explicit, journey))
        assertEquals("15:21 – 16:27 · IC 1\n15:33 Bern → 16:27 Zürich HB · IC 1", kept.trip.description)
        assertEquals(
            JourneyBookmark(explicit, journey.dep, journey.shownArr),
            kept.copy(trip = kept.trip.copy(description = null)),
        )
        assertEquals(journey.dep, explicit.at)
    }

    @Test
    fun aMissingBoardingPointCannotCauseTheGpsFixToBePersistedInstead() {
        val journey = testJourney(quayPos = false)
        val share = buildShare(privateStart, target, journey)
        assertNull(bookmarkFor(share, journey))
        val walk = journey.getLegs(0).walk.toBuilder().setTo(WalkPoint.newBuilder().setPos(boarding))
        val withEnd = journey.toBuilder().setLegs(0, Leg.newBuilder().setWalk(walk)).build()
        assertEquals(boarding, bookmarkFor(share, withEnd)?.trip?.from?.pos)
    }

    @Test
    fun aSharedJourneyStartsAndEndsAtItsStopsAndNotWhereTheSenderIs() {
        val journey = testJourney()
        val at = exampleDep - 86_400
        val sent = sentTrip(buildShare(privateStart, target, journey), journey)
        assertEquals("15:33 – 16:27 · IC 1\n15:33 Bern → 16:27 Zürich HB · IC 1", sent.description)
        val read =
            requireNotNull(readShareLink(requireNotNull(sent.link).substringAfterLast('/').substringAfter('#'), at))
        assertEquals("${SLOID}7000", read.getJSONObject("from").getString("id"))
        val home = sentTrip(buildShare(target, privateStart, journey), journey)
        val goal =
            requireNotNull(readShareLink(requireNotNull(home.link).substringAfterLast('/').substringAfter('#'), at))
                .getJSONObject("to")
        assertFalse("where the sender is", goal.has("lat"))
    }

    @Test
    fun aTripBeginsAtThePlaceOnTheWalkToTheFirstStopAndAWalkIsSharedAtItsDeparture() {
        fun read(journey: Journey, arriveBy: Boolean = false, vias: List<Via> = emptyList()): JSONObject {
            val sent = sentTrip(buildShare(privateStart, target, journey, arriveBy, vias), journey)
            return requireNotNull(
                readShareLink(requireNotNull(sent.link).substringAfterLast('/').substringAfter('#'), exampleDep),
            )
        }
        fun from(journey: Journey, via: Via): JSONObject {
            val read = read(journey, vias = listOf(via, viaOf(station(218), 300)))
            // (of a line there is only a check)
            fun ride(said: String) = said.substringBeforeLast('|')
            assertEquals("its ride", ride(ridesOf(journey)), ride(read.getString("rides")))
            val left = read.getJSONArray("via")
            assertEquals(1 to "${SLOID}218", left.length() to left.getJSONObject(0).getString("id"))
            return read.getJSONObject("from")
        }
        val journey = testJourney()
        val access = journey.getLegs(0).walk
        val byCafe =
            journey
                .toBuilder()
                .setLegs(0, Leg.newBuilder().setWalk(access.toBuilder().setKind(WalkKind.WALK_KIND_TO_VIA)))
                .addLegs(1, Leg.newBuilder().setWalk(access.toBuilder().setKind(WalkKind.WALK_KIND_FROM_VIA)))
                .build()
        val cafe = Place.newBuilder().setName("Café").setPos(coord(46.9466, 7.4381)).build()
        val start = from(byCafe, viaOf(cafe, 600))
        assertEquals("the café, not the sender", 46.9466, start.getDouble("lat"), 1e-5)
        assertEquals(7.4381, start.getDouble("lon"), 2e-5)
        assertEquals("${SLOID}7000", from(journey, viaOf(station(7000), 600)).getString("id"))
        val home =
            sentTrip(buildShare(target, privateStart, journey, vias = listOf(viaOf(station(3000), 600))), journey)
        val goal =
            requireNotNull(
                readShareLink(requireNotNull(home.link).substringAfterLast('/').substringAfter('#'), exampleDep),
            )
        assertEquals(0 to "${SLOID}3000", goal.getJSONArray("via").length() to goal.getJSONObject("to").getString("id"))
        val onFoot = journey.toBuilder().clearLegs().addLegs(journey.getLegs(0)).build()
        val walk = read(onFoot, arriveBy = true)
        assertEquals("" to onFoot.dep, walk.getString("rides") to walk.getInt("at"))
        assertFalse(walk.optBoolean("arrive_by"))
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

private const val SLOID = "st:Parentch:1:sloid:"
