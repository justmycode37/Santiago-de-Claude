package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import kotlin.math.abs
import kotlin.math.atan2
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Your train's view on the made-up station (platform 1: sector signs A, B, C at x −40, 0, 40; track 1 at y 22): sector
 * names matched as the formation spells them, the cue at the end of the walk, the view of a sector or a coach, a tap on
 * a coach, and a camera that fills the view.
 */
class StationTrainFocusTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    /** Ten coaches over A–C, all recommended (a long train: the cue must not name them all for one sector). */
    private fun longTrain(): StationTrain.Layout {
        val coaches =
            (1..9).map { i ->
                val sec =
                    when {
                        i <= 3 -> "A"
                        i <= 6 -> "B"
                        else -> "C"
                    }
                Coach(20 - i, 2, listOf(sec), recommended = true)
            }
        return requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
    }

    @Test
    fun sectorNamesMatchHoweverTheyAreSpelt() {
        assertEquals("E", StationTrain.sectorKey("E"))
        assertEquals("E", StationTrain.sectorKey(" e "))
        assertEquals("E", StationTrain.sectorKey("Sektor E"))
        assertEquals("E", StationTrain.sectorKey("Sector E"))
        assertEquals("E", StationTrain.sectorKey("7E"))
        assertEquals("AB", StationTrain.sectorKey("AB"))
        // not a sector of that form: kept (no guess at another sector)
        assertEquals("12", StationTrain.sectorKey("12"))
        // a formation saying "Sektor b" places its coach in the model's B
        val t =
            requireNotNull(
                StationTrain.layout(F, "1", listOf(Coach(5, 2, listOf("Sektor b"), recommended = true)), emptyList()),
            )
        assertEquals(1, t.cars.size)
        assertTrue(abs((t.cars[0].a.x + t.cars[0].b.x) / 2) < 20)
        // the sector to walk to is in the model's spelling
        assertEquals("B", StationTrain.targetSector(F, "1", listOf("sektor b")))
    }

    @Test
    fun theCueNamesTheCoachesOfTheSectorWalkedTo() {
        val t = longTrain()
        val cue = requireNotNull(StationTrain.boardingCue(t, "B"))
        assertTrue(cue.inSector)
        assertEquals(listOf("B"), cue.sectors)
        assertEquals(setOf(14, 15, 16), cue.numbers.toSet())
        // the same with the formation's spelling of the sector
        assertEquals(cue, StationTrain.boardingCue(t, "Sektor b"))
        // no sector: all of them, the sectors as a range in platform order
        val all = requireNotNull(StationTrain.boardingCue(t, null))
        assertFalse(all.inSector)
        assertEquals(9, all.numbers.size)
        val range = StationTrain.sectorRange(t, all.sectors)
        assertTrue(range == "A–C" || range == "C–A")
    }

    @Test
    fun withoutAPickInTheSectorTheOpenCoachesThereAreNamed() {
        val coaches =
            listOf(
                Coach(1, 2, listOf("A")),
                Coach(2, 2, listOf("B")),
                Coach(3, 2, listOf("B"), closed = true),
                Coach(4, 2, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, emptyList()))
        val cue = requireNotNull(StationTrain.boardingCue(t, "B"))
        assertEquals(listOf(2), cue.numbers)
        assertFalse(cue.inSector)
        // nothing known to name
        val bare = requireNotNull(StationTrain.layout(F, "1", null, listOf("A", "B")))
        assertNull(StationTrain.boardingCue(bare, "A"))
    }

    @Test
    fun sectorsThatDoNotFollowEachOtherAreListed() {
        val t = longTrain()
        assertEquals("A, C", StationTrain.sectorRange(t, listOf("A", "C")))
        assertEquals("B", StationTrain.sectorRange(t, listOf("B")))
    }

    @Test
    fun theViewOfASectorShowsItsCoachesFromThePlatform() {
        val t = longTrain()
        val f = requireNotNull(StationTrain.focus(t, "B"))
        // the coaches standing in B, not the whole train
        assertTrue(f.cars.isNotEmpty() && f.cars.size < t.cars.size)
        assertTrue(f.cars.all { c -> c.coach!!.sectors == listOf("B") || abs((c.a.x + c.b.x) / 2) < 30 })
        val xs = f.points.map { it.x }
        assertTrue(xs.min() > -60 && xs.max() < 60)
        assertTrue(xs.max() - xs.min() < 110)
        // the points reach onto the platform (towards −y, where the sector signs stand) and beyond the track
        assertTrue(f.points.any { it.y < 18 } && f.points.any { it.y > 22 })
        // looking from the platform towards the track (+y), slanted along it
        assertEquals(1.0, kotlin.math.hypot(f.look.x, f.look.y), 1e-9)
        assertTrue(f.look.y > 0.7 && abs(f.look.x) > 0.3)
    }

    @Test
    fun theViewOfACoachShowsThatCoach() {
        val t = longTrain()
        val f = requireNotNull(StationTrain.focus(t, "B", coachIndex = 8))
        assertEquals(1, f.cars.size)
        assertEquals(8, f.cars[0].index)
        assertNull(
            StationTrain.focus(
                requireNotNull(StationTrain.layout(F, "1", listOf(Coach(1, 2, emptyList())), listOf("Z"))),
            ),
        )
    }

    @Test
    fun aTapOnACoachFindsIt() {
        val t = longTrain()
        val car = t.cars.first { it.index == 4 }
        val mid = (car.a + car.b) * 0.5
        // straight down from above the coach's middle (world z = −y)
        val c = StationCamera(mid.x, 2.0, -mid.y, 40.0, 0.0, 1.55)
        val hit = requireNotNull(StationTrain.carAt(F, t, StationPick.ray(c, 100f, 100f, 200f, 200f), 1.0))
        assertEquals(4, hit.first.index)
        assertTrue(hit.second > 30 && hit.second < 40)
        // over the platform, beside the train: no coach
        val off = StationCamera(mid.x, 0.0, -(mid.y - 8), 40.0, 0.0, 1.55)
        assertNull(StationTrain.carAt(F, t, StationPick.ray(off, 100f, 100f, 200f, 200f), 1.0))
        // the selected coach is drawn and labelled apart
        val labels = StationTrain.labels(F, t, selected = 4)
        assertEquals(
            listOf(car.coach!!.number.toString()),
            labels.filter { it.kind == "coach-selected" }.map { it.text },
        )
        val plain = StationTrain.mesh(F, t, StationPalette.LIGHT)
        val marked = StationTrain.mesh(F, t, StationPalette.LIGHT, selected = 4, focusSector = "B")
        assertTrue(marked.vertexCount > plain.vertexCount)
    }

    @Test
    fun aFittedCameraFillsTheViewWithTheBox() {
        // a long flat platform stretch, 120 m by 10 m by 5 m, on a phone held upright
        val box = doubleArrayOf(-60.0, 0.0, -25.0, 60.0, 5.0, -15.0)
        val aspect = 0.5
        val yaw = atan2(-0.5, 0.85)
        val pitch = 0.62
        val fit = StationCamera.fitting(box, aspect, yaw, pitch, margin = 0.1)
        val sphere = StationCamera.framing(box, aspect, yaw, pitch)
        assertTrue(fit.distance < sphere.distance)
        // every corner on screen, and the box reaches near the edges on at least one axis
        val w = 500f
        val h = 1000f
        val m = fit.viewProjection(w, h)
        var x0 = 1f
        var x1 = -1f
        var y0 = 1f
        var y1 = -1f
        for (i in 0 until 8) {
            val p =
                requireNotNull(
                    StationCamera.project(
                        m,
                        box[if (i and 1 == 0) 0 else 3].toFloat(),
                        box[if (i and 2 == 0) 1 else 4].toFloat(),
                        box[if (i and 4 == 0) 2 else 5].toFloat(),
                        w,
                        h,
                    ),
                )
            val nx = p[0] / w * 2 - 1
            val ny = 1 - p[1] / h * 2
            x0 = minOf(x0, nx)
            x1 = maxOf(x1, nx)
            y0 = minOf(y0, ny)
            y1 = maxOf(y1, ny)
        }
        assertTrue(x0 >= -0.91f && x1 <= 0.91f && y0 >= -0.91f && y1 <= 0.91f)
        assertTrue(maxOf(x1 - x0, y1 - y0) > 1.6f)
        // centred
        assertEquals(0f, (x0 + x1) / 2, 0.05f)
        assertEquals(0f, (y0 + y1) / 2, 0.05f)
        // room kept at the bottom for a card
        val low = StationCamera.fitting(box, aspect, yaw, pitch, margin = 0.1, bottomShare = 0.3)
        val ml = low.viewProjection(w, h)
        var ly = 1f
        for (i in 0 until 8) {
            val p =
                requireNotNull(
                    StationCamera.project(
                        ml,
                        box[if (i and 1 == 0) 0 else 3].toFloat(),
                        box[if (i and 2 == 0) 1 else 4].toFloat(),
                        box[if (i and 4 == 0) 2 else 5].toFloat(),
                        w,
                        h,
                    ),
                )
            ly = minOf(ly, 1 - p[1] / h * 2)
        }
        assertTrue(ly >= -0.41f - 0.02f)
        assertNotNull(low)
    }

    @Test
    fun tallSheetAndHeaderInsetsKeepSubjectCenteredInUsableViewportWithAccurateOrbitZoomAndPick() {
        // Exact probe09-station.png portrait regime: 1080×2400, top header y=0..540, bottom sheet y=1317..2400, right
        // rail x=920..1080
        val w = 1080f
        val h = 2400f
        val aspect = (w / h).toDouble()
        val insets =
            StationViewportInsets(
                topShare = 540.0 / 2400.0,
                bottomShare = (2400.0 - 1317.0) / 2400.0,
                leftShare = 0.0,
                rightShare = 160.0 / 1080.0,
            )
        val box = doubleArrayOf(-198.0, 0.0, 22.0, -142.0, 11.0, 42.0)
        val cam =
            StationCamera.fitting(
                box = box,
                aspect = aspect,
                yaw = 2.4,
                pitch = 0.62,
                margin = 0.14,
                bottomShare = insets.bottomShare,
                topShare = insets.topShare,
                leftShare = insets.leftShare,
                rightShare = insets.rightShare,
            )
        // Must stay at close boarding scale (~130..250 m), never blowing up to 2..20 km
        assertTrue("unexpected camera distance ${cam.distance}", cam.distance in 30.0..280.0)

        val m = cam.viewProjection(w, h)
        var px0 = Float.POSITIVE_INFINITY
        var px1 = Float.NEGATIVE_INFINITY
        var py0 = Float.POSITIVE_INFINITY
        var py1 = Float.NEGATIVE_INFINITY
        for (i in 0 until 8) {
            val p =
                requireNotNull(
                    StationCamera.project(
                        m,
                        box[if (i and 1 == 0) 0 else 3].toFloat(),
                        box[if (i and 2 == 0) 1 else 4].toFloat(),
                        box[if (i and 4 == 0) 2 else 5].toFloat(),
                        w,
                        h,
                    ),
                )
            px0 = minOf(px0, p[0])
            px1 = maxOf(px1, p[0])
            py0 = minOf(py0, p[1])
            py1 = maxOf(py1, p[1])
        }
        // Strictly inside unobstructed x=0..920 and y=540..1317 (never behind status bar at y~170)
        assertTrue("box x [$px0..$px1] overlapped edge or right rail", px0 >= 40f && px1 <= 880f)
        assertTrue("box y [$py0..$py1] overlapped header (540) or sheet (1317)", py0 >= 560f && py1 <= 1295f)
        assertEquals(460f, (px0 + px1) * 0.5f, 8f)
        assertEquals(928.5f, (py0 + py1) * 0.5f, 8f)

        // Orbiting 180 deg and zooming around the usable viewport center keeps the focus point pinned at (460, 928.5)
        val focus3d = cam.focusPointAt(aspect, insets.centerNdcX, insets.centerNdcY)
        val spun =
            cam.orbited(
                    dYaw = 2.9,
                    dPitch = 0.18,
                    aspect = aspect,
                    pivotNdcX = insets.centerNdcX,
                    pivotNdcY = insets.centerNdcY,
                )
                .zoomed(factor = 0.65, aspect = aspect, pivotNdcX = insets.centerNdcX, pivotNdcY = insets.centerNdcY)
        val pSpun =
            requireNotNull(
                StationCamera.project(
                    spun.viewProjection(w, h),
                    focus3d[0].toFloat(),
                    focus3d[1].toFloat(),
                    focus3d[2].toFloat(),
                    w,
                    h,
                ),
            )
        assertEquals(460f, pSpun[0], 1.5f)
        assertEquals(928.5f, pSpun[1], 1.5f)

        // Ray-picking at the projected pixel passes straight through the 3D focus point
        val ray = StationPick.ray(spun, pSpun[0], pSpun[1], w, h)
        val t = (focus3d[0] - ray.ox) * ray.dx + (focus3d[1] - ray.oy) * ray.dy + (focus3d[2] - ray.oz) * ray.dz
        val miss =
            kotlin.math.sqrt(
                (ray.ox + ray.dx * t - focus3d[0]).let { it * it } +
                    (ray.oy + ray.dy * t - focus3d[1]).let { it * it } +
                    (ray.oz + ray.dz * t - focus3d[2]).let { it * it },
            )
        assertTrue("pick ray missed focus point by $miss m", miss < 0.05)
    }
}
