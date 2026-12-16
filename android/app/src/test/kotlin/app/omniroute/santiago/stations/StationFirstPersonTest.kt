package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.StopRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot

/** First person, the play-through's clock, tapping a platform and following a position, on the made-up station. */
class StationFirstPersonTest {
    private val F get() = StationRouterTest.F
    private val prefs = Prefs(day = StationRouterTest.DAY)
    private val p1 = Endpoint.Stop(StopRef("0000001", "1"))
    private val p3 = Endpoint.Stop(StopRef("0000001", "3"))
    private val entrance = Endpoint.Entrance("Station square")

    private fun route(a: Endpoint, b: Endpoint, p: Prefs = prefs) = requireNotNull(StationRouter.route(F, a, b, p))
    private fun near(a: Double, b: Double, eps: Double = 1e-6) = assertEquals(b, a, eps)

    // MARK: the clock

    @Test fun clockDurationsAreTheWebViewsCappedOnes() {
        val r = route(entrance, p1)
        for (pov in listOf(false, true)) {
            val c = StationPlayClock(r, F::z, pov)
            assertTrue(c.pieces.isNotEmpty())
            var t = 0.0
            for (pc in c.pieces) {
                near(pc.t0, t)
                val d = pc.t1 - pc.t0
                val s = r.steps[pc.step]
                assertTrue(s.kind != StepKind.ARRIVE)
                val (lo, hi) = when {
                    pov && pc.conn -> 3.0 to 14.0
                    pov -> 1.5 to 30.0
                    pc.conn -> 2.5 to 5.0
                    else -> 1.2 to 9.0
                }
                assertTrue("$d in $lo…$hi", d in (lo - 1e-9)..(hi + 1e-9))
                val speed = if (pov) StationPlayClock.POV_SPEED else StationPlayClock.PLAY_SPEED
                near(d, (s.seconds / speed).coerceIn(lo, hi))
                t = pc.t1
            }
            near(c.total, t)
        }
    }

    @Test fun clockPosesGoFromStartToEndAndOnlyForward() {
        val r = route(p1, p3)
        val c = StationPlayClock(r, F::z, false)
        val first = c.poseAt(0.0)
        near(first.point.x, r.points.first().x); near(first.point.y, r.points.first().y)
        val last = c.poseAt(c.total)
        near(last.point.x, r.points.last().x, 1e-6); near(last.point.y, r.points.last().y, 1e-6)
        var prev = -1.0
        var t = 0.0
        while (t <= c.total) {
            val p = c.poseAt(t)
            assertTrue("along goes forward at $t", p.along >= prev - 1e-9)
            prev = p.along
            t += c.total / 200
        }
    }

    @Test fun timeAtAlongInvertsThePose() {
        val r = route(entrance, p1)
        val c = StationPlayClock(r, F::z, true)
        val end = r.dists.last()
        for (k in 1..9) {
            val a = end * k / 10
            near(c.poseAt(c.timeAtAlong(a)).along, a, 0.05)
        }
        near(c.timeAtAlong(end), c.total)
        near(c.timeAtAlong(0.0), 0.0)
    }

    @Test fun timeOfStepIsWhereItsPieceStarts() {
        val r = route(p1, p3)
        val c = StationPlayClock(r, F::z, false)
        for (pc in c.pieces) near(c.timeOfStep(pc.step), pc.t0)
        near(c.timeOfStep(r.steps.size - 1), c.total)
    }

    // MARK: first person

    @Test fun cameraLooksWhereItIsTold() {
        val eye = doubleArrayOf(10.0, 1.65, -14.0)
        for (look in listOf(StationFirstPerson.Look.of(0.3, -0.2), StationFirstPerson.Look.of(-2.5, 0.1), StationFirstPerson.Look.plan(PI / 2))) {
            val c = StationFirstPerson.camera(eye, look, 50.0)
            assertTrue(c.firstPerson)
            val e = c.eye()
            near(e[0], eye[0], 1e-9); near(e[1], eye[1], 1e-9); near(e[2], eye[2], 1e-9)
            val back = StationFirstPerson.lookOf(c)
            near(back.x, look.x, 1e-9); near(back.y, look.y, 1e-9); near(back.z, look.z, 1e-9)
        }
    }

