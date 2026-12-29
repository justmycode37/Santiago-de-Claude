package app.omniroute.santiago.board

import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.FormationVehicle
import kante.v1.FormationVehicleAt
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FormationFallbackTest {

    // Two stops; a portion of coaches 21-22 splits off at Zürich (8503000), 1-2 run on to Chur (8509000).
    private val answer =
        """
        {"status":"available","stops":[
          {"station":{"id":"8507000"},
           "coaches":[
             {"position":1,"sector":"A","number":"21","type":"coach","classes":[1],"offers":["wheelchair"]},
             {"position":2,"sector":"B","number":"22","type":"restaurant","classes":[]},
             {"position":3,"sector":"C","number":"1","type":"coach","classes":[2],"offers":["bicycle","lowFloor"]},
             {"position":4,"sector":"D","number":"2","type":"family","classes":[2]},
             {"position":5,"sector":"D","type":"locomotive","classes":[]}],
           "destinations":[
             {"id":"8503000","name":"Zürich HB","fromPosition":1,"toPosition":2},
             {"id":"8509000","name":"Chur","fromPosition":3,"toPosition":5}]},
          {"station":{"id":"8509000"},
           "coaches":[
             {"position":1,"sector":"E","number":"1","type":"coach","classes":[2]},
             {"position":2,"sector":"F","number":"2","type":"family","classes":[2]}]}
        ]}
        """
            .trimIndent()

    @Test
    fun readsAnswerStatuses() {
        assertEquals(5, readTripFormationAnswer(200, answer).stops!![0].coaches.size)
        assertEquals(TripFormationMissing.NONE, readTripFormationAnswer(404, null).missing)
        assertEquals(TripFormationMissing.FAILED, readTripFormationAnswer(500, "oops").missing)
        assertEquals(TripFormationMissing.FAILED, readTripFormationAnswer(0, null).missing)
        val pending =
            readTripFormationAnswer(200, """{"status":"pending","availableFrom":"2026-12-16T13:08:00+0100"}""")
        assertEquals(TripFormationMissing.PENDING, pending.missing)
        assertEquals("2026-12-16T13:08:00+0100", pending.availableFrom)
        assertEquals(
            TripFormationMissing.OPERATOR,
            readTripFormationAnswer(200, """{"status":"unsupported"}""").missing,
        )
        assertEquals(TripFormationMissing.UNKNOWN, readTripFormationAnswer(200, """{"status":"unknown"}""").missing)
        assertEquals(
            TripFormationMissing.NONE,
            readTripFormationAnswer(200, """{"status":"available","stops":[]}""").missing,
        )
    }

    @Test
    fun parsesCoachesKindsClassesOffersAndReach() {
        val stops = readTripFormationAnswer(200, answer).stops
        val coaches = parseTripFormation(stops, "8507000", toUic = "8509000")!!
        assertEquals(listOf(1, 2, 3, 4, 5), coaches.map { it.pos })
        assertEquals(
            listOf(CoachKind.COACH, CoachKind.RESTAURANT, CoachKind.COACH, CoachKind.COACH, CoachKind.LOCO),
            coaches.map { it.kind },
        )
        assertEquals(listOf(1, null, 2, 2, null), coaches.map { it.travelClass })
        assertTrue(coaches[0].wheelchair)
        assertTrue(coaches[2].bike && coaches[2].lowFloor)
        assertTrue(coaches[3].family)
        assertEquals("Zürich HB", coaches[0].goesTo)
        assertEquals("Chur", coaches[2].goesTo)
        // 21 does not reach Chur; 1 and 2 do by destination id; the loco (no number) by its portion's destination
        assertEquals(listOf(false, false, true, true, true), coaches.map { it.reaches })
        assertEquals(18.5f, coaches[4].lengthM)
        assertEquals("no:21", coaches[0].id)
        assertEquals("pos:5@8507000", coaches[4].id)

        // Recommendation honours the portion: second class to Chur → coaches 1 and 2 only
        val picks = coachesFor(coaches, 2, wheelchair = false)
        assertEquals(setOf(2, 3), picks.picks)
        assertNull(parseTripFormation(stops, "8500000"))
        assertNull(parseTripFormation(null, "8507000"))
    }

    @Test
    fun unknownReachBecomesNullWhenNoneReaches() {
        val stops = readTripFormationAnswer(200, answer).stops
        val coaches = parseTripFormation(stops, "8509000", toUic = "8500000")!!
        assertTrue(coaches.all { it.reaches == null })
    }

    @Test
    fun publishedFromCorrectsServiceShift() {
        val dep = 1_797_000_000L // some departure
        val ok = publishedFromMs(java.time.Instant.ofEpochSecond(dep - 4 * 3600).toString(), dep)
        assertEquals((dep - 4 * 3600) * 1000, ok)
        // start + 3 h instead of dep − 3 h: read six hours earlier
        val shifted = publishedFromMs(java.time.Instant.ofEpochSecond(dep + 2 * 3600).toString(), dep)
        assertEquals((dep - 4 * 3600) * 1000, shifted)
        // still too late after the correction: dropped
        assertNull(publishedFromMs(java.time.Instant.ofEpochSecond(dep + 5 * 3600).toString(), dep))
        assertNull(publishedFromMs("garbage", dep))
        assertNotNull(publishedFromMs("2026-12-11T16:08:00+0100", null))
    }

    @Test
    fun combinesSourcesAsWebFormationFor() {
        val loadedEngine = FormationLoadState.Loaded(formationAt("8507000"))
        val stops = readTripFormationAnswer(200, answer).stops
        assertFalse(needsTripFormationFallback(loadedEngine, "8507000"))
        assertTrue(needsTripFormationFallback(loadedEngine, "8509000"))
        assertTrue(needsTripFormationFallback(FormationLoadState.Unavailable(FormationMissing.NO_KEY), "8507000"))

        val viaTrip =
            combineFormationSources(
                FormationLoadState.Unavailable(FormationMissing.NO_KEY),
                TripFormationGot(stops = stops),
            )
        assertEquals(stops, (viaTrip as FormationLoadState.Loaded).tripStops)
        // engine formation without this stop stands when the trip's answer has nothing
        assertEquals(
            loadedEngine,
            combineFormationSources(loadedEngine, TripFormationGot(missing = TripFormationMissing.NONE)),
        )

        fun reason(engine: FormationMissing, alt: TripFormationMissing) =
            (combineFormationSources(FormationLoadState.Unavailable(engine), TripFormationGot(missing = alt))
                    as FormationLoadState.Unavailable)
                .reason
        assertEquals(FormationMissing.PENDING, reason(FormationMissing.NONE, TripFormationMissing.PENDING))
        assertEquals(FormationMissing.NONE, reason(FormationMissing.NO_KEY, TripFormationMissing.NONE))
        assertEquals(FormationMissing.FAILED, reason(FormationMissing.FAILED, TripFormationMissing.UNKNOWN))
        assertEquals(FormationMissing.NONE, reason(FormationMissing.NO_KEY, TripFormationMissing.UNKNOWN))
        assertEquals(FormationMissing.FAILED, reason(FormationMissing.NO_KEY, TripFormationMissing.FAILED))
        assertEquals(FormationMissing.OPERATOR, reason(FormationMissing.OPERATOR, TripFormationMissing.FAILED))
        assertEquals(FormationMissing.OPERATOR, reason(FormationMissing.NO_KEY, TripFormationMissing.OPERATOR))
        assertEquals(FormationMissing.NONE, reason(FormationMissing.NONE, TripFormationMissing.OPERATOR))
    }

    @Test
    fun stopFormationForReadsTripStopsAndEngine() {
        val stops = readTripFormationAnswer(200, answer).stops
        val state = FormationLoadState.Loaded(Formation.getDefaultInstance(), tripStops = stops)
        val view = stopFormationFor(state, "8507000", "7A-D", toUic = "8509000")
        assertEquals(5, view.coaches!!.size)
        assertEquals(listOf("A", "B", "C", "D"), view.sectors)
        assertEquals(setOf("8507000", "8509000"), formationStateStopUics(state))

        val none = stopFormationFor(state, "8500000", "3A-B")
        assertNull(none.coaches)
        assertEquals(listOf("A", "B"), none.sectors)

        val engineView = stopFormationFor(FormationLoadState.Loaded(formationAt("8507000")), "8507000", null)
        assertEquals(1, engineView.coaches!!.size)
        val pending = stopFormationFor(FormationLoadState.Unavailable(FormationMissing.PENDING, 5L), "8507000", "1A")
        assertEquals(FormationMissing.PENDING, pending.missing)
    }

    @Test
    fun fallbackLoaderAsksPublicSourceOnlyWhenNeededAndCaches() = runBlocking {
        val source = FakePublic(TripFormationGot(stops = readTripFormationAnswer(200, answer).stops))
        val tripCache = PublicAnswerCache<TripFormationGot>()
        val states = mutableListOf<FormationLoadState>()
        val noKey = engineThrowing(RuntimeException("FAILED_PRECONDITION: no key"))
        val result =
            loadFormationWithFallback(
                dataSource = noKey,
                operator = "SBB",
                serviceDate = "2026-12-16",
                trainNumber = "905",
                tripId = "t1",
                uic = "8507000",
                depSec = 0L,
                publicSource = source,
                cache = FormationCache(),
                tripCache = tripCache,
                retryDelaysMs = LongArray(0),
                clockMs = { 0L },
                delayFn = {},
                onState = { states.add(it) },
            )
        assertTrue(result is FormationLoadState.Loaded && result.tripStops != null)
        assertEquals(1, source.formationCalls)
        // the engine's own "no key" outcome is never shown in between
        assertTrue(states.none { it is FormationLoadState.Unavailable })
        assertEquals(result, states.last())

        // kept: not asked again
        loadFormationWithFallback(
            dataSource = noKey,
            operator = "SBB",
            serviceDate = "2026-12-16",
            trainNumber = "905",
            tripId = "t1",
            uic = "8507000",
            depSec = 0L,
            publicSource = source,
            cache = FormationCache(),
            tripCache = tripCache,
            retryDelaysMs = LongArray(0),
            clockMs = { 1_000L },
            delayFn = {},
            onState = {},
        )
        assertEquals(1, source.formationCalls)

        // the engine has the stop: no public request
        val engineOk = engineReturning(formationAt("8507000"))
        val fresh = FakePublic(TripFormationGot(missing = TripFormationMissing.NONE))
        val direct =
            loadFormationWithFallback(
                dataSource = engineOk,
                operator = "SBB",
                serviceDate = "2026-12-16",
                trainNumber = "906",
                tripId = "t2",
                uic = "8507000",
                depSec = 0L,
                publicSource = fresh,
                cache = FormationCache(),
                tripCache = PublicAnswerCache(),
                retryDelaysMs = LongArray(0),
                clockMs = { 0L },
                delayFn = {},
                onState = {},
            )
        assertTrue(direct is FormationLoadState.Loaded && direct.tripStops == null)
        assertEquals(0, fresh.formationCalls)

        // an operator the engine cannot ask (no EVU) still gets the trip's own formation
        val other = FakePublic(TripFormationGot(stops = readTripFormationAnswer(200, answer).stops))
        val byTrip =
            loadFormationWithFallback(
                dataSource = engineOk,
                operator = "Some Bahn",
                serviceDate = "2026-12-16",
                trainNumber = null,
                tripId = "t3",
                uic = "8507000",
                depSec = 0L,
                publicSource = other,
                cache = FormationCache(),
                tripCache = PublicAnswerCache(),
                retryDelaysMs = LongArray(0),
                clockMs = { 0L },
                delayFn = {},
                onState = {},
            )
        assertTrue(byTrip is FormationLoadState.Loaded)
        assertEquals(1, other.formationCalls)

        // without a public source: the engine's answer as before
        val off =
            loadFormationWithFallback(
                dataSource = noKey,
                operator = "SBB",
                serviceDate = "2026-12-16",
                trainNumber = "907",
                tripId = "t4",
                uic = "8507000",
                depSec = 0L,
                publicSource = null,
                cache = FormationCache(),
                retryDelaysMs = LongArray(0),
                clockMs = { 0L },
                delayFn = {},
                onState = {},
            )
        assertEquals(FormationMissing.NO_KEY, (off as FormationLoadState.Unavailable).reason)
    }

    @Test
    fun publicFailuresAreNotKeptAndPendingBriefly() {
        val cache = PublicAnswerCache<TripFormationGot>()
        val failed = TripFormationGot(missing = TripFormationMissing.FAILED)
        cache.put("a", failed, tripFormationKeepMs(failed), 0L)
        assertNull(cache.get("a", 0L))
        val pending = TripFormationGot(missing = TripFormationMissing.PENDING)
        cache.put("b", pending, tripFormationKeepMs(pending), 0L)
        assertEquals(pending, cache.get("b", 4_999L))
        assertNull(cache.get("b", 5_000L))

        val formationCache = FormationCache()
        formationCache.put("p", FormationLoadState.Unavailable(FormationMissing.PENDING, availableFromMs = 20_000L), 0L)
        assertNotNull(formationCache.get("p", 19_000L))
        assertNull(formationCache.get("p", 20_000L))
    }

    @Test
    fun stationboardOccupancyMatchesByNumberOrLineAndPlatform() {
        val dep = 1_797_000_000L
        val iso = java.time.Instant.ofEpochSecond(dep).toString()
        val body =
            """
            {"stationboard":[
              {"name":"1083","category":"IC","number":"1","stop":{"departure":"$iso","platform":"7","prognosis":{"capacity1st":1,"capacity2nd":3}}},
              {"name":"019045","category":"S","number":"12","stop":{"departure":"$iso","platform":"3D","prognosis":{}},"capacity1st":"2","capacity2nd":null}
            ]}
        """
                .trimIndent()
        val board = parseStationboard(body)!!
        val byNumber = matchStationboardOccupancy(board, "1083", dep + 100, "IC1", "7")!!
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_LOW, byNumber.first)
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_HIGH, byNumber.second)
        // too far off in time
        assertNull(matchStationboardOccupancy(board, "1083", dep + 200, "IC1", "7"))
        // no number: same line, same minute, same platform digits
        val byLine = matchStationboardOccupancy(board, null, dep + 30, "S12", "3")!!
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM, byLine.first)
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED, byLine.second)
        assertNull(matchStationboardOccupancy(board, null, dep + 30, "S12", "4"))
        assertNull(parseStationboard("not json"))
        assertEquals(
            "2026-12-16 13:40",
            swissMinute(
                java.time.ZonedDateTime.of(2026, 12, 16, 13, 40, 0, 0, java.time.ZoneId.of("Europe/Zurich"))
                    .toEpochSecond(),
            ),
        )
    }

    @Test
    fun stationboardLoaderCachesHitsAndMisses() = runBlocking {
        val dep = 1_797_000_000L
        val iso = java.time.Instant.ofEpochSecond(dep).toString()
        val source =
            FakePublic(
                TripFormationGot(),
                parseStationboard(
                    """{"stationboard":[{"name":"1083","stop":{"departure":"$iso","prognosis":{"capacity2nd":2}}}]}""",
                ),
            )
        val crowds = PublicAnswerCache<Occupancy>()
        val none = PublicAnswerCache<Boolean>()
        val hit = loadStationboardOccupancy(source, "8503000", dep, "1083", null, "7", crowds, none) { 0L }
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM, hit!!.second)
        loadStationboardOccupancy(source, "8503000", dep, "1083", null, "7", crowds, none) { 1L }
        assertEquals(1, source.boardCalls)
        assertNull(loadStationboardOccupancy(source, "8503000", dep, "999", null, "7", crowds, none) { 2L })
        assertNull(loadStationboardOccupancy(source, "8503000", dep, "999", null, "7", crowds, none) { 3L })
        assertEquals(2, source.boardCalls)
        // a board that could not be asked is not kept
        val down = FakePublic(TripFormationGot(), null)
        assertNull(
            loadStationboardOccupancy(
                down,
                "8503000",
                dep,
                "1083",
                null,
                "7",
                crowdCache = PublicAnswerCache(),
                noneCache = none,
            ) {
                0L
            },
        )
        assertNull(
            loadStationboardOccupancy(
                down,
                "8503000",
                dep,
                "1083",
                null,
                "7",
                crowdCache = PublicAnswerCache(),
                noneCache = none,
            ) {
                0L
            },
        )
        assertEquals(2, down.boardCalls)
    }

    @Test
    fun boardingCoachesForStationView() {
        val stops = readTripFormationAnswer(200, answer).stops
        val view =
            stopFormationFor(
                FormationLoadState.Loaded(Formation.getDefaultInstance(), stops),
                "8507000",
                null,
                "8509000",
            )
        val info = boardingCoachesOf(view, "8507000", "7", travelClass = 2, wheelchair = false)
        assertEquals(listOf("C", "D"), info.pickSectors)
        assertEquals(listOf(false, false, true, true, false), info.coaches.map { it.recommended })
        assertEquals(CoachKind.RESTAURANT, info.coaches[1].kind)
        assertTrue(info.coaches[3].family)
        assertEquals(CoachKind.LOCO, info.coaches.last().kind)
        assertEquals(18.5f, info.coaches.last().lengthM)
        assertFalse(info.unplaced)
        assertEquals("7", info.platformLabel)

        val unplaced = StopFormationView(null, view.coaches, listOf("A"), FormationMissing.UNPLACED)
        val u = boardingCoachesOf(unplaced, null, "7", 2, false)
        assertTrue(u.unplaced)
        assertTrue(u.pickSectors.isEmpty())
        assertEquals(5, u.coaches.size)
    }

    @Test
    fun callSeqForHintMatchesQuayStationOrUic() {
        fun call(seq: Int, quayId: String, stationId: String, sloid: String, skipped: Boolean = false) =
            StopCall.newBuilder()
                .setSeq(seq)
                .setSkipped(skipped)
                .setQuay(Quay.newBuilder().setId(quayId).setStationId(stationId).setSloid(sloid))
                .build()
        val trip =
            Trip.newBuilder()
                .addCalls(call(1, "q1", "8507000", "ch:1:sloid:7000:0:7"))
                .addCalls(call(2, "q2", "8503000", "ch:1:sloid:3000:1:12", skipped = true))
                .addCalls(call(3, "q3", "8509000", "ch:1:sloid:9000:0:1"))
                .build()
        assertEquals(1, callSeqForHint(trip, "q1"))
        assertEquals(3, callSeqForHint(trip, "ch:1:sloid:9000:0:1"))
        assertEquals(3, callSeqForHint(trip, "8509000"))
        assertEquals(1, callSeqForHint(trip, "ch:1:sloid:7000"))
        assertNull(callSeqForHint(trip, "q2")) // skipped
        assertNull(callSeqForHint(trip, ""))
        assertNull(callSeqForHint(trip, null))
    }

    @Test
    fun resolvePlatformHintReadsQuayIdsAndLabels() {
        val quays =
            listOf(
                Quay.newBuilder().setId("q7").setSloid("ch:1:sloid:3000:0:7").setLabel("7").build(),
                Quay.newBuilder().setId("q12").setSloid("ch:1:sloid:3000:1:12").setLabel("12 A-C").build(),
            )
        assertEquals("12", resolvePlatformHint("q12", quays))
        assertEquals("7", resolvePlatformHint("ch:1:sloid:3000:0:7", quays))
        assertEquals("7", resolvePlatformHint("7", quays))
        assertEquals("12", resolvePlatformHint("Gleis 12", quays))
        assertNull(resolvePlatformHint("99", quays))
        assertNull(resolvePlatformHint(" ", quays))
        assertEquals("4", resolvePlatformHint("4", emptyList()))
    }

    // ------------------------------------------------------------------ helpers

    private fun formationAt(uic: String): Formation =
        Formation.newBuilder()
            .addVehicles(
                FormationVehicle.newBuilder()
                    .setPosition(1)
                    .setNumber(5)
                    .setEvn("e1")
                    .setSeatsSecond(60)
                    .addStops(FormationVehicleAt.newBuilder().setUic(uic).setSectors("B")),
            )
            .build()

    private fun engineThrowing(t: Throwable) =
        object : BoardDataSource {
            override suspend fun departures(request: DeparturesRequest): DeparturesResponse = throw t

            override suspend fun getTrip(request: TripRequest): Trip = throw t

            override suspend fun getFormation(request: FormationRequest): Formation = throw t
        }

    private fun engineReturning(f: Formation) =
        object : BoardDataSource {
            override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                DeparturesResponse.getDefaultInstance()

            override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

            override suspend fun getFormation(request: FormationRequest): Formation = f
        }

    private class FakePublic(
        val formation: TripFormationGot,
        val board: List<StationboardEntry>? = emptyList(),
    ) : PublicTrainSource {
        var formationCalls = 0
        var boardCalls = 0

        override suspend fun tripFormation(tripId: String, serviceDate: String): TripFormationGot {
            formationCalls++
            return formation
        }

        override suspend fun stationboard(uic: String, depSec: Long): List<StationboardEntry>? {
            boardCalls++
            return board
        }
    }
}
