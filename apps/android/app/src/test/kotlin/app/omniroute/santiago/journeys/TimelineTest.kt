package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.SharedRules
import kante.v1.Journey
import kante.v1.PlaceRef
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
                .through("st:B" to 0, "st:D" to 60)
        assertEquals(1200 - 900 - 60 - 100, journey.transfers().single().spare)
        fun later(c: StopCall, s: Int) = c.toBuilder().setArr(c.arr + s).setDep(c.dep + s).build()
        val live = vehicle("a", a[0], a[1], stop("X", 3, 400, 410), later(a[2], 60))
        val restored = journey.hearing(live)
        val ride = restored.rides()[0]
        assertEquals(listOf("A", "B", "X", "C", "D"), ride.stops.map { it.quay.stationName })
        assertEquals("B", ride.vias[0].passing!!.quay.stationName)
        assertEquals(Stopover("D", 60), ride.vias[1])
        val onward = vehicle("a2", stop("C", 1, dep = 670), stop("D", 2, arr = 1100))
        val late = restored.hearing(onward)
        assertEquals(-60, late.transfers().single().spare)
        assertEquals(listOf(T + 1100, T + 1200), late.getLegs(2).walk.let { listOf(it.dep, it.arr) })
    }
}