    @Test fun planDirectionsAreWorldDirections() {
        // north in plan (π/2 from east) is −z in the world
        val n = StationFirstPerson.Look.plan(PI / 2)
        near(n.x, 0.0, 1e-12); near(n.z, -1.0, 1e-12)
        val e = StationFirstPerson.Look.plan(0.0)
        near(e.x, 1.0, 1e-12); near(e.z, 0.0, 1e-12)
    }

    @Test fun lookingRoundKeepsTheEye() {
        val c = StationFirstPerson.camera(doubleArrayOf(1.0, 2.0, 3.0), StationFirstPerson.Look.of(0.4, 0.0), 50.0)
        val d = c.lookedAround(1.0, 3.0)
        val a = c.eye(); val b = d.eye()
        for (i in 0..2) near(a[i], b[i], 1e-9)
        assertTrue(d.pitch <= StationCamera.POV_PITCH + 1e-12)
        // the orbit limits are not a first-person camera's
        assertEquals(0.6, c.clamped().distance, 1e-12)
    }

    @Test fun lookAheadIsPitchedAtMostTwentyDegrees() {
        val r = route(entrance, p1)
        var along = 0.0
        val end = r.dists.last()
        while (along < end) {
            val eye = StationFirstPerson.eye(r.pointAt(along), F::z)
            val k = r.steps[StationFirstPerson.stepAt(r, along)].kind
            StationFirstPerson.want(r, F::z, eye, along, k)?.let { assertTrue(abs(it.pitch) <= StationFirstPerson.MAX_PITCH + 1e-9) }
            along += 0.7
        }
    }

    @Test fun lookAheadOnTheStairsDownLooksDown() {
        // the square to platform 1 goes down the stairs (0, −30, 0) → (0, −24, −1) first
        val r = route(entrance, p1)
        val i = r.steps.indexOfFirst { it.kind == StepKind.STAIRS && it.dir == "down" }
        assertTrue(i >= 0)
        // half a metre into the flight itself (the step starts with the few metres to its top)
        val st = r.steps[i]
        val k = (st.from until st.to).first { r.points[it + 1].level != r.points[it].level }
        val along = r.dists[k] + 0.5
        val eye = StationFirstPerson.eye(r.pointAt(along), F::z)
        val w = requireNotNull(StationFirstPerson.want(r, F::z, eye, along, StepKind.STAIRS))
        assertTrue("looks down: ${w.pitch}", w.pitch < -0.05)
    }

    @Test fun aimAlongSkipsALiftShaft() {
        val pts = listOf(XYL(0.0, 0.0, 0.0), XYL(0.0, 0.0, 1.0), XYL(0.0, 10.0, 1.0))
        val r = StationRouter.Route(pts, listOf(0, 1, 2), 10, 30, emptyList(), listOf(0.0, 0.0, 10.0), listOf(-1, -1), 0.0, 0.0)
        val l = requireNotNull(StationFirstPerson.aimAlong(r, 0))
        near(l.z, -1.0, 1e-12) // north
    }

    @Test fun turnsWrapRound() {
        near(StationFirstPerson.turnDegrees(Math.toRadians(170.0), Math.toRadians(-170.0)), 20.0, 1e-9)
        near(StationFirstPerson.turnDegrees(0.0, Math.toRadians(-90.0)), -90.0, 1e-9)
        val a = StationFirstPerson.Look.of(Math.toRadians(170.0), 0.0)
        val b = StationFirstPerson.Look.of(Math.toRadians(-170.0), 0.0)
        val m = StationFirstPerson.turnTowards(a, b, 100.0)
        near(StationFirstPerson.wrap(m.yaw - b.yaw), 0.0, 1e-6)
        // a small step turns the short way (through 180°), not back through 0°
        val s = StationFirstPerson.turnTowards(a, b, 0.05)
        assertTrue(abs(StationFirstPerson.wrap(s.yaw - Math.toRadians(180.0))) < Math.toRadians(10.0))
    }

