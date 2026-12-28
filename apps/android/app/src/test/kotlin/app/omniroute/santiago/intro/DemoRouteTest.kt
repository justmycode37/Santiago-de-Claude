package app.omniroute.santiago.intro

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Mode
import kante.v1.WalkKind
import kotlin.math.abs
import kotlin.math.hypot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DemoRouteTest {
    private fun dist(a: P, b: P) = hypot(a.x - b.x, a.y - b.y)

    @Test
    fun theWalksAreAsLongAsTheDemoSays() {
        // "40 m" across Hirschengraben, "100 m" to the main entrance
        assertEquals(40.0, DemoRoute.WALK_1.total, 8.0)
        assertEquals(100.0, DemoRoute.WALK_3.total, 15.0)
    }

    @Test
    fun theTramStopsWhereTheWalksMeetTheTrack() {
        val route = DemoRoute
        assertTrue(route.S0 < route.S1)
        assertTrue(dist(route.TRACK.at(route.S_HG), P(-102.4, -207.2)) < 3)
        assertTrue(dist(route.TRACK.at(route.S_BHF), P(113.0, -127.9)) < 3)
        // the tram door is a few steps from where each walk ends or starts
        assertTrue(dist(route.TRACK.at(route.S0), route.WALK_1.at(route.WALK_1.total)) < 12)
        assertTrue(dist(route.TRACK.at(route.S1), route.WALK_3.at(0.0)) < 20)
    }

    @Test
    fun aPathIsMeasuredAlongItsLength() {
        val p = Path(listOf(P(0.0, 0.0), P(0.0, 10.0), P(10.0, 10.0)))
        assertEquals(20.0, p.total, 1e-9)
        assertEquals(P(0.0, 5.0), p.at(5.0))
        assertEquals(P(5.0, 10.0), p.at(15.0))
        assertEquals(P(10.0, 10.0), p.at(99.0))
        assertEquals(P(0.0, 0.0), p.at(-3.0))
        assertEquals(0.0, p.bearing(2.0), 1e-9) // north
        assertEquals(90.0, p.bearing(18.0), 1e-9) // east
        assertEquals(12.0, p.nearest(P(2.0, 11.0)), 1e-9)
    }

    @Test
    fun lookingAheadSmoothsAZigzag() {
        val zig = Path((0..20).map { P(if (it % 2 == 0) 0.0 else 1.0, it * 2.0) })
        assertEquals(0.0, zig.look(10.0, 12.0), 8.0)
    }

    @Test
    fun anglesTurnTheShortWay() {
        assertEquals(360.0, lerpAngle(350.0, 10.0, .5), 1e-9)
        assertEquals(-180.0, lerpAngle(-170.0, 170.0, .5), 1e-9)
        assertEquals(90.0, lerpAngle(0.0, 90.0, 1.0), 1e-9)
    }

    @Test
    fun theStationModelsFrameIsBern() {
        val c = DemoRoute.coordOf(P(0.0, 0.0))
        assertEquals(46.9488, c.lat, 1e-6)
        assertEquals(7.4391, c.lon, 1e-6)
        val east = DemoRoute.coordOf(P(100.0, 0.0))
        assertEquals(100.0 / (111_320 * Math.cos(Math.toRadians(46.9488))), east.lon - 7.4391, 1e-6)
    }

    @Test
    fun encodedLinesDecodeAsKanteDoes() {
        val pts = DemoRoute.WALK_3.points.map(DemoRoute::coordOf)
        assertEquals(pts, decodePath(encodePath(pts)))
        assertEquals(emptyList<Any>(), decodePath(encodePath(emptyList())))
    }

    @Test
    fun theJourneyIsAWalkATramAndAWalk() {
        val j = DemoJourney.journey
        assertEquals(3, j.legsCount)
        assertTrue(j.getLegs(0).hasWalk())
        assertEquals(WalkKind.WALK_KIND_ACCESS, j.getLegs(0).walk.kind)
        val ride = j.getLegs(1).ride
        assertEquals("9", ride.line.name)
        assertEquals(Mode.MODE_TRAM, ride.line.mode)
        assertEquals("Bern, Hirschengraben", ride.from.quay.stationName)
        assertEquals("Bern, Bahnhof", ride.to.quay.stationName)
        assertEquals("B", ride.from.quay.label)
        assertTrue(decodePath(ride.geometry).size > 10)
        assertEquals(WalkKind.WALK_KIND_EGRESS, j.getLegs(2).walk.kind)
        assertEquals(DemoRoute.WALK_1.points.size, decodePath(j.getLegs(0).walk.geometry).size)
        assertFalse(j.getLegs(2).walk.approximate)
        assertTrue(j.arr > j.dep)
    }

    @Test
    fun theScriptPlaysThreeActsInOrder() {
        val s = DemoScript
        assertEquals(1, s.frame(0.0).act)
        assertEquals(2, s.frame(s.act2At + 1).act)
        assertEquals(3, s.frame(s.act3At + 1).act)
        assertTrue(s.frame(s.endAt + 1).arrived)
        assertFalse(s.frame(s.endAt - 1).arrived)
        assertEquals(DemoCard.Done, s.frame(s.endAt + 5000).card)
        // the cards, in the order the app tells them
        val cards =
            generateSequence(0.0) { it + 50 }
                .takeWhile { it <= s.endAt + 100 }
                .map { s.frame(it).card }
                .fold(emptyList<DemoCard>()) { seen, c -> if (seen.lastOrNull() == c) seen else seen + c }
        assertEquals(DemoCard.entries.toList(), cards)
    }

    @Test
    fun youAreOnTheTramOnlyWhileRiding() {
        val s = DemoScript
        val samples = generateSequence(0.0) { it + 40 }.takeWhile { it <= s.endAt }.map { s.frame(it) }.toList()
        assertTrue(samples.filter { it.onTram }.all { it.act == 2 })
        assertTrue(samples.filter { it.card == DemoCard.Riding }.all { it.onTram })
        assertTrue(samples.filter { it.card == DemoCard.Waiting || it.act != 2 }.none { it.onTram })
    }

    @Test
    fun nothingJumpsFromOnePictureToTheNext() {
        val s = DemoScript
        var last = s.frame(0.0)
        var t = 16.0
        while (t <= s.endAt + 100) {
            val f = s.frame(t)
            assertTrue("moved ${dist(f.you, last.you)} m at $t", dist(f.you, last.you) < 1.5)
            val turn = abs(((f.bearing - last.bearing) % 360 + 540) % 360 - 180)
            assertTrue("turned $turn° at $t", turn < 6)
            assertTrue("zoom at $t", abs(f.zoom - last.zoom) < .05)
            last = f
            t += 16.0
        }
    }

    @Test
    fun theWholeJourneyTakesAboutHalfAMinute() {
        val seconds = DemoScript.endAt / DemoClock.PACE / 1000
        assertTrue("$seconds s", seconds in 18.0..35.0)
    }

    @Test
    fun stillsShowTheEndOfEachAct() {
        val s = DemoScript
        assertEquals(DemoCard.Waiting, s.still(1).card)
        assertTrue(s.still(2).onTram)
        assertEquals(DemoCard.There, s.still(2).card)
        assertTrue(s.still(3).arrived)
        assertTrue(dist(s.still(3).you, DemoRoute.WALK_3.at(DemoRoute.WALK_3.total)) < 1e-9)
    }

    @Test
    fun theClockRunsAtItsPaceAndTwiceAsFastWhileHeld() {
        val c = DemoClock()
        c.advance(100.0)
        assertEquals(300.0, c.ms, 1e-9)
        c.fast = true
        c.advance(50.0)
        assertEquals(600.0, c.ms, 1e-9)
        c.fast = false
        c.advance(10_000.0) // the app was away: no skipping ahead
        assertEquals(900.0, c.ms, 1e-9)
        c.advance(-5.0)
        c.advance(Double.NaN)
        assertEquals(900.0, c.ms, 1e-9)
    }

    @Test
    fun youSitWhereTheMapsPaddedWindowHasItsCentre() {
        val h = 700f
        val top = demoTopInset(h)
        val p = puckPoint(androidx.compose.ui.geometry.Size(400f, h), 1f, top)
        assertEquals(200f, p.x, .5f)
        assertEquals(.62f, p.y / h, .03f)
        // a short screen (a phone held sideways) still has you on the picture
        val q = puckPoint(androidx.compose.ui.geometry.Size(800f, 260f), 1f, demoTopInset(260f))
        assertTrue(q.y in 100f..240f)
    }

    @Test
    fun actProgressAndBarScrubbingMapCleanlyAcrossAllThreeActs() {
        val s = DemoScript
        assertEquals(0.0, s.actStartMs(1), 1e-9)
        assertEquals(s.act2At, s.actStartMs(2), 1e-9)
        assertEquals(s.act3At, s.actStartMs(3), 1e-9)
        assertEquals(s.act2At, s.actEndMs(1), 1e-9)
        assertEquals(s.act3At, s.actEndMs(2), 1e-9)
        assertEquals(s.endAt, s.actEndMs(3), 1e-9)

        val midRide = (s.act2At + s.act3At) / 2.0
        assertEquals(1f, s.actProgress(midRide, 1), 1e-6f)
        assertEquals(0.5f, s.actProgress(midRide, 2), 1e-4f)
        assertEquals(0f, s.actProgress(midRide, 3), 1e-6f)

        // Middle of the visual bar sits directly in Act 2 (Tram 9), and the mapping is invertible
        val midBarMs = s.msForBarFraction(0.5)
        assertEquals(2, s.actAt(midBarMs))
        for (f in listOf(0.0, 0.18, 1.16 / 3.0, 0.5, 1.84 / 3.0, 0.82, 1.0)) {
            val ms = s.msForBarFraction(f)
            assertEquals("round-trip at $f", f.toFloat(), s.barFractionForMs(ms), 1e-4f)
        }
    }
}
