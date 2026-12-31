package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.TimelineWire as Wire
import kante.v1.ChangeLevel
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.OtherWay
import kante.v1.PlaceRef
import kante.v1.SaidChange
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Via
import kante.v1.WalkKind
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/** What the apps do alike with a journey, as Android asks for it. */
class TimelineTest {
    @get:Rule val rules = SharedRules.use()

    private fun stop(name: String, seq: Int, arr: Int? = null, dep: Int? = null): StopCall =
        testCall(name, seq, dep = dep, arr = arr).let {
            it.toBuilder().setQuay(it.quay.toBuilder().setStationId("st:$name")).build()
        }

    private fun leg(id: String, vararg stops: StopCall, through: Boolean = false) =
        ride(id, 0, 0) {
            setFrom(stops.first()).setTo(stops.last()).setStayOnBoard(through)
            addAllIntermediate(stops.drop(1).dropLast(1))
        }

    private fun vehicle(id: String, vararg stops: StopCall): Trip =
        Trip.newBuilder()
            .setTripId(id)
            .setServiceDate("20270115")
            .setLine(testLine())
            .setHeadsign("Away")
            .setNumber("77")
            .addAllCalls(stops.asList())
            .build()

    @Test
    fun anotherVehicleOfTheLineTakesTheRidesPlace() {
        val planned =
            trip(
                    "j",
                    walk(-120, 120),
                    ride("a", 0, 0) {
                        setFrom(stop("A", 5, dep = 0)).setTo(stop("C", 7, arr = 600))
                        addIntermediate(stop("B", 6, arr = 290, dep = 300))
                        setTowards("Old").addOtherWays(OtherWay.getDefaultInstance())
                    },
                    walk(600, 60),
                    leg("z", stop("C", 1, dep = 1200), stop("D", 2, arr = 1800)),
                )
                .changesSaid(stand = true)
                .held()
        val calls =
            arrayOf(
                stop("Before", 0, dep = 200),
                stop("A", 1, arr = 290, dep = 300),
                stop("B", 2, arr = 590, dep = 600),
                stop("C", 3, arr = 900, dep = 910),
            )
        val other = vehicle("b", *calls)

        val result = planned.on(1, other)!!
        val ride = result.getLegs(1).ride
        assertEquals("b", ride.tripId)
        assertEquals("Away", ride.headsign)
        assertEquals("77", ride.number)
        assertEquals(listOf(1, 2, 3), listOf(ride.from.seq, ride.getIntermediate(0).seq, ride.to.seq))
        assertEquals(T + 300, ride.from.dep)
        assertFalse(ride.hasTowards())
        assertEquals(0, ride.otherWaysCount)
        assertFalse("said of the vehicle they are not on", result.hasSaid())
        assertEquals(planned.legsCount, result.legsCount)
        assertEquals(planned.getLegs(3), result.getLegs(3))
        assertEquals("the engine is asked by the planned times", T, result.asHeld(emptyMap()).getLegs(1).ride.dep)
        assertEquals("b", result.asHeld(emptyMap()).getLegs(1).ride.tripId)

        assertNull("a walk", planned.on(0, other))
        assertNull("the one planned", planned.on(1, vehicle("a", *calls)))
        assertNull("it leaves out a stop", planned.on(1, vehicle("b", calls[1], calls[3])))
        assertNull(planned.on(1, other.toBuilder().setCancelled(true).build()))
        assertNull(planned.on(1, other.toBuilder().setLine(testLine(name = "5")).build()))
        assertNull(planned.on(9, other))
    }

    @Test
    fun aRideThatGoesOnAsAnotherTripStaysAsPlanned() {
        val through =
            trip(
                "j",
                leg("a", stop("A", 1, dep = 0), stop("B", 2, arr = 300)),
                leg("a2", stop("B", 1, dep = 310), stop("C", 2, arr = 600), through = true),
            )
        assertNull(through.on(0, vehicle("b", stop("A", 1, dep = 100), stop("B", 2, arr = 400))))
        assertNull(through.on(1, vehicle("b", stop("B", 1, dep = 410), stop("C", 2, arr = 700))))
    }

    private fun Journey.through(vararg vias: Pair<String, Int>) =
        toBuilder()
            .addAllVia(
                vias.map { (id, stay) ->
                    Via.newBuilder().setPlace(PlaceRef.newBuilder().setId(id).setName("a place")).setStayS(stay).build()
                },
            )
            .build()

