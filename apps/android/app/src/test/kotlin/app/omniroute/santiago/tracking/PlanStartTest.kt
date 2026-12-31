package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import kante.v1.OnboardRef
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

/** Where another way begins, by the shared rule: how Android asks the engine from there. */
class PlanStartTest {
    @get:Rule val rules = SharedRules.use()

    private val m = TestTrips.model()

    private fun start(tS: Long, here: LL? = null, now: Long = tS, fix: Fix? = null): PlanStart? {
        val tracker = Tracker(startsElsewhere = false)
        tracker.update(m, fix, tS * 1000)
        return m.startOnward(tracker.view!!, here, now * 1000)
    }

    @Test
    fun itIsTheBusTheyAreInTheStopTheyGotOffAtOrTheirPosition() {
        val bus = OnboardRef.newBuilder().setTripId("trip-10").setServiceDate("2027-01-15")
        assertEquals(PlanStart.Aboard(bus.setNextSeq(4).build()), start(T + 400))
        val passed = start(T + 400, now = T + 661)
        assertEquals("the engine finds the next one itself", PlanStart.Aboard(bus.clearNextSeq().build()), passed)

        val stop = (start(T + 950) as PlanStart.At).place
        assertEquals(listOf("st:Gamma", "Gamma"), listOf(stop.id, stop.name))
        assertEquals(TestTrips.stopC.coord(), stop.pos)

        val onWalk = LL(TestTrips.LAT, 7.4413)
        val here = north(onWalk, 20.0)
        val position = start(T + 60, here, fix = fix(onWalk, T + 60)) as PlanStart.At
        assertEquals(here.coord(), position.place.pos)
    }
}
