package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class PaceMeterTest {
    @get:Rule val rules = SharedRules.use()

    private val base = LL(46.95, 7.44)
    private val got = ArrayList<Stretch>()
    private val meter = PaceMeter { got += it }

    /** Fixes every `every` s from `from` to `to` s, going east at `mps` from where `offsetM` is. */
    private fun go(
        from: Int,
        to: Int,
        mps: Double,
        every: Int = 3,
        acc: Double = 8.0,
        speed: Float? = null,
        start: Double = 0.0,
    ) {
        var t = from
        while (t <= to) {
            meter.fix(Fix(GpsFilter.offset(base, start + mps * (t - from), 0.0), acc, t * 1000L, null, speed))
            t += every
        }
    }

    @Test
    fun aWalkIsMeasuredWhenItEnds() {
        go(0, 90, 1.4)
        assertTrue(got.isEmpty()) // still going
        meter.stop() // the fixes end
        assertEquals(1, got.size)
        val s = got[0]
        assertEquals(84.0, s.s, 0.5) // 7 readings of 12 s
        assertEquals(1.4 * 84, s.m, 3.0)
        assertEquals(5.04, s.m / s.s * 3.6, 0.2)
    }

    @Test
    fun ridingOrRunningIsNoWalk() {
        go(0, 90, 8.0) // a vehicle
        meter.stop()
        assertTrue(got.isEmpty())
        go(100, 190, 3.5) // running
        meter.stop()
        assertTrue(got.isEmpty())
    }

    @Test
    fun aWalkThenAVehicleDropsTheWalkSoFar() {
        go(0, 60, 1.4)
        go(63, 120, 9.0, start = 1.4 * 60)
        meter.stop()
        assertTrue("a tram that crawled, then sped up, is not a walk", got.isEmpty())
    }

    @Test
    fun standingIsNoWalk() {
        go(0, 120, 0.1)
        meter.stop()
        assertTrue(got.isEmpty())
    }

    @Test
    fun tooShortOrTooCrookedIsNoWalk() {
        go(0, 30, 1.4) // 24 s: under 45 s
        meter.stop()
        assertTrue(got.isEmpty())
        // wandering on the spot at walking speed: there and back
        val a = GpsFilter.offset(base, 0.0, 0.0)
        val b = GpsFilter.offset(base, 17.0, 0.0)
        var t = 200
        while (t <= 300) {
            meter.fix(Fix(if (((t - 200) / 12) % 2 == 0) b else a, 8.0, t * 1000L))
            t += 12
        }
        meter.stop()
        assertTrue("start to end must lead somewhere", got.isEmpty())
    }

    @Test
    fun aCoarseFixEndsTheStretchAndCountsIt() {
        go(0, 60, 1.4)
        meter.fix(Fix(GpsFilter.offset(base, 90.0, 0.0), 40.0, 63_000L)) // coarser than 25 m
        assertEquals(1, got.size)
        assertEquals(60.0, got[0].s, 0.5)
    }

    @Test
    fun aGapEndsTheStretch() {
        go(0, 60, 1.4)
        go(120, 130, 1.4, start = 200.0) // 60 s without fixes
        assertEquals(1, got.size)
    }

    @Test
    fun theLongWalkIsKeptAsSeveralStretches() {
        go(0, 400, 1.4)
        meter.stop()
        assertTrue(got.size >= 2)
        assertTrue(got.all { it.s <= 180.0 + 12 })
    }

    @Test
    fun thePhonesOwnSpeedCountsWhenItGivesOne() {
        // the fixes scatter, but the phone says 1.3 m/s
        val p = 1.3
        var t = 0
        while (t <= 90) {
            meter.fix(Fix(GpsFilter.offset(base, p * t, if (t % 2 == 0) 3.0 else -3.0), 8.0, t * 1000L, null, 1.3f))
            t += 3
        }
        meter.stop()
        assertEquals(1, got.size)
        assertEquals(1.3, got[0].m / got[0].s, 0.05)
    }

    @Test
    fun dropForgetsTheStretchUnderWay() {
        go(0, 60, 1.4)
        meter.drop()
        meter.stop()
        assertTrue(got.isEmpty())
    }
}

class PaceBookTest {
    @get:Rule val rules = SharedRules.use()