    private fun Journey.rides() = parts().filterIsInstance<Part.Ride>()

    /** Every kind of place a via can be at: passed on the way, where one gets off, and where one gets on. */
    @Test
    fun eachViaIsSaidAtItsOwnRow() {
        val journey =
            trip(
                    "j",
                    leg("a", stop("A", 1, dep = 0), stop("B", 2, arr = 290, dep = 300), stop("C", 3, arr = 600)),
                    walk(600, 120),
                    leg("b", stop("D", 1, dep = 1500), stop("E", 2, arr = 1800)),
                )
                .through("st:B" to 0, "st:C" to 120, "st:D" to 300)
        val (first, second) = journey.rides()
        assertEquals(listOf("B", "C"), first.vias.map { it.name })
        assertEquals(stop("B", 2, arr = 290, dep = 300), first.vias[0].passing)
        assertEquals(Stopover("C", 120), first.vias[1])
        assertEquals("where the next one is boarded", listOf(Stopover("D", 300, before = true)), second.vias)
        val change = journey.transfers().single()
        assertEquals("both stays", 420, change.stayS)
        assertEquals(900 - 420, change.gap)
        assertEquals(900 - 420 - 120, change.spare)
    }

    @Test
    fun aPlaceReachedOnFootBeforeTheFirstRideIsSaidBeforeIt() {
        val journey =
            trip(
                    "j",
                    walk(-900, 120, WalkKind.WALK_KIND_TO_VIA),
                    walk(-200, 200, WalkKind.WALK_KIND_FROM_VIA),
                    leg("a", stop("A", 1, dep = 0), stop("B", 2, arr = 300)),
                )
                .through("" to 580)
        assertEquals(listOf(Stopover("a place", 580, before = true)), journey.rides().single().vias)
        val legs = journey.course(setOut = true)!!.legs
        assertEquals(T - 780.0, legs[0].finish, 0.0)
        assertEquals("they stay until the second walk", T - 200.0, legs[0].until, 0.0)
        assertEquals(T - 200.0, legs[1].start, 0.0)
    }

    /** A vehicle that stops elsewhere too, one that is late, and one that goes on as another trip. */
    @Test
    fun liveChangesMoveWhatFollowsAndKeepTheVias() {
        val a = arrayOf(stop("A", 1, dep = 0), stop("B", 2, arr = 290, dep = 300), stop("C", 4, arr = 600))
        val through = leg("a2", stop("C", 1, dep = 610), stop("D", 2, arr = 900), through = true)
        val journey =
            trip(
                    "j",
                    leg("a", *a),
                    through,
                    walk(900, 100),
                    leg("b", stop("E", 1, dep = 1200), stop("F", 2, arr = 1500)),
                )
                .held()
                .through("st:B" to 0, "st:D" to 60)
        assertEquals(1200 - 900 - 60 - 100, journey.transfers().single().spare)
        fun later(c: StopCall, s: Int) = c.toBuilder().setArr(c.arr + s).setDep(c.dep + s).build()
        val live = vehicle("a", a[0], a[1], stop("X", 3, 400, 410), later(a[2], 60))
        val restored =
            journey
                .toBuilder()
                .setLegs(0, journey.getLegs(0).toBuilder().setRide(journey.getLegs(0).ride.updated(live)))
                .build()
        val ride = restored.rides()[0]
        assertEquals(listOf("A", "B", "X", "C", "D"), ride.stops.map { it.quay.stationName })
        assertEquals("B", ride.vias[0].passing!!.quay.stationName)
        assertEquals(Stopover("D", 60), ride.vias[1])
        val late =
            restored
                .toBuilder()
                .setLegs(1, leg("a2", stop("C", 1, dep = 670), stop("D", 2, arr = 1100), through = true))
                .build()
        val change = late.transfers().single()
        assertEquals(-60, change.spare)
        val walk = late.course(setOut = true)!!.legs[2]
        assertEquals(T + 1100.0, walk.start, 0.0)
        assertEquals(T + 1200.0, walk.finish, 0.0)
        assertEquals(3, walk.next)
    }

