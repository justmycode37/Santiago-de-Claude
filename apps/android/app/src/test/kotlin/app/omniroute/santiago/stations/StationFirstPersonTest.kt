package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.StopRef
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** First person, the play-through's clock, tapping a platform and following a position, on the made-up station. */
class StationFirstPersonTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    private val prefs = Prefs(day = StationRouterTest.DAY)
    private val p1 = Endpoint.Stop(StopRef("0000001", "1"))
    private val p3 = Endpoint.Stop(StopRef("0000001", "3"))
    private val entrance = Endpoint.Entrance("Station square")

    private fun route(a: Endpoint, b: Endpoint, p: Prefs = prefs) = requireNotNull(StationRouter.route(F, a, b, p))

    private fun near(a: Double, b: Double, eps: Double = 1e-6) = assertEquals(b, a, eps)

    // MARK: the clock

    @Test
    fun clockDurationsAreTheWebViewsCappedOnes() {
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
                val (lo, hi) =
                    when {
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

    @Test
    fun clockPosesGoFromStartToEndAndOnlyForward() {
        val r = route(p1, p3)
        val c = StationPlayClock(r, F::z, false)
        val first = c.poseAt(0.0)
        near(first.point.x, r.points.first().x)
        near(first.point.y, r.points.first().y)
        val last = c.poseAt(c.total)
        near(last.point.x, r.points.last().x, 1e-6)
        near(last.point.y, r.points.last().y, 1e-6)
        var prev = -1.0
        var t = 0.0
        while (t <= c.total) {
            val p = c.poseAt(t)
            assertTrue("along goes forward at $t", p.along >= prev - 1e-9)
            prev = p.along
            t += c.total / 200
        }
    }

    @Test
    fun timeAtAlongInvertsThePose() {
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

    @Test
    fun timeOfStepIsWhereItsPieceStarts() {
        val r = route(p1, p3)
        val c = StationPlayClock(r, F::z, false)
        for (pc in c.pieces) near(c.timeOfStep(pc.step), pc.t0)
        near(c.timeOfStep(r.steps.size - 1), c.total)
    }

    // MARK: first person

    @Test
    fun cameraLooksWhereItIsTold() {
        val eye = doubleArrayOf(10.0, 1.65, -14.0)
        for (look in
            listOf(
                StationFirstPerson.Look.of(0.3, -0.2),
                StationFirstPerson.Look.of(-2.5, 0.1),
                StationFirstPerson.Look.plan(PI / 2),
            )) {
            val c = StationFirstPerson.camera(eye, look, 50.0)
            assertTrue(c.firstPerson)
            val e = c.eye()
            near(e[0], eye[0], 1e-9)
            near(e[1], eye[1], 1e-9)
            near(e[2], eye[2], 1e-9)
            val back = StationFirstPerson.lookOf(c)
            near(back.x, look.x, 1e-9)
            near(back.y, look.y, 1e-9)
            near(back.z, look.z, 1e-9)
        }
    }

    @Test
    fun planDirectionsAreWorldDirections() {
        // north in plan (π/2 from east) is −z in the world
        val n = StationFirstPerson.Look.plan(PI / 2)
        near(n.x, 0.0, 1e-12)
        near(n.z, -1.0, 1e-12)
        val e = StationFirstPerson.Look.plan(0.0)
        near(e.x, 1.0, 1e-12)
        near(e.z, 0.0, 1e-12)
    }

    @Test
    fun lookingRoundKeepsTheEye() {
        val c = StationFirstPerson.camera(doubleArrayOf(1.0, 2.0, 3.0), StationFirstPerson.Look.of(0.4, 0.0), 50.0)
        val d = c.lookedAround(1.0, 3.0)
        val a = c.eye()
        val b = d.eye()
        for (i in 0..2) near(a[i], b[i], 1e-9)
        assertTrue(d.pitch <= StationCamera.POV_PITCH + 1e-12)
        // the orbit limits are not a first-person camera's
        assertEquals(0.6, c.clamped().distance, 1e-12)
    }

    @Test
    fun lookAheadIsPitchedAtMostTwentyDegrees() {
        val r = route(entrance, p1)
        var along = 0.0
        val end = r.dists.last()
        while (along < end) {
            val eye = StationFirstPerson.eye(r.pointAt(along), F::z)
            val k = r.steps[StationFirstPerson.stepAt(r, along)].kind
            StationFirstPerson.want(r, F::z, eye, along, k)?.let {
                assertTrue(abs(it.pitch) <= StationFirstPerson.MAX_PITCH + 1e-9)
            }
            along += 0.7
        }
    }

    @Test
    fun lookAheadOnTheStairsDownLooksDown() {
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

    @Test
    fun aimAlongSkipsALiftShaft() {
        val pts = listOf(XYL(0.0, 0.0, 0.0), XYL(0.0, 0.0, 1.0), XYL(0.0, 10.0, 1.0))
        val r =
            StationRouter.Route(
                pts,
                listOf(0, 1, 2),
                10,
                30,
                emptyList(),
                listOf(0.0, 0.0, 10.0),
                listOf(-1, -1),
                0.0,
                0.0,
            )
        val l = requireNotNull(StationFirstPerson.aimAlong(r, 0))
        near(l.z, -1.0, 1e-12) // north
    }

    @Test
    fun turnsWrapRound() {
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

    @Test
    fun fieldOfViewStaysInItsRange() {
        near(StationFirstPerson.fovFor(2.0), 38.0, 1e-9)
        val tall = StationFirstPerson.fovFor(0.5)
        assertTrue(tall > 38 && tall <= 75)
        near(StationFirstPerson.fovFor(0.1), 75.0, 1e-9)
    }

    @Test
    fun cueNamesTheNextChangeOfFloorWithItsDistance() {
        val r = route(p1, p3)
        val c = requireNotNull(StationFirstPerson.cueAhead(r, 0.0))
        val s = r.steps[c.step]
        assertTrue(
            s.kind != StepKind.WALK ||
                (s.turn != null && s.turn != StationRouter.Turn.STRAIGHT) ||
                s.kind == StepKind.ARRIVE,
        )
        assertEquals(Math.round(r.distanceOfStep(c.step)).toInt(), c.metres)
        // past the last change only the arrival is left
        val atEnd = StationFirstPerson.cueAhead(r, r.dists.last())
        assertEquals(StepKind.ARRIVE, atEnd?.kind)
        assertEquals(0, atEnd?.metres)
    }

    @Test
    fun stepAtAlongFollowsTheSteps() {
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

    @Test
    fun aRayThroughTheMiddleGoesAlongTheView() {
        val c = StationCamera(5.0, 0.0, -14.0, 50.0, 0.4, 0.9)
        val ray = StationPick.ray(c, 200f, 100f, 400f, 200f)
        val e = c.eye()
        val fx = c.targetX - e[0]
        val fy = c.targetY - e[1]
        val fz = c.targetZ - e[2]
        val l = Math.sqrt(fx * fx + fy * fy + fz * fz)
        near(ray.dx, fx / l, 1e-9)
        near(ray.dy, fy / l, 1e-9)
        near(ray.dz, fz / l, 1e-9)
    }

    @Test
    fun aRayAgreesWithTheProjection() {
        val c = StationCamera(0.0, 0.0, 0.0, 120.0, 0.7, 0.8)
        val w = 600f
        val h = 900f
        val m = c.viewProjection(w, h)
        val ray = StationPick.ray(c, 123f, 456f, w, h)
        // a point down the ray lands on the pixel it came from
        val t = 80.0
        val p =
            StationCamera.project(
                m,
                (ray.ox + ray.dx * t).toFloat(),
                (ray.oy + ray.dy * t).toFloat(),
                (ray.oz + ray.dz * t).toFloat(),
                w,
                h,
            )!!
        near(p[0].toDouble(), 123.0, 0.05)
        near(p[1].toDouble(), 456.0, 0.05)
    }

    @Test
    fun tapOnAPlatformFindsItsRefs() {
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

    @Test
    fun pointInPolygonIsEvenOdd() {
        val sq = listOf(XY(0.0, 0.0), XY(10.0, 0.0), XY(10.0, 10.0), XY(0.0, 10.0))
        assertTrue(StationPick.inside(sq, 5.0, 5.0))
        assertFalse(StationPick.inside(sq, 15.0, 5.0))
        assertFalse(StationPick.inside(sq, -0.1, 5.0))
    }

    // MARK: where you are

    @Test
    fun aFixOnTheWaySetsTheStepAfterTwoFixesOr3m() {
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

    @Test
    fun aFixIsIgnoredOffTheWayTooCoarseOrJustAfterAManualStep() {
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

    @Test
    fun snapKeepsToTheFloorGiven() {
        val r = route(entrance, p1)
        val t = StationHereTracker()
        val mid = r.pointAt(r.dists.last() / 2)
        val (along, d) = requireNotNull(t.snap(r, mid.x, mid.y, null))
        assertTrue(d < 1e-6)
        assertTrue(
            abs(along - r.dists.last() / 2) < 1.0 ||
                hypot(r.pointAt(along).x - mid.x, r.pointAt(along).y - mid.y) < 1e-6,
        )
        // a floor the way never goes to: nothing to snap to
        assertNull(t.snap(r, mid.x, mid.y, 7.0))
    }

    // MARK: meshes

    @Test
    fun floorLineAndPuckAreMeshes() {
        val r = route(p1, p3)
        val line = StationGeometry.routeMesh(F, r, StationPalette.LIGHT, 0, 0.0, floorLine = true)
        assertTrue(line.vertexCount > 0 && line.vertexCount % 3 == 0)
        val tube = StationGeometry.routeMesh(F, r, StationPalette.LIGHT, 0, 0.0)
        assertTrue(tube.vertexCount > 0)
        val puck = StationGeometry.hereMesh(StationPalette.DARK)
        assertTrue(puck.vertexCount > 0 && puck.vertexCount % 3 == 0)
        // the floor line lies on the floors it walks (4 cm up, with 3.6 cm dark border), never under the lowest
        val ys = (0 until line.vertexCount).map { line.data[it * MeshData.STRIDE + 1].toDouble() }
        val lowest = r.points.minOf { F.z(it.level) }
        assertTrue(ys.all { it >= lowest + 0.03 })
        val highest = r.points.maxOf { F.z(it.level) }
        assertTrue(
            "Walking into the destination must not put the camera inside its pin",
            ys.max() < highest + 0.3,
        )
        assertTrue(
            "The overhead view still has a tall destination pin",
            (0 until tube.vertexCount).any { tube.data[it * MeshData.STRIDE + 1] > highest + 1.6 },
        )
        for (lv in r.points.map { it.level }.toSet()) assertTrue(
            "on level $lv",
            ys.any { abs(it - (F.z(lv) + 0.04)) < 1e-3 },
        )

        // On a step-free route via the ramp (-30, 14, 0) -> (-15, 14, -0.5) -> (0, 14, -1), ramp ribbon vertices stay
        // strictly above the z + 0.05 ramp deck instead of burying at z + 0.04
        val stepFreeRoute = route(p1, p3, Prefs(stepFree = true, day = StationRouterTest.DAY))
        assertTrue(stepFreeRoute.steps.any { it.kind == StepKind.RAMP })
        val rampLine = StationGeometry.routeMesh(F, stepFreeRoute, StationPalette.LIGHT, 1, 0.0, floorLine = true)
        var midRampVerts = 0
        for (v in 0 until rampLine.vertexCount) {
            val o = v * MeshData.STRIDE
            val wx = rampLine.data[o].toDouble()
            val wy = rampLine.data[o + 1].toDouble()
            val wz = rampLine.data[o + 2].toDouble()
            if (wx in -26.0..-4.0 && abs(-wz - 14.0) < 0.6) {
                midRampVerts++
                val deckZ = -5.0 * (wx + 30.0) / 30.0 + 0.05
                assertTrue("Ramp floorLine vertex at x=$wx dipped under ramp deck ($wy <= $deckZ)", wy >= deckZ + 0.015)
            }
        }
        assertTrue("Expected ramp ribbon vertices along x in -26..-4", midRampVerts >= 12)
    }

    @Test
    fun recessedRampExitRightTurnCentersWalkPreservesTrueWallAndClearsJambOnJump() {
        // Models a recessed ramp pocket descending south-west to (5.5, 21.9) just outside an underpass slab whose
        // right-hand cheek wall corner (4.15, 23.1) -> (3.44, 22.8) -> (-4.0, 30.2) sits right beside a wall-hugging
        // right turn into the main underpass.
        val levels = listOf(Station3D.Level(-1.0, -5.0, "Underpass"), Station3D.Level(0.0, 0.0, "Platform"))
        val underpassRing =
            listOf(
                XY(7.2, 20.2),
                XY(4.15, 23.1),
                XY(3.44, 22.8),
                XY(2.75, 23.1),
                XY(-35.0, 60.8),
                XY(-42.0, 53.8),
                XY(-2.0, 13.8),
                XY(10.5, 17.5),
            )
        val platformRing = listOf(XY(-10.0, 10.0), XY(40.0, 10.0), XY(40.0, 55.0), XY(-10.0, 55.0))
        val ramp =
            StationSolid.Connector(
                kind = "ramp",
                pts =
                    listOf(
                        StationSolid.P3(5.56, 21.9, -5.0),
                        StationSolid.P3(16.76, 31.9, -2.9),
                        StationSolid.P3(31.1, 46.8, 0.0),
                    ),
                width = 3.0,
                dir = null,
                levels = listOf(-1.0, 0.0),
                steep = false,
                steps = null,
                xy = null,
                zs = emptyList(),
            )
        val pts =
            listOf(
                XYL(0.0, 18.0, 0.0),
                XYL(31.1, 46.8, 0.0),
                XYL(16.76, 31.9, -0.58),
                XYL(5.56, 21.9, -1.0),
                XYL(2.48, 22.42, -1.0),
                XYL(-4.35, 29.5, -1.0),
                XYL(-12.36, 26.72, -1.0),
                XYL(-14.64, 29.11, -1.0),
                XYL(-28.0, 46.0, -1.0),
            )
        val dists = ArrayList<Double>(pts.size).apply { add(0.0) }
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            dists.add(dists.last() + hypot(b.x - a.x, b.y - a.y))
        }
        val steps =
            listOf(
                StationRouter.Step(StepKind.WALK, 0, 1, 0.0, 0.0, null, 42, 32, "Walk along platform"),
                StationRouter.Step(
                    StepKind.RAMP,
                    1,
                    3,
                    0.0,
                    -1.0,
                    "down",
                    35,
                    30,
                    "Take the ramp down",
                    StationRouter.Turn.AROUND,
                ),
                StationRouter.Step(
                    StepKind.WALK,
                    3,
                    8,
                    -1.0,
                    -1.0,
                    null,
                    46,
                    36,
                    "Turn right through underpass",
                    StationRouter.Turn.RIGHT,
                ),
                StationRouter.Step(StepKind.ARRIVE, 8, 8, -1.0, -1.0, null, 0, 0, "Arrive"),
            )
        val r =
            StationRouter.Route(
                pts,
                pts.indices.toList(),
                dists.last().toInt(),
                98,
                steps,
                dists,
                List(pts.size - 1) { -1 },
                0.0,
                0.0,
            )
        val model = Station3D.Model(key = "u", name = "U", levels = levels, graph = Station3D.Graph(pts, emptyList()))
        val solid =
            StationSolid(
                key = "u",
                name = "U",
                levels = levels,
                slabs =
                    listOf(
                        StationSolid.Slab(-1.0, -5.0, listOf(underpassRing)),
                        StationSolid.Slab(0.0, 0.0, listOf(platformRing)),
                    ),
                walls = emptyList(),
                rooms = emptyList(),
                pins = emptyList(),
                connectors = listOf(ramp),
                tracks = listOf(StationSolid.Track(-1.1, listOf(XY(-10.0, 8.0), XY(40.0, 8.0)), null)),
                labels = emptyList(),
                shell = emptyList(),
                attribution = emptyList(),
            )
        val arch = StationArch(solid, model, r)
        val way = requireNotNull(StationFirstPersonWay.build(arch, r))

        // 1. True cheek wall corner (3.44, 22.8) -> (4.15, 23.1) is preserved intact (never deleted)
        val openWalls = arch.openWallsOn(-1.0)
        assertTrue(openWalls.any { seg -> seg.any { hypot(it.x - 3.44, it.y - 22.8) < 0.2 } })

        // 2. Centered walk shifts away from the 0.45 m wall-hugging line into the open corridor while staying walkable
        val dStep2 = r.dists[3]
        val midTurn = way.pointAt(dStep2 + 8.0)
        assertTrue(arch.walkable(-1.0, midTurn.x, midTurn.y))
        val wallClearance = segDist(midTurn.x, midTurn.y, 2.75, 23.1, -35.0, 60.8)
        assertTrue("Expected centered walk >= 1.8 m off right wall, got $wallClearance", wallClearance >= 1.8)

        // 3. From the recessed ramp foot, want() refuses to stare through the opaque cheek wall
        val footEye = StationFirstPerson.eye(way.pointAt(dStep2), model::z)
        val footLook = requireNotNull(StationFirstPerson.want(r, model::z, footEye, dStep2, StepKind.WALK, way))
        val probeX = footEye[0] + footLook.x * 3.0
        val probeY = -(footEye[2] + footLook.z * 3.0)
        assertFalse(
            "want() looked straight through the cheek wall",
            arch.wallBetween(footEye[0], -footEye[2], probeX, probeY, -1.0),
        )

        // 4. Open platform step 0 stays at d0=0, while recessed underpass turn step 2 advances past the doorway jamb
        near(StationFirstPerson.jumpAlong(r, 0, way), 0.0)
        val jump2 = StationFirstPerson.jumpAlong(r, 2, way)
        assertTrue(
            "Expected jump2 ($jump2) to step 1..3.4 m past ramp foot ($dStep2)",
            jump2 > dStep2 + 0.8 && jump2 <= dStep2 + 3.41,
        )
        val jumpPt = way.pointAt(jump2)
        val ahead12 = way.pointAt(jump2 + 12.0)
        assertTrue(arch.walkable(-1.0, jumpPt.x, jumpPt.y))
        assertFalse(
            "Right turn 12 m ahead still blocked by wall after jump",
            arch.wallBetween(jumpPt.x, jumpPt.y, ahead12.x, ahead12.y, -1.0),
        )
    }
}