    @Test fun fieldOfViewStaysInItsRange() {
        near(StationFirstPerson.fovFor(2.0), 38.0, 1e-9)
        val tall = StationFirstPerson.fovFor(0.5)
        assertTrue(tall > 38 && tall <= 75)
        near(StationFirstPerson.fovFor(0.1), 75.0, 1e-9)
    }

    @Test fun cueNamesTheNextChangeOfFloorWithItsDistance() {
        val r = route(p1, p3)
        val c = requireNotNull(StationFirstPerson.cueAhead(r, 0.0))
        val s = r.steps[c.step]
        assertTrue(s.kind != StepKind.WALK || (s.turn != null && s.turn != StationRouter.Turn.STRAIGHT) || s.kind == StepKind.ARRIVE)
        assertEquals(Math.round(r.distanceOfStep(c.step)).toInt(), c.metres)
        // past the last change only the arrival is left
        val atEnd = StationFirstPerson.cueAhead(r, r.dists.last())
        assertEquals(StepKind.ARRIVE, atEnd?.kind)
        assertEquals(0, atEnd?.metres)
    }

    @Test fun stepAtAlongFollowsTheSteps() {
        val r = route(p1, p3)
        assertEquals(0, StationFirstPerson.stepAt(r, 0.0))
        for (i in r.steps.indices) {
            if (r.steps[i].kind == StepKind.ARRIVE) continue
            val a = r.distanceOfStep(i)
            val s = StationFirstPerson.stepAt(r, a + 0.01)
            // a step of no length (a lift) gives way to the one after it at the same place
            assertTrue(s >= i)
            assertEquals(a, r.distanceOfStep(s), 1e-6)
        }
        assertEquals(StepKind.ARRIVE, r.steps[StationFirstPerson.stepAt(r, r.dists.last())].kind)
    }

    // MARK: tapping a platform

    @Test fun aRayThroughTheMiddleGoesAlongTheView() {
        val c = StationCamera(5.0, 0.0, -14.0, 50.0, 0.4, 0.9)
        val ray = StationPick.ray(c, 200f, 100f, 400f, 200f)
        val e = c.eye()
        val fx = c.targetX - e[0]; val fy = c.targetY - e[1]; val fz = c.targetZ - e[2]
        val l = Math.sqrt(fx * fx + fy * fy + fz * fz)
        near(ray.dx, fx / l, 1e-9); near(ray.dy, fy / l, 1e-9); near(ray.dz, fz / l, 1e-9)
    }

    @Test fun aRayAgreesWithTheProjection() {
        val c = StationCamera(0.0, 0.0, 0.0, 120.0, 0.7, 0.8)
        val w = 600f; val h = 900f
        val m = c.viewProjection(w, h)
        val ray = StationPick.ray(c, 123f, 456f, w, h)
        // a point down the ray lands on the pixel it came from
        val t = 80.0
        val p = StationCamera.project(m, (ray.ox + ray.dx * t).toFloat(), (ray.oy + ray.dy * t).toFloat(), (ray.oz + ray.dz * t).toFloat(), w, h)!!
        near(p[0].toDouble(), 123.0, 0.05); near(p[1].toDouble(), 456.0, 0.05)
    }

    @Test fun tapOnAPlatformFindsItsRefs() {
        // looking almost straight down at platform 1/2 (y 10…18), at x = 0, y = 14
        val c = StationCamera(0.0, 0.0, -14.0, 60.0, 0.0, 1.55)
        val ray = StationPick.ray(c, 100f, 100f, 200f, 200f)
        val hit = requireNotNull(StationPick.platform(F, ray, 1.0))
        assertEquals(listOf("1", "2"), hit.refs)
        assertEquals(listOf("1", "2"), StationPick.choosable(F, hit))
        assertTrue(abs(hit.y - 14) < 0.5)
        // between the platforms there are tracks: nothing to choose
        val c2 = c.copy(targetZ = 0.0)
        assertNull(StationPick.platform(F, StationPick.ray(c2, 100f, 100f, 200f, 200f), 1.0))
        // a floor lifted away cannot be tapped
        assertNull(StationPick.platform(F, ray, 1.0, focusHi = -1.0))
    }

