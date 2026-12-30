package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class GpsFilterTest {
    @get:Rule val rules = SharedRules.use()

    private val here = LL(46.95, 7.44)

    @Test
    fun invalidProviderNumbersNeverReachTheJsonEncoder() {
        val bad = fix(here, 100, acc = Double.NaN)
        assertNull(GpsFilter().filtered(bad))
        assertNull(speedOf(listOf(bad)))
        PaceMeter { error("invalid reading") }.fix(bad)
    }

    @Test
    fun aPreciseFixIsTakenAsItIs() {
        val f = GpsFilter()
        val a = fix(here, 100, acc = 8.0)
        assertSame(a, f.filtered(a)) // untouched
        val b = fix(north(here, 150.0), 105, acc = 12.0)
        assertSame(b, f.filtered(b)) // however far: tracking.ts weighs jumps, not the filter
    }

    @Test
    fun aCoarseFixBarelyMovesAPositionThatIsSure() {
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 8.0))
        val coarse = fix(north(here, 100.0), 101, acc = 80.0, speed = 1.2f, bearing = 10f)
        val e = f.filtered(coarse)!!
        assertTrue("moved ${Geo.distM(here, e.ll)} m", Geo.distM(here, e.ll) < 10) // where you were, give or take
        assertEquals(coarse.t, e.t)
        assertEquals(1.2f, e.speed!!, 0f) // the phone's own course and speed are kept
        assertEquals(10f, e.bearing!!, 0f)
        assertTrue("sure to ${e.acc}", e.acc in 8.0..20.0) // far surer than the fix's own 80 m
    }

    @Test
    fun aCoarseFixFollowsWhereYouWereNotSure() {
        // nothing precise to hold on to, and a while since: the fix counts for more as time passes
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 60.0))
        val e = f.filtered(fix(north(here, 120.0), 125, acc = 60.0))!!
        val moved = Geo.distM(here, e.ll)
        assertTrue("moved $moved m", moved in 30.0..120.0)
    }

    @Test
    fun aCoarseStrayIsLeftOutUntilOthersAgree() {
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 8.0))
        val far = north(here, 2000.0)
        assertNull(f.filtered(fix(far, 101, acc = 100.0))) // one coarse fix 2 km away: a stray
        assertNull(f.filtered(fix(north(far, 20.0), 102, acc = 100.0))) // only 1 s later: not yet
        val agreed =
            f.filtered(fix(north(far, 10.0), 104, acc = 100.0)) // 3 s after the first, as precise as 150 m: yes
        assertNotNull(agreed)
    }

    @Test
    fun threeOfAnyPrecisionAgree() {
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 8.0))
        val far = north(here, 3000.0)
        assertNull(f.filtered(fix(far, 101, acc = 300.0)))
        assertNull(f.filtered(fix(north(far, 30.0), 101, acc = 300.0).copy(t = 101_500)))
        assertNotNull(f.filtered(fix(north(far, 10.0), 102, acc = 300.0)))
    }

    @Test
    fun afterAGapTheNextFixIsWhereYouAre() {
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 8.0))
        val far = north(here, 5000.0)
        val e = f.filtered(fix(far, 140, acc = 120.0)) // 40 s without a fix (a tunnel)
        assertNotNull(e)
        assertEquals(0.0, Geo.distM(far, e!!.ll), 0.01)
    }

    @Test
    fun anOlderFixStartsAfresh() {
        val f = GpsFilter()
        f.filtered(fix(here, 100, acc = 8.0))
        val e = f.filtered(fix(north(here, 500.0), 90, acc = 100.0)) // clock went back: nothing of before holds
        assertEquals(500.0, Geo.distM(here, e!!.ll), 0.5)
    }

    @Test
    fun speedOfFixes() {
        // the phone's own speed with the newest
        assertEquals(1.5, speedOf(listOf(fix(here, 0), fix(here, 3, speed = 1.5f)))!!, 1e-6)
        // else the line that fits: 10 m/s east
        val run = (0..6).map { k -> Fix(GpsFilter.offset(here, 10.0 * k * 2, 0.0), 5.0, k * 2000L) }
        assertEquals(10.0, speedOf(run)!!, 0.6)
        // standing (the scatter of fixes alone) is no speed
        val still =
            listOf(0.0, 3.0, -2.0, 4.0, -3.0, 1.0).mapIndexed { k, d ->
                Fix(GpsFilter.offset(here, d, -d / 2), 8.0, k * 2000L)
            }
        assertTrue(speedOf(still)!! < 1.0)
        // too few
        assertNull(speedOf(listOf(fix(here, 0))))
        assertNull(speedOf(emptyList()))
        // two fixes at one moment: no speed rather than infinity
        assertNull(speedOf(listOf(fix(here, 5), fix(north(here, 90.0), 5))))
    }

    @Test
    fun estimateNamesWhatItDid() {
        val f = GpsFilter()
        val first = f.update(fix(here, 100, acc = 8.0))
        assertTrue(first.taken && first.raw)
        val second = f.update(fix(north(here, 100.0), 101, acc = 80.0))
        assertTrue(second.taken && !second.raw)
        assertFalse(f.update(fix(north(here, 3000.0), 102, acc = 100.0)).taken)
        f.reset()
        assertTrue(f.update(fix(north(here, 3000.0), 103, acc = 100.0)).raw) // reset: afresh
    }
}

/**
 * The filter in front of the tracker: a few coarse strays on a walk are not counted as leaving the route. (A long spell
 * without a precise fix lets the filter's doubt grow until fixes count again: the web's behaviour, ported as is.)
 */
class FilteredTrackingTest {
    @get:Rule val rules = SharedRules.use()

    private val m = TestTrips.model()
    private val cum = Geo.cumKm(TestTrips.accessLine)

    private fun onWalk(share: Double) = Geo.pointAtKm(TestTrips.accessLine, cum, cum.last() * share)!!

    /**
     * The fixes of a walk along the access path, then two coarse ones (a street canyon) 400 m north and south of it.
     */
    private fun fixes(): List<Fix> {
        val good = (0..3).map { k -> fix(onWalk(0.3 + 0.03 * k), T + 30 + k * 3L, 8.0) }
        val strays =
            listOf(1.0, -1.0).mapIndexed { k, s ->
                fix(north(onWalk(0.5), s * 400.0), T + 42 + k * 3L, 120.0)
            }
        return good + strays
    }

    private fun follow(filtered: Boolean): Track? {
        val tracker = Tracker()
        val filter = GpsFilter()
        for (f in fixes()) {
            val used = if (filtered) filter.filtered(f) else f
            if (used != null) tracker.update(m, used, f.t + 500)
        }
        return tracker.track
    }

    @Test
    fun coarseStraysAreNotCountedTowardsLeavingTheRoute() {
        val t = follow(filtered = true)!!
        assertEquals(0, t.offCount)
        assertTrue("still along the walk: ${t.snap.d} m off", t.snap.d < 60)
        assertEquals(0, t.snap.i)
    }

    @Test
    fun withoutTheFilterTheSameFixesCountAsLeavingIt() {
        val t = follow(filtered = false)!!
        assertTrue("the stray was taken: ${t.offCount}", t.offCount >= 1)
        assertFalse(t.off) // (one fix is not leaving the route)
    }
}
