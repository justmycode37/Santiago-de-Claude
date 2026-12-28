package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.FORMATION_RETRY_DELAYS_MS
import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.FormationMissing
import app.omniroute.santiago.board.PublicAnswerCache
import app.omniroute.santiago.board.PublicTrainSource
import app.omniroute.santiago.board.StationboardEntry
import app.omniroute.santiago.board.TripFormationGot
import app.omniroute.santiago.board.TripFormationMissing
import app.omniroute.santiago.board.boardingCoachesOf
import app.omniroute.santiago.board.loadFormationWithFallback
import app.omniroute.santiago.board.loadStationboardCrowd
import app.omniroute.santiago.board.stopFormationFor
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationGoal
import kante.v1.FormationRequest
import kante.v1.FormationStop
import kante.v1.FormationVehicle
import kante.v1.FormationVehicleAt
import kante.v1.Leg
import kante.v1.Mode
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

class BoardingStripTest {
    private val bern = "8507000"
    private val zurich = "8503000"
    private val chur = "8509000"

    private fun call(
        uic: String,
        name: String,
        seq: Int,
        aimed: Int?,
        live: Int? = null,
        label: String = "7",
        sectors: String = "A-D",
    ) =
        StopCall.newBuilder()
            .setSeq(seq)
            .setQuay(
                Quay.newBuilder()
                    .setId("ch:1:sloid:${uic.takeLast(4).trimStart('0')}:0:$label")
                    .setStationId("st:ch:1:sloid:${uic.takeLast(4).trimStart('0')}")
                    .setStationName(name)
                    .setLabel(label)
                    .setSectors(sectors),
            )
            .apply {
                if (aimed != null) setAimedDep(T + aimed).setAimedArr(T + aimed)
                if (live != null) setDep(T + live).setLive(true)
            }
            .build()

    private fun trainLeg(
        from: StopCall = call(zurich, "Zürich HB", 1, 0),
        to: StopCall = call(bern, "Bern", 9, 3600),
        customize: kante.v1.RideLeg.Builder.() -> Unit = {},
    ) =
        Leg.newBuilder()
            .setRide(
                kante.v1.RideLeg.newBuilder()
                    .setTripId("ch:trip:1083")
                    .setServiceDate("2026-12-16")
                    .setNumber("1083")
                    .setLine(testLine(Mode.MODE_RAIL, "IC", "IC8", "Schweizerische Bundesbahnen SBB"))
                    .setFrom(from)
                    .setTo(to)
                    .apply(customize),
            )
            .build()

    private fun rideOf(vararg legs: Leg) = Part.Ride(0, legs.map { it.ride })

    @Test
    fun boardingTrainTakesThePlannedBoardingStopAndWhereYouGetOff() {
        val t = rideOf(trainLeg()).boardingTrain()!!
        assertEquals(zurich, t.uic)
        assertEquals(bern, t.toUic)
        assertEquals("SBB", t.operator!!.takeLast(3))
        assertEquals("1083", t.number)
        assertEquals("7", t.platformLabel)
        assertEquals("A-D", t.sectors)
        assertEquals((T).toLong(), t.depSec)
        assertNull(t.occupancy)
    }

    @Test
    fun aDelayKeepsTheStripButAPlatformChangeRenewsIt() {
        val planned = rideOf(trainLeg()).boardingTrain()!!
        val late = rideOf(trainLeg(from = call(zurich, "Zürich HB", 1, 0, live = 240))).boardingTrain()!!
        assertEquals(planned.key, late.key)
        // the public board and "published from" go by the timetabled time, the delay is kept apart
        assertEquals(planned.depSec, late.depSec)
        assertEquals(240, late.delayS)
        assertNull(planned.delayS)
        val moved =
            rideOf(trainLeg(from = call(zurich, "Zürich HB", 1, 0, label = "8", sectors = "C-F"))).boardingTrain()!!
        assertFalse(planned.key == moved.key)
        assertEquals("C-F", moved.sectors)
    }