    @Test fun pointInPolygonIsEvenOdd() {
        val sq = listOf(XY(0.0, 0.0), XY(10.0, 0.0), XY(10.0, 10.0), XY(0.0, 10.0))
        assertTrue(StationPick.inside(sq, 5.0, 5.0))
        assertFalse(StationPick.inside(sq, 15.0, 5.0))
        assertFalse(StationPick.inside(sq, -0.1, 5.0))
    }

    // MARK: where you are

    @Test fun aFixOnTheWaySetsTheStepAfterTwoFixesOr3m() {
        val r = route(p1, p3)
        val i = r.steps.indices.last { r.steps[it].kind != StepKind.ARRIVE && r.steps[it].len >= 5 }
        val st = r.steps[i]
        val a = r.distanceOfStep(i)
        val pIn = r.pointAt(a + 1.0)
        val t = StationHereTracker()
        // one fix 1 m into it: not yet; the second: yes
        assertNull(t.fix(r, 0, pIn.x, pIn.y, pIn.level, 5.0, 100_000))
        assertEquals(i, t.fix(r, 0, pIn.x, pIn.y, pIn.level, 5.0, 101_000))
        // 3 m into it: at once
        val far = r.pointAt(a + 3.5)
        val t2 = StationHereTracker()
        assertEquals(i, t2.fix(r, 0, far.x, far.y, far.level, null, 100_000))
        assertTrue(st.len >= 5)
    }

    @Test fun aFixIsIgnoredOffTheWayTooCoarseOrJustAfterAManualStep() {
        val r = route(p1, p3)
        val i = r.steps.indices.last { r.steps[it].kind != StepKind.ARRIVE && r.steps[it].len >= 5 }
        val p = r.pointAt(r.distanceOfStep(i) + 3.5)
        val t = StationHereTracker()
        assertNull(t.fix(r, 0, p.x + 200, p.y, p.level, 5.0, 100_000))
        assertNull(t.fix(r, 0, p.x, p.y, p.level, 60.0, 100_000))
        t.manual(100_000)
        assertNull(t.fix(r, 0, p.x, p.y, p.level, 5.0, 110_000))
        assertEquals(i, t.fix(r, 0, p.x, p.y, p.level, 5.0, 121_000))
    }

    @Test fun snapKeepsToTheFloorGiven() {
        val r = route(entrance, p1)
        val t = StationHereTracker()
        val mid = r.pointAt(r.dists.last() / 2)
        val (along, d) = requireNotNull(t.snap(r, mid.x, mid.y, null))
        assertTrue(d < 1e-6)
        assertTrue(abs(along - r.dists.last() / 2) < 1.0 || hypot(r.pointAt(along).x - mid.x, r.pointAt(along).y - mid.y) < 1e-6)
        // a floor the way never goes to: nothing to snap to
        assertNull(t.snap(r, mid.x, mid.y, 7.0))
    }

    // MARK: meshes

    @Test fun floorLineAndPuckAreMeshes() {
        val r = route(p1, p3)
        val line = StationGeometry.routeMesh(F, r, StationPalette.LIGHT, 0, 0.0, floorLine = true)
        assertTrue(line.vertexCount > 0 && line.vertexCount % 3 == 0)
        val tube = StationGeometry.routeMesh(F, r, StationPalette.LIGHT, 0, 0.0)
        assertTrue(tube.vertexCount > 0)
        val puck = StationGeometry.hereMesh(StationPalette.DARK)
        assertTrue(puck.vertexCount > 0 && puck.vertexCount % 3 == 0)
        // the floor line lies on the floors it walks (4 cm up), never under the lowest
        val ys = (0 until line.vertexCount).map { line.data[it * MeshData.STRIDE + 1].toDouble() }
        val lowest = r.points.minOf { F.z(it.level) }
        assertTrue(ys.all { it >= lowest + 0.03 })
        for (lv in r.points.map { it.level }.toSet()) assertTrue("on level $lv", ys.any { abs(it - (F.z(lv) + 0.04)) < 1e-3 })
    }
}
