package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.BoardDataSource
import app.omniroute.santiago.board.CoachPickMissing
import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.FormationMissing
import app.omniroute.santiago.board.boardingCoachesOf
import app.omniroute.santiago.board.coachesFor
import app.omniroute.santiago.board.loadFormationWithRetries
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
import org.junit.Assert.assertNull
import org.junit.Test

class BoardingStripTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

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
        assertNull(t.occupancy)
    }

    @Test
    fun aDelayKeepsTheStripButAPlatformChangeRenewsIt() {
        val planned = rideOf(trainLeg()).boardingTrain()!!
        val late = rideOf(trainLeg(from = call(zurich, "Zürich HB", 1, 0, live = 240))).boardingTrain()!!
        assertEquals(planned.key, late.key)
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
    fun aCoupledHeadsignNeedsAStayOnBoardContinuation() {
        val first = trainLeg { setHeadsign("Brig | Domodossola (I)") }
        fun branch(stay: Boolean) =
            trainLeg(from = call(bern, "Bern", 1, 3700)) {
                setStayOnBoard(stay).setHeadsign("Domodossola")
            }
        assertNull(rideOf(first, branch(false)).split)
        val split = requireNotNull(rideOf(first, branch(true)).split)
        assertEquals("Bern", split.at)
        assertEquals("Domodossola", split.destination)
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
        val cache = FormationCache()
        val train = rideOf(trainLeg()).boardingTrain()!!
        suspend fun load() =
            loadFormationWithRetries(
                engine,
                train.operator,
                train.serviceDate,
                train.number,
                cache = cache,
                retryDelaysMs = LongArray(0),
            ) {}
        val state = load()
        load()
        // one engine call for the train however often the strip (or the trip sheet) asks
        assertEquals(1, engine.calls)
        val view = stopFormationFor(state, train.uic, train.sectors, train.toUic)
        val coaches = boardingCoachesOf(view, train.uic, train.platformLabel, travelClass = 2, wheelchair = false)
        assertEquals(listOf("B"), coaches.pickSectors)
        assertEquals(listOf(false, true), coaches.coaches.map { it.recommended })
        assertEquals("7", coaches.platformLabel)

        // The section still selects the right portion if the onward stop is unknown.
        fun picks(section: String) =
            coachesFor(requireNotNull(stopFormationFor(state, train.uic, null, section = section).coaches), 2, false)
        assertEquals(setOf(0), picks("Chur").picks)
        assertEquals(CoachPickMissing.PORTION, picks("Basel").missing)
    }

    @Test
    fun timetableSectorsStandWhenNoCoachOrderIsPublished() = runBlocking {
        val engine = CountingEngine(Formation.getDefaultInstance())
        val train = rideOf(trainLeg()).boardingTrain()!!
        val state =
            loadFormationWithRetries(
                engine,
                train.operator,
                train.serviceDate,
                train.number,
                cache = FormationCache(),
                retryDelaysMs = LongArray(0),
            ) {}
        assertEquals(1, engine.calls)
        assertEquals(FormationLoadState.Unavailable(FormationMissing.NONE), state)
        val view = stopFormationFor(state, train.uic, train.sectors, train.toUic)
        assertNull(view.coaches)
        assertEquals(listOf("A", "B", "C", "D"), view.sectors)
        assertEquals(FormationMissing.NONE, view.missing)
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
}