    /** The same on every client: test_via_plan.mts, SeveralViasTests.swift and timeline/tests.rs. */
    @Test
    fun aStayAtAPlaceIsNotCutShortForTheRideOn() {
        for ((dep, level) in listOf(760 to SpareLevel.MISSED, 780 to SpareLevel.TIGHT, 890 to SpareLevel.OK)) {
            val change =
                trip(
                        "j",
                        leg("a", stop("Q", 1, dep = 360), stop("M", 2, arr = 660)),
                        walk(660, 20, WalkKind.WALK_KIND_TO_VIA),
                        walk(740, 30, WalkKind.WALK_KIND_FROM_VIA),
                        leg("b", stop("M", 1, dep = dep), stop("U", 2, arr = 4200)),
                    )
                    .through("" to 60)
                    .transfers()
                    .single()
            assertEquals(60, change.stayS)
            assertEquals(dep - 770, change.spare)
            assertEquals(level, change.level())
        }
    }

    /** A walk measured here in place of the engine's, to another platform, counts as it was measured. */
    @Test
    fun aMovedPlatformIsJudgedByTheNewWalk() {
        val said = SaidChange.newBuilder().setSpareS(50).setTightOverS(200).setMissedOverS(200)
        val planned =
            trip(
                    "j",
                    leg("a", stop("A", 1, dep = 0), stop("B", 2, arr = 600)),
                    walk(600, 150),
                    leg("b", stop("B", 1, dep = 800), stop("C", 2, arr = 900)),
                )
                .toBuilder()
                .setSaid(JourneySaid.newBuilder().addChanges(said.setLevel(ChangeLevel.CHANGE_LEVEL_OK)))
                .build()
                .held()
        assertEquals(50, planned.transfers().single().spare)
        assertEquals(SpareLevel.OK, planned.transfers().single().level())
        val moved = planned.toBuilder().setLegs(1, walk(600, 230)).build().transfers().single()
        assertEquals(-30, moved.spare)
        assertTrue(moved.missed)
        val step = planned.course(setOut = true, etas = mapOf(1 to (T + 810) * 1000L))!!.legs[1]
        assertTrue("from where they are it is too late", step.missed)
        assertEquals(T + 810.0, step.until, 0.0)
    }

    @Test
    fun placesStillAheadAreAskedForWithWhatIsLeftOfTheStay() {
        val journey =
            trip(
                    "j",
                    leg("a", stop("A", 1, dep = 0), stop("B", 2, arr = 600)),
                    walk(600, 60),
                    leg("b", stop("B", 1, dep = 1800), stop("C", 2, arr = 2400), stop("D", 3, arr = 3000)),
                )
                .through("st:B" to 900, "st:C" to 0)
        fun ahead(leg: Int, at: Int, movedOff: Boolean = false, been: Int? = null) =
            journey
                .viasAhead(
                    Wire.Whereabouts(leg = leg, movedOff = movedOff, stopKm = listOf(0.0, 5.0, 9.0)),
                    (T + at) * 1000L,
                    been,
                )
                .map { it.place.id to it.stayS }
        assertEquals(listOf("st:B" to 900, "st:C" to 0), ahead(0, 300))
        assertEquals("a stay begun", listOf("st:B" to 700, "st:C" to 0), ahead(1, 800))
        assertEquals(listOf("st:C" to 0), ahead(2, 1900, movedOff = true))
        // What they say goes before how it looks.
        assertEquals("a stay begun", listOf("st:B" to 700, "st:C" to 0), ahead(1, 800, been = 0))
        assertEquals("not been there", listOf("st:B" to 900, "st:C" to 0), ahead(2, 1900, movedOff = true, been = 0))
        assertEquals(listOf("st:C" to 0), ahead(0, 300, been = 1))
        assertEquals(0, ahead(0, 300, been = 2).size)
        assertEquals(
            "unknown to the journey",
            1,
            journey.toBuilder().clearVia().build().through("st:Z" to 0).viasAhead(null, T * 1000L).size,
        )
    }

    @Test
    fun aStationIsNamedOnceRightAfterItself() {
        fun place(name: String, id: String) = PlaceRef.newBuilder().setName(name).setId(id).build()
        val places = listOf(place("Bern", "st:b"), place("Bern", "st:b"), place("Thun", "st:t"), place("Bern", "st:b"))
        assertEquals(listOf(0, 2, 3), distinct(places))
    }
}
