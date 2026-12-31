package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import app.omniroute.santiago.stations.StationTrain.CoachKind
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Tests for shaped 3D coach geometry (body/roof curvature, recessed windows without door claims, class/dining markings,
 * undercarriage, cab justification, conservative GL budget), coach selection on real floors, and [StationFly]
 * transitions.
 */
class StationCoachAndFlyTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    @Test
    fun shapedCoachMeshHasValidNormalsTaperedRoofWindowsAndConservativeBudget() {
        val coaches =
            listOf(
                Coach(1, null, listOf("A"), kind = CoachKind.LOCO),
                Coach(11, 1, listOf("A")),
                Coach(12, 12, listOf("B"), recommended = true),
                Coach(13, null, listOf("B"), kind = CoachKind.RESTAURANT),
                Coach(14, 2, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        val mesh = StationTrain.mesh(F, t, StationPalette.LIGHT, selected = 2, focusSector = "B")
        assertTrue(mesh.vertexCount > 0)
        assertEquals(0, mesh.vertexCount % 3)

        // Conservative GPU budget: under 550 triangles per car even with cabs, windows, bogies, gangways and marks.
        val tris = mesh.vertexCount / 3
        assertTrue("triangle count $tris exceeds budget", tris < t.cars.size * 550)

        var maxWaistWidth = 0f
        var maxCrownWidth = 0f
        var recessedWindowVerts = 0
        var yellowStripeVerts = 0
        var diningStripeVerts = 0
        var smoothRoofNormals = 0

        // Track 1 runs east-west at y = 22 (world z = -22)
        for (i in 0 until mesh.vertexCount) {
            val o = i * MeshData.STRIDE
            val wy = mesh.data[o + 1]
            val wz = mesh.data[o + 2]
            val nx = mesh.data[o + 3]
            val ny = mesh.data[o + 4]
            val nz = mesh.data[o + 5]
            val r = mesh.data[o + 6]
            val g = mesh.data[o + 7]
            val b = mesh.data[o + 8]
            val a = mesh.data[o + 9]

            // Opaque pass requires alpha >= 0.985; every normal must be finite and unit-length.
            assertEquals(1f, a, 1e-4f)
            val nLen = sqrt(nx * nx + ny * ny + nz * nz)
            assertEquals("non-unit normal ($nx, $ny, $nz)", 1f, nLen, 0.02f)

            val lat = abs(wz - (-22f))
            // Only measure coach vertices near the track (sector marks sit on the platform at lat > 1.65)
            if (lat < 1.6f) {
                if (wy in 0.2f..2.2f) maxWaistWidth = maxOf(maxWaistWidth, lat)
                if (wy in 3.45f..3.68f) maxCrownWidth = maxOf(maxCrownWidth, lat)
                // Recessed window panes sit ~3.6 cm inside the 1.45 m outer wall (lat ~ 1.414 m) on both sides
                if (wy in 0.2f..2.4f && lat in 1.38f..1.425f && b > r) recessedWindowVerts++
                // Angled smooth normals on the arched roof shoulders (neither purely horizontal nor purely vertical)
                if (wy > 2.7f && abs(ny) in 0.2f..0.92f && abs(nz) > 0.2f) smoothRoofNormals++
                // SBB 1st-class yellow stripe and dining red stripe
                if (wy > 1.8f && r > 0.88f && g > 0.70f && b < 0.42f) yellowStripeVerts++
                if (wy > 1.8f && r > 0.78f && g < 0.35f && b < 0.38f) diningStripeVerts++
            }
        }

        // Shaped cross-section: roof crown tapers narrower than the coach waist
        assertTrue("expected waist > 1.4m, got $maxWaistWidth", maxWaistWidth > 1.42f)
        assertTrue(
            "expected tapered roof crown < waist, got $maxCrownWidth vs $maxWaistWidth",
            maxCrownWidth < maxWaistWidth - 0.4f,
        )
        assertTrue("expected recessed window glass vertices", recessedWindowVerts >= 24)
        assertTrue("expected smooth angled roof normals", smoothRoofNormals >= 24)
        assertTrue("expected 1st-class yellow markings", yellowStripeVerts >= 12)
        assertTrue("expected dining car red markings", diningStripeVerts >= 12)
    }

    @Test
    fun compositeFirstSecondClassMarksHalfAsMuchYellowAsFullFirstClass() {
        val fullFirst = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(10, 1, listOf("B"))), emptyList()))
        val composite = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(10, 12, listOf("B"))), emptyList()))
        val secondOnly = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(10, 2, listOf("B"))), emptyList()))

        fun countYellow(t: StationTrain.Layout): Int {
            val m = StationTrain.mesh(F, t, StationPalette.LIGHT)
            var n = 0
            for (i in 0 until m.vertexCount) {
                val o = i * MeshData.STRIDE
                if (m.data[o + 6] > 0.9f && m.data[o + 7] > 0.72f && m.data[o + 8] < 0.2f) n++
            }
            return n
        }

        val y1 = countYellow(fullFirst)
        val y12 = countYellow(composite)
        val y2 = countYellow(secondOnly)
        assertEquals(0, y2)
        assertTrue("expected composite yellow ($y12) > 0 and == full first ($y1)", y12 > 0)
        // Full 1st class is 1 strip per side (12 verts); composite splits the band into yellow half + body half (still
        // 12 yellow verts, half the span)
        val m1 = StationTrain.mesh(F, fullFirst, StationPalette.LIGHT)
        val m12 = StationTrain.mesh(F, composite, StationPalette.LIGHT)
        fun yellowSpanX(m: MeshData): Float {
            var lo = Float.POSITIVE_INFINITY
            var hi = Float.NEGATIVE_INFINITY
            for (i in 0 until m.vertexCount) {
                val o = i * MeshData.STRIDE
                if (m.data[o + 6] > 0.9f && m.data[o + 7] > 0.72f && m.data[o + 8] < 0.2f) {
                    lo = minOf(lo, m.data[o + 0])
                    hi = maxOf(hi, m.data[o + 0])
                }
            }
            return hi - lo
        }
        assertTrue(yellowSpanX(m12) < yellowSpanX(m1) * 0.6f)
    }

    @Test
    fun cabsAreOnlyClaimedWhereJustifiedAndLocosKeepShortLength() {
        // Locomotive at one end, dining car at the other end of a partial formation: loco gets dual cabs (18.5 m),
        // dining car gets no cab
        val partial =
            listOf(
                Coach(null, null, listOf("A"), kind = CoachKind.LOCO),
                Coach(21, 2, listOf("B")),
                Coach(null, null, listOf("C"), kind = CoachKind.RESTAURANT),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", partial, emptyList()))
        val locoCar = t.cars.first { it.coach?.kind == CoachKind.LOCO }
        val restCar = t.cars.first { it.coach?.kind == CoachKind.RESTAURANT }
        assertEquals(18.5, locoCar.s1 - locoCar.s0, 1e-6)
        assertTrue(locoCar.noseA && locoCar.noseB)
        assertFalse("dining car must not claim a driving cab", restCar.noseA || restCar.noseB)

        // A single numbered coach does not claim driving cabs at both ends like a locomotive
        val singleCoach = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(8, 1, listOf("B"))), emptyList()))
        assertEquals(1, singleCoach.cars.size)
        assertFalse(singleCoach.cars[0].noseA && singleCoach.cars[0].noseB)
    }

    @Test
    fun offTrackLayoutKeepsMeshAbovePlatformSurface() {
        val noTracks = F.copy(tracks = emptyList()).open()
        val t =
            requireNotNull(
                StationTrain.layout(
                    noTracks,
                    "1",
                    listOf(Coach(11, 2, listOf("A")), Coach(12, 1, listOf("B"))),
                    emptyList(),
                ),
            )
        assertTrue(t.offTrack)
        val m = StationTrain.mesh(noTracks, t, StationPalette.DARK)
        for (i in 0 until m.vertexCount) {
            val y = m.data[i * MeshData.STRIDE + 1]
            assertTrue("off-track vertex dipped below platform: $y", y >= 0.03f)
        }
    }

    @Test
    fun narrowGaugeTrackUsesNarrowSingleDeckProfile() {
        val narrowModel =
            F.copy(tracks = F.tracks.map { if (it.ref == "1") it.copy(kind = "narrow_gauge") else it }).open()
        val t =
            requireNotNull(
                StationTrain.layout(
                    narrowModel,
                    "1",
                    listOf(Coach(1, 2, listOf("A")), Coach(2, 1, listOf("B"))),
                    emptyList(),
                ),
            )
        assertTrue(t.narrow)
        val m = StationTrain.mesh(narrowModel, t, StationPalette.LIGHT)
        var maxY = Float.NEGATIVE_INFINITY
        for (i in 0 until m.vertexCount) maxY = maxOf(maxY, m.data[i * MeshData.STRIDE + 1])
        // Narrow-gauge single-deck roof (~2.95 m over platform) is lower than standard double-deck (~3.70 m)
        assertTrue("expected lower narrow-gauge roof, got $maxY", maxY in 2.75f..3.10f)
    }

    @Test
    fun singleCoachFocusDoesNotStretchToDistantWalkSector() {
        val coaches =
            (1..8).map { i ->
                val sec =
                    when {
                        i <= 3 -> "A"
                        i <= 5 -> "B"
                        else -> "C"
                    }
                Coach(10 + i, 2, listOf(sec), recommended = i == 1)
            }
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        // Walk targets sector A (x ~ -40), traveller inspects coach index 7 in sector C (x ~ +65)
        val f = requireNotNull(StationTrain.focus(t, sector = "A", coachIndex = 7))
        assertEquals(1, f.cars.size)
        val spanX = f.points.maxOf { it.x } - f.points.minOf { it.x }
        assertTrue("single coach focus stretched too wide ($spanX m)", spanX < 45.0)
    }

    @Test
    fun coachSelectionRespectsRealFloorsAndStepsInPlatformOrder() {
        val s = StationViewState("8507000", CoroutineScope(Dispatchers.Unconfined), null, null, StationRouter.Prefs())
        val solid =
            StationSolid(
                key = "_fixture",
                name = "Test",
                levels = F.levels,
                slabs = emptyList(),
                walls = emptyList(),
                rooms = emptyList(),
                pins = emptyList(),
                connectors = emptyList(),
                tracks = emptyList(),
                labels = emptyList(),
                shell = emptyList(),
                attribution = emptyList(),
            )
        s.loaded = StationCatalog.Loaded(F, solid)
        s.train =
            requireNotNull(
                StationTrain.layout(
                    F,
                    "1",
                    listOf(
                        Coach(11, 1, listOf("A")),
                        Coach(12, 2, listOf("B"), recommended = true),
                        Coach(13, 2, listOf("C")),
                    ),
                    listOf("A", "B", "C"),
                ),
            )

        // Snaps fractional levels to real floors in model.levels (-1, 0, 1)
        s.chooseFloor(-0.15)
        assertEquals(0.0, s.focusLevel!!, 1e-9)

        // Focusing Underpass (-1) hides the train on level 0; tapping above coach 12 must NOT hit the hidden train
        s.chooseFloor(-1.0)
        val car12 = s.train!!.cars.first { it.index == 1 }
        val mid12 = (car12.a + car12.b) * 0.5
        s.camera = StationCamera(mid12.x, 2.0, -mid12.y, 40.0, 0.0, 1.55)
        s.tap(100f, 100f, 200f, 200f)
        assertNull("hidden train on another floor should not be selectable by tap", s.selectedCoach)

        // Explicitly asking to showCoach reveals the train's real floor, clears stale taps, and frames it
        val order = s.placedCoaches.map { it.index }
        assertEquals(3, order.size)
        s.tapped = listOf("1")
        assertTrue(s.showCoach(order[0]))
        assertNull(s.focusLevel)
        assertEquals(0.0, s.trainFloor!!, 1e-9)
        assertNull(s.tapped)
        assertEquals(order[0], s.selectedCoach)

        // stepCoach navigates in platform order and clamps cleanly at ends
        assertTrue(s.stepCoach(1))
        assertEquals(order[1], s.selectedCoach)
        assertTrue(s.stepCoach(1))
        assertEquals(order[2], s.selectedCoach)
        assertTrue(s.stepCoach(1))
        assertEquals(order[2], s.selectedCoach)
        s.clearCoach()
        assertNull(s.selectedCoach)
    }

    @Test
    fun flyTransitionRespectsReducedMotionAndInterpolatesSmoothly() {
        val from =
            StationCamera(targetX = -50.0, targetY = 0.0, targetZ = -18.0, distance = 260.0, yaw = 3.0, pitch = 0.95)
        val to =
            StationCamera(targetX = 35.0, targetY = 2.0, targetZ = -22.0, distance = 38.0, yaw = -3.0, pitch = 0.56)

        // Reduced motion snaps immediately in 0 ms
        val reduced = StationFly.plan(from, to, reduceMotion = true)
        assertTrue(reduced.isInstant)
        assertEquals(0, reduced.durationMs)
        assertEquals(to.clamped(), reduced.atElapsedMs(0.0))

        // Normal transition uses a short conservative duration (260..460 ms), shortest yaw wrap across +-PI, and smooth
        // progress
        val anim = StationFly.plan(from, to, reduceMotion = false)
        assertFalse(anim.isInstant)
        assertTrue(anim.durationMs in StationFly.MIN_DURATION_MS..StationFly.MAX_DURATION_MS)
        val mid = anim.at(0.5)
        // Shortest path from +3.0 rad to -3.0 rad goes across PI (abs(yaw) > 2.5), never spinning backward through 0
        assertTrue("yaw spun the long way round: ${mid.yaw}", abs(mid.yaw) > 2.5)
        assertTrue(mid.distance in to.distance..from.distance)
        assertEquals(to.clamped(), anim.atElapsedMs(anim.durationMs.toDouble()))

        // Coach-to-coach lateral hop at equal zoom adds a gentle parabolic pull-back without exceeding bounds
        val c1 = StationCamera(-25.0, 2.0, -22.0, 42.0, 0.4, 0.56)
        val c2 = StationCamera(25.0, 2.0, -22.0, 42.0, 0.4, 0.56)
        val hop = StationFly.plan(c1, c2, reduceMotion = false)
        assertTrue(hop.arcHop > 0.01)
        assertTrue(hop.at(0.5).distance > 42.0 && hop.at(0.5).distance < 52.0)

        // trainCamera produces a valid framed camera for a selected coach
        val t =
            requireNotNull(
                StationTrain.layout(
                    F,
                    "1",
                    listOf(Coach(11, 1, listOf("A")), Coach(12, 2, listOf("B"), recommended = true)),
                    emptyList(),
                ),
            )
        val cam =
            requireNotNull(
                StationFly.trainCamera(F, t, aspect = 0.55, selectedCoach = 0, frameOnTrain = true, currentCamera = c1),
            )
        assertTrue(cam.distance in 15.0..180.0)
        assertEquals(1.0, hypot(cam.planLookDirection().x, cam.planLookDirection().y), 1e-9)
    }
}
