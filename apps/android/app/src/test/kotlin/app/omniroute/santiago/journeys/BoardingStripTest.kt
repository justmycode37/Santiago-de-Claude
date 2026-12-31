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
import app.omniroute.santiago.stations.StationRouterTest
import app.omniroute.santiago.stations.StationTrain
import java.io.IOException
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
import org.junit.Assert.assertTrue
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

    /** A train that turns at Bern: 11, 12 and 13 come in from C to A, and leave as 13, 12 with 13 at C. */
    private fun turning(): Formation {
        fun coach(pos: Int, number: Int, sector: String, from: String, to: String) =
            FormationVehicle.newBuilder()
                .setPosition(pos)
                .setNumber(number)
                .setEvn("e$number")
                .setLengthM(26.4)
                .apply { if (number == 11) setSeatsFirst(60) else setSeatsSecond(90) }
                .setFromUic(from)
                .setToUic(to)
                .addStops(FormationVehicleAt.newBuilder().setUic(bern).setSectors(sector))
        return Formation.newBuilder()
            .addVehicles(coach(1, 11, "C", zurich, bern))
            .addVehicles(coach(2, 12, "B", zurich, bern))
            .addVehicles(coach(3, 13, "A", zurich, bern))
            .addVehicles(coach(1, 13, "C", bern, chur))
            .addVehicles(coach(2, 12, "B", bern, chur))
            .build()
    }

    private val intoBern =
        rideOf(trainLeg(to = call(bern, "Bern", 9, 3600, label = "1", sectors = "A-C"))).inStation(true)!!

    /** The coaches of [ride] as they are drawn at platform 1 of the made-up station, from sector A on. */
    private fun drawn(ride: StationTrain.Ride) =
        StationTrain.others(StationRouterTest.F, null, null, listOf(ride)).single().cars.sortedBy { it.a.x + it.b.x }

    private fun formed(source: BoardDataSource): List<StationTrain.Ride> = runBlocking {
        val seen = mutableListOf<List<StationTrain.Ride>>()
        formRides(listOf(intoBern), source, FormationCache(), LongArray(2)) { seen += it }
        seen.flatten()
    }

    @Test
    fun theTrainYouGetOffStandsInItsPublishedOrder() {
        val engine = CountingEngine(turning())
        val cars = drawn(formed(engine).single())
        assertEquals(1, engine.calls)
        assertEquals(listOf(13, 12, 11), cars.map { it.coach!!.number })
        assertEquals(listOf(2, 2, 1), cars.map { it.coach!!.travelClass })
        assertFalse(cars.any { it.coach!!.recommended })

        // The same formation has the train that leaves in another order.
        val state = FormationLoadState.Loaded(turning())
        assertEquals(listOf(13, 12), stopFormationFor(state, bern, null, chur).coaches!!.map { it.number })
    }

    @Test
    fun aLateFormationStillArrives() {
        val engine = CountingEngine(turning(), failures = 2)
        assertEquals(listOf(13, 12, 11), drawn(formed(engine).single()).map { it.coach!!.number })
        assertEquals(3, engine.calls)
    }

    @Test
    fun theTypicalTrainStaysWhereNoOrderIsKnown() {
        val typical = drawn(intoBern)
        assertTrue(typical.size >= 2)
        assertTrue(typical.all { it.coach == null })
        val unplaced = turning().toBuilder()
        unplaced.vehiclesBuilderList.forEach { it.getStopsBuilder(0).sectors = "N/A" }
        for (published in listOf(Formation.getDefaultInstance(), unplaced.build())) {
            assertEquals(emptyList<StationTrain.Ride>(), formed(CountingEngine(published)))
        }
        assertEquals(emptyList<StationTrain.Ride>(), formed(CountingEngine(turning(), failures = 9)))
    }

    @Test
    fun theTrainOfAPrivateTripIsNeverAskedFor() {
        val engine = CountingEngine(turning(), localOnly = true)
        assertEquals(emptyList<StationTrain.Ride>(), formed(engine))
        assertEquals(0, engine.calls)
    }

    @Test
    fun onlyTrainsThatRunAreAskedForByTheTripYouAreOnThere() {
        val service = intoBern.service!!
        assertEquals("1083", service.number)
        assertTrue(service.arriving)
        val second =
            trainLeg(from = call(bern, "Bern", 1, 3700), to = call(chur, "Chur", 5, 9000)) {
                setTripId("ch:trip:2000").setNumber("2000").setStayOnBoard(true)
            }
        val through = rideOf(trainLeg(), second)
        assertEquals("2000", through.inStation(true)!!.service!!.number)
        assertEquals("1083", through.inStation(false)!!.service!!.number)
        assertEquals(chur, rideOf(second).inStation(false)!!.service!!.toUic)
        assertNull(rideOf(trainLeg { setCancelled(true) }).inStation(true)!!.service)
        assertNull(rideOf(trainLeg { setLine(testLine(Mode.MODE_TRAM, "T", "4")) }).inStation(true)!!.service)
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

    private class CountingEngine(
        val formation: Formation,
        private val failures: Int = 0,
        override val localOnly: Boolean = false,
    ) : BoardDataSource {
        var calls = 0

        override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
            DeparturesResponse.getDefaultInstance()

        override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

        override suspend fun getFormation(request: FormationRequest): Formation {
            calls++
            if (calls <= failures) throw IOException("offline")
            return formation
        }
    }
}