    private fun book(vararg w: Pair<Int, Int>): PaceBook {
        val b = PaceBook()
        w.forEach { (s, m) -> b.add(Stretch(s.toDouble(), m.toDouble()), 100) }
        return b
    }

    @Test
    fun nothingBeforeEnoughWalking() {
        assertNull(PaceBook().usualKmh())
        assertNull(book(200 to 280, 200 to 280).usualKmh()) // two stretches
        assertNull(book(100 to 140, 100 to 140, 100 to 140).usualKmh()) // 5 min of walking
        assertNotNull(book(200 to 280, 200 to 280, 100 to 140).usualKmh())
    }

    @Test
    fun theMiddleOneCountedByHowLongItWas() {
        // 4.32, 5.04 and 5.76 km/h, equally long: the middle one
        assertEquals(5.04, book(200 to 240, 200 to 280, 200 to 320).usualKmh()!!, 0.01)
        // one long stretch at 4.32 outweighs two short ones at 6.48
        assertEquals(4.32, book(400 to 480, 100 to 180, 100 to 180).usualKmh()!!, 0.01)
    }

    @Test
    fun keepsTheNewestAndForgetsTheOld() {
        val b = PaceBook()
        for (d in 1..45) b.add(Stretch(100.0, 130.0), d.toLong())
        assertEquals(40, b.walks.size)
        assertEquals(45L, b.walks.last().day)
        b.add(Stretch(100.0, 130.0), 200) // two months on: everything before is gone
        assertEquals(1, b.walks.size)
    }

    @Test
    fun encodeAndDecode() {
        val b = book(200 to 240, 190 to 280)
        val back = PaceBook.decode(b.encode())
        assertEquals(b.walks, back.walks)
        assertEquals("100:200:240;100:190:280", b.encode())
        // whatever is unreadable is left out
        assertEquals(listOf(Walked(1, 2, 3)), PaceBook.decode("x;1:2:3;a:b:c;5:0:5;1:2").walks)
        assertTrue(PaceBook.decode(null).walks.isEmpty())
        assertTrue(PaceBook.decode("").walks.isEmpty())
    }

    @Test
    fun clearForgets() {
        val b = book(200 to 240)
        b.clear()
        assertTrue(b.walks.isEmpty())
        assertEquals("", b.encode())
    }
}

class PaceStopsTest {
    @get:Rule val rules = SharedRules.use()

    private val stops = listOf(3.0, 4.0, 5.0, 6.0)

    @Test
    fun nearestStop() {
        assertEquals(2, PaceStops.indexOf(4.9, stops))
        assertEquals(0, PaceStops.indexOf(1.0, stops))
        assertEquals(3, PaceStops.indexOf(9.0, stops))
    }

    @Test
    fun movesOnOnlyPastTheHalfwayPointAndTheMargin() {
        assertEquals(1, PaceStops.stopFor(4.5, 1, stops)) // right on the boundary: stays
        assertEquals(1, PaceStops.stopFor(4.6, 1, stops)) // within the margin
        assertEquals(2, PaceStops.stopFor(4.8, 1, stops))
        assertEquals(0, PaceStops.stopFor(3.2, 1, stops))
        assertEquals(1, PaceStops.stopFor(3.5, 1, stops))
        // from the stop above, the same pace holds there until clearly below
        assertEquals(2, PaceStops.stopFor(4.6, 2, stops))
        assertEquals(1, PaceStops.stopFor(4.3, 2, stops))
    }

    @Test
    fun theAppAsksForTheSliderStop() {
        // the slider's km/h stops as the app has them; the walk is faster than the stop in use, clearly
        assertEquals(5.0, Follow.presetFor(4.8, 4.0, stops), 0.0)
        assertEquals(4.0, Follow.presetFor(4.6, 4.0, stops), 0.0) // not yet
        assertEquals(3.0, Follow.presetFor(3.2, 4.0, stops), 0.0)
        assertEquals(4.5, Follow.presetFor(9.0, 4.5, emptyList()), 0.0) // no slider: as it was
    }

    @Test
    fun extremesAndNoStops() {
        assertEquals(3, PaceStops.stopFor(12.0, 0, stops))
        assertEquals(0, PaceStops.stopFor(0.5, 3, stops))
        assertEquals(0, PaceStops.stopFor(5.0, 0, emptyList()))
    }
}