    @Test
    fun throughTrainIsBoardedOnItsFirstTripAndLeftAtItsEnd() {
        val first = trainLeg(to = call(bern, "Bern", 9, 3600))
        val second =
            trainLeg(from = call(bern, "Bern", 1, 3700), to = call(chur, "Chur", 5, 9000)) {
                setTripId("ch:trip:2000").setNumber("2000").setStayOnBoard(true)
            }
        val t = rideOf(first, second).boardingTrain()!!
        assertEquals("1083", t.number)
        assertEquals(bern, t.toUic)
    }

    @Test
    fun noStripForRidesThatAreNotTrainsYouBoard() {
        assertNull(rideOf(trainLeg { setLine(testLine(Mode.MODE_TRAM, "T", "4")) }).boardingTrain())
        assertNull(rideOf(trainLeg { setOnboard(true) }).boardingTrain())
        assertNull(rideOf(trainLeg { setCancelled(true) }).boardingTrain())
        assertNull(
            rideOf(trainLeg(from = call(zurich, "Zürich HB", 1, 0).toBuilder().setSkipped(true).build()))
                .boardingTrain(),
        )
    }

    @Test
    fun engineForecastWithThePlanIsUsedAsIs() {
        val busy = Occupancy.newBuilder().setSecond(OccupancyLevel.OCCUPANCY_LEVEL_HIGH).build()
        val t =
            rideOf(trainLeg(from = call(zurich, "Zürich HB", 1, 0).toBuilder().setOccupancy(busy).build()))
                .boardingTrain()!!
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_HIGH, t.occupancy!!.second)
        // an empty forecast is none: the public board is asked instead
        val empty =
            rideOf(
                    trainLeg(
                        from =
                            call(zurich, "Zürich HB", 1, 0)
                                .toBuilder()
                                .setOccupancy(Occupancy.getDefaultInstance())
                                .build(),
                    ),
                )
                .boardingTrain()!!
        assertNull(empty.occupancy)
    }

    @Test
    fun notPublishedYetIsAskedAgainWhenDueOrOnTheRetrySchedule() {
        val now = 1_000_000_000L
        // due in an hour: just after it is to be published
        val later = boardingRetry(FormationLoadState.Unavailable(FormationMissing.PENDING, now + 3_600_000L), 0, now)!!
        assertEquals(3_620_000L, later.delayMs)
        assertFalse(later.backoff)
        // more than three hours ahead: left to "Try again"
        assertNull(
            boardingRetry(FormationLoadState.Unavailable(FormationMissing.PENDING, now + 4 * 3_600_000L), 0, now),
        )
        // due now or time not known: the retry schedule, then nothing more
        assertEquals(
            FORMATION_RETRY_DELAYS_MS[0],
            boardingRetry(FormationLoadState.Unavailable(FormationMissing.PENDING), 0, now)!!.delayMs,
        )
        assertTrue(
            boardingRetry(FormationLoadState.Unavailable(FormationMissing.PENDING, now + 30_000L), 1, now)!!.backoff,
        )
        assertNull(
            boardingRetry(
                FormationLoadState.Unavailable(FormationMissing.PENDING),
                FORMATION_RETRY_DELAYS_MS.size,
                now,
            ),
        )
        // failures are retried by the loader itself; answers and missing data are final
        assertNull(boardingRetry(FormationLoadState.Unavailable(FormationMissing.FAILED), 0, now))
        assertNull(boardingRetry(FormationLoadState.Unavailable(FormationMissing.OPERATOR), 0, now))
        assertNull(boardingRetry(FormationLoadState.Loaded(Formation.getDefaultInstance()), 0, now))
    }

    @Test
    fun splitTrainRecommendsThePartThatStopsWhereYouGetOff() = runBlocking {
        val split =
            Formation.newBuilder()
                .addStops(
                    FormationStop.newBuilder()
                        .setUic(zurich)
                        .addGoals(FormationGoal.newBuilder().setFromPosition(1).setToPosition(1).setDestination("Chur"))
                        .addGoals(
                            FormationGoal.newBuilder().setFromPosition(2).setToPosition(2).setDestination("Bern"),
                        ),
                )
                .addStops(FormationStop.newBuilder().setUic(bern))
                .addStops(FormationStop.newBuilder().setUic(chur))
                .addVehicles(vehicle(1, "e1", "A", chur))
                .addVehicles(vehicle(2, "e2", "B", bern))
                .build()
        val engine = CountingEngine(split)
        val public = CountingPublic()
        val cache = FormationCache()
        val train = rideOf(trainLeg()).boardingTrain()!!
        suspend fun load() =
            loadFormationWithFallback(
                engine,
                train.operator,
                train.serviceDate,
                train.number,
                train.tripId,
                train.uic,
                train.depSec,
                public,
                cache = cache,
                tripCache = PublicAnswerCache(),
                retryDelaysMs = LongArray(0),
            ) {}
        val state = load()
        load()
        // one engine call for the train however often the strip (or the trip sheet) asks; no public fallback needed
        assertEquals(1, engine.calls)
        assertEquals(0, public.formationCalls)
        val view = stopFormationFor(state, train.uic, train.sectors, train.toUic)
        val coaches = boardingCoachesOf(view, train.uic, train.platformLabel, travelClass = 2, wheelchair = false)
        assertEquals(listOf("B"), coaches.pickSectors)
        assertEquals(listOf(false, true), coaches.coaches.map { it.recommended })
        assertEquals("7", coaches.platformLabel)
    }

    @Test
    fun timetableSectorsStandWhenNoCoachOrderIsPublished() = runBlocking {
        val engine = CountingEngine(Formation.getDefaultInstance())
        val public = CountingPublic(TripFormationGot(missing = TripFormationMissing.NONE))
        val train = rideOf(trainLeg()).boardingTrain()!!
        val state =
            loadFormationWithFallback(
                engine,
                train.operator,
                train.serviceDate,
                train.number,
                train.tripId,
                train.uic,
                train.depSec,
                public,
                cache = FormationCache(),
                tripCache = PublicAnswerCache(),
                retryDelaysMs = LongArray(0),
            ) {}
        assertEquals(1, public.formationCalls)
        val view = stopFormationFor(state, train.uic, train.sectors, train.toUic)
        assertNull(view.coaches)
        assertEquals(listOf("A", "B", "C", "D"), view.sectors)
        assertEquals(FormationMissing.NONE, view.missing)
    }

    @Test
    fun crowdLoaderTellsAFailedAskFromNoForecast() = runBlocking {
        val none = PublicAnswerCache<Boolean>()
        val down = CountingPublic(board = null)
        val failed =
            loadStationboardCrowd(down, zurich, T.toLong(), "1083", "IC8", "7", PublicAnswerCache(), none) { 0L }
        assertTrue(failed.failed)
        assertNull(failed.occupancy)
        val empty = CountingPublic(board = emptyList())
        val nothing =
            loadStationboardCrowd(empty, zurich, T.toLong(), "1083", "IC8", "7", PublicAnswerCache(), none) { 0L }
        assertFalse(nothing.failed)
        assertNull(nothing.occupancy)
        // no forecast is kept: not asked again
        loadStationboardCrowd(empty, zurich, T.toLong(), "1083", "IC8", "7", PublicAnswerCache(), none) { 1L }
        assertEquals(1, empty.boardCalls)
    }

    private fun vehicle(pos: Int, evn: String, sector: String, to: String) =
        FormationVehicle.newBuilder()
            .setPosition(pos)
            .setNumber(pos)
            .setEvn(evn)
            .setSeatsSecond(60)
            .setFromUic(zurich)
            .setToUic(to)
            .addStops(FormationVehicleAt.newBuilder().setUic(zurich).setSectors(sector))
            .addStops(FormationVehicleAt.newBuilder().setUic(to).setSectors(sector))

    private class CountingEngine(val formation: Formation) : BoardDataSource {
        var calls = 0

        override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
            DeparturesResponse.getDefaultInstance()

        override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

        override suspend fun getFormation(request: FormationRequest): Formation {
            calls++
            return formation
        }
    }

    private class CountingPublic(
        val formation: TripFormationGot = TripFormationGot(missing = TripFormationMissing.UNKNOWN),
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
