package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.SharedRules
import kante.v1.OtherWay
import kante.v1.StopCall
import kante.v1.Trip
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
}
