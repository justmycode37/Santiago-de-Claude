package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import kante.v1.OnboardRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test

/** Where another way begins, by the shared rule and what Android tells it of the trip. */
class PlanStartTest {
    @get:Rule val rules = SharedRules.use()

    private val m = TestTrips.model()
    private val onWalk = LL(TestTrips.LAT, 7.4413)

    private fun TripModel.start(tracker: Tracker, here: LL? = null, now: Long = T * 1000) =
        startOnward(tracker.view!!, here, now)

    private fun at(tS: Long, trip: TripModel = m) =
        Tracker(startsElsewhere = false).also { it.update(trip, null, tS * 1000) }

    private fun bus(next: Int) =
        PlanStart.Aboard(
            OnboardRef.newBuilder().setTripId("trip-10").setServiceDate("2027-01-15").setNextSeq(next).build(),
        )

    private val PlanStart?.place
        get() = (this as PlanStart.At).place

    @Test
    fun withoutAPositionTheTimetableHasThemOnTheBus() {
        assertEquals(bus(4), m.start(at(T + 400)))
        assertEquals("past Beta", bus(5), m.start(at(T + 700)))
        val passed = m.start(at(T + 400), now = (T + 661) * 1000) as PlanStart.Aboard
        assertFalse("the engine finds the next one itself", passed.vehicle.hasNextSeq())
    }

    @Test
    fun aPositionAlongTheRideHasThemOnTheBus() {
        val tracker = Tracker(startsElsewhere = false)
        val seen = mutableListOf<Fix>()
        for (k in 5L..150L step 5) {
            val now = T + 300 + k
            seen += fix(Geo.lerp(TestTrips.stopA, TestTrips.stopB, k / 300.0), now)
            tracker.update(m, seen.last(), now * 1000, recent = seen)
        }
        assertEquals(bus(4), m.start(tracker, seen.last().ll))
    }

    @Test
    fun aBusThatDoesNotRunIsNoStart() {
        val cancelled = TestTrips.model(TestTrips.journey(TestTrips.ride().toBuilder().setCancelled(true).build()))
        assertNull(cancelled.start(at(T + 400, cancelled)))
    }

    @Test
    fun afterTheRideWithoutAPositionItIsTheStopTheyGotOffAt() {
        val from = m.start(at(T + 950)).place
        assertEquals("st:Gamma", from.id)
        assertEquals("Gamma", from.name)
        assertEquals(TestTrips.stopC.coord(), from.pos)
    }

    @Test
    fun aGoodPositionGoesBeforeTheTimetableAndIsStillKnownOnceItIsOld() {
        val tracker = Tracker(startsElsewhere = false)
        val seen = fix(onWalk, T + 60)
        tracker.update(m, seen, (T + 60) * 1000)
        val here = north(onWalk, 20.0)
        assertEquals(here.coord(), m.start(tracker, here).place.pos)
        tracker.update(m, seen, (T + 280) * 1000)
        assertEquals(onWalk.coord(), m.start(tracker).place.pos)
    }
}
