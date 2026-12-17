package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.PointF
import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.cos
import kotlin.math.pow

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleDrawingTest {
    private val originLat = 46.9488
    private val originLon = 7.4391
    private val kx = 111_195.0 * cos(Math.toRadians(originLat))
    private val ky = 111_195.0

    @Before fun resetCache() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
    }

    private fun planarProjector(pxPerMetre: Float, cx: Float = 320f, cy: Float = 320f): (DoubleArray, DoubleArray) -> Unit =
        { coords, out ->
            for (i in coords.indices step 2) {
                val eastM = (coords[i + 1] - originLon) * kx
                val northM = (coords[i] - originLat) * ky
                out[i] = cx + eastM * pxPerMetre
                out[i + 1] = cy - northM * pxPerMetre
            }
        }

    private fun atMetres(eastM: Double, northM: Double) =
        coord(originLat + northM / ky, originLon + eastM / kx)

    private fun vehicle(
        id: String,
        mode: Mode,
        name: String,
        category: String = "",
        operator: String = "",
        eastM: Double = 0.0,
        northM: Double = 0.0,
        heading: Float? = 90f,
        headsign: String = "Bern",
        extra: Boolean = false,
        liveState: LiveState = LiveState.LIVE_STATE_OBSERVED,
    ): Vehicle {
        val builder = Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(Line.newBuilder().setMode(mode).setName(name).setCategory(category).setOperator(operator))
            .setHeadsign(headsign)
            .setPoint(atMetres(eastM, northM))
            .setExtra(extra)
            .setLive(liveState)
            .setLiveInfo(LiveInfo.newBuilder().setState(liveState))
        if (heading != null) builder.setHeading(heading)
        return builder.build()
    }

    private fun nonEmptyPixels(bitmap: Bitmap, left: Int, top: Int, right: Int, bottom: Int): Int {
        val l = left.coerceIn(0, bitmap.width - 1)
        val t = top.coerceIn(0, bitmap.height - 1)
        val r = right.coerceIn(l + 1, bitmap.width)
        val b = bottom.coerceIn(t + 1, bitmap.height)
        var count = 0
        for (y in t until b) for (x in l until r) {
            if (Color.alpha(bitmap.getPixel(x, y)) > 40) count++
        }
        return count
    }

    @Test fun zoom14DrawsCircularModeIconsAndMatchesWebTapFootprint() {
        val dp = 2f
        val pxPerM = 0.31f * dp
        val train = vehicle("t1", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = -150.0, northM = 0.0)
        val boat = vehicle("b1", Mode.MODE_BOAT, "BAT", "BAT", "BLS", eastM = 150.0, northM = 0.0)
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null), VehicleMotion(boat, null)), 1_000L)
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 14.2, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
                project = planarProjector(pxPerM),
            )
        )
        val trainX = (320f - 150f * pxPerM).toInt()
        val boatX = (320f + 150f * pxPerM).toInt()
        assertTrue(nonEmptyPixels(bmp, trainX - 24, 296, trainX + 24, 344) > 200)
        assertTrue(nonEmptyPixels(bmp, boatX - 24, 296, boatX + 24, 344) > 200)

        // Direct centre tap and edge tap within 16 dp tolerance both hit the vehicle.
        assertEquals("t1", drawing.hit(PointF(trainX.toFloat(), 320f), dp)?.tripId)
        assertEquals("b1", drawing.hit(PointF(boatX.toFloat() + 18f * dp, 320f), dp)?.tripId)
        assertNull(drawing.hit(PointF(320f, 320f), dp))
    }

    @Test fun zoom15BernHubDrawsBodiesAndAllFloatingCircularBadgesWithoutCollisionDrop() {
        val dp = 2f
        val pxPerM = 0.62f * dp // zoom 15 at Bern latitude
        // Dense cluster like Bern HB / Hirschengraben: train, tram, bus, boat close together.
        val vTrain = vehicle("train", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = 0.0, northM = 14.0, heading = 90f)
        val vTram = vehicle("tram", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 6.0, northM = 0.0, heading = 90f)
        val vBus = vehicle("bus", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = -8.0, northM = -14.0, heading = 90f)
        val vBoat = vehicle("boat", Mode.MODE_BOAT, "1", "BAT", "BLS", eastM = 90.0, northM = -40.0, heading = 90f)

        val drawing = VehicleDrawing(
            listOf(vTrain, vTram, vBus, vBoat).map { VehicleMotion(it, null) },
            received = 1_000L,
        )
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 15.2, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
                project = planarProjector(pxPerM),
            )
        )

        // Vehicle bodies AND floating badges above each vehicle must be visible (none suppressed at z15).
        val boatX = (320f + 90f * pxPerM).toInt()
        val boatY = (320f + 40f * pxPerM).toInt()
        assertTrue("boat body visible", nonEmptyPixels(bmp, boatX - 25, boatY - 8, boatX + 25, boatY + 8) > 150)
        assertTrue("boat circular badge floating above body", nonEmptyPixels(bmp, boatX - 24, boatY - 60, boatX + 24, boatY - 12) > 200)

        // Tapping a vehicle body OR its floating badge selects that vehicle.
        assertEquals("boat", drawing.hit(PointF(boatX.toFloat(), boatY.toFloat()), dp)?.tripId)
        assertEquals("boat", drawing.hit(PointF(boatX.toFloat(), boatY - 28f), dp)?.tripId)

        // Closely spaced vehicles in the hub all stay tappable (none dropped by badge collision).
        val trainY = 320f - 14f * pxPerM
        val busY = 320f + 14f * pxPerM
        assertEquals("train", drawing.hit(PointF(320f - 45f * pxPerM, trainY), dp)?.tripId)
        assertNotNull(drawing.hit(PointF(320f - 8f * pxPerM, busY), dp))
    }

    @Test fun zoom16DrawsPillsAndZoom17AddsHeadsignsWithFrameBudget() {
        val dp = 2f
        val pxPerM = 2.46f * dp // zoom 17
        val vehicles = (1..5).map { i ->
            vehicle("v$i", Mode.MODE_TRAM, "${i + 5}", "T", "BERNMOBIL",
                eastM = (i - 3) * 55.0, northM = 0.0, headsign = "Wabern $i")
        }
        val drawing = VehicleDrawing(vehicles.map { VehicleMotion(it, null) }, received = 1_000L)
        val bmp1 = Bitmap.createBitmap(1024, 640, Bitmap.Config.ARGB_8888)

        // Frame 1 at z17: 5 uncached headsigns exceed HEADSIGN_BUDGET_PER_FRAME (3), so animating requests another frame.
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp1), dp, pxPerM, zoom = 17.0, tilt = 0.0, dark = false,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
                project = planarProjector(pxPerM, cx = 512f, cy = 320f),
            )
        )
        assertTrue("deferred headsigns should schedule next frame", drawing.animating)

        // Frame 2 completes the remaining 2 headsigns and settles animating to false for stationary vehicles.
        val bmp2 = Bitmap.createBitmap(1024, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp2), dp, pxPerM, zoom = 17.0, tilt = 0.0, dark = false,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_033L, engineNowS = 100.0,
                project = planarProjector(pxPerM, cx = 512f, cy = 320f),
            )
        )
        assertFalse("all headsigns cached on frame 2", drawing.animating)
        assertTrue(nonEmptyPixels(bmp2, 0, 0, 1024, 640) > 2_000)
    }

    @Test fun closeZoom18Tilted3dRendersBodiesRoofAnchoredBadgesAndTappableFootprints() {
        val dp = 2f
        val pxPerM = 4.91f * dp // zoom 18
        val camera = MapProjection3d(
            640, 640, dp.toDouble(), originLon, originLat,
            18.0, 15.0, 45.0, 36.86989764584402, 320.0, 320.0,
        )
        val tram = vehicle("t9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 0.0, northM = 0.0, heading = 90f, headsign = "Wabern")
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null, selected = true)), received = 1_000L)
        val renderer = VehicleRenderer3d(dp)
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        val tmp = FloatArray(2)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 18.0, tilt = 45.0, dark = true,
                bodies = renderer, tunnels = null, view3d = camera, nowMs = 2_000L, engineNowS = 100.0,
                project = { coords, out ->
                    for (i in coords.indices step 2) {
                        camera.projectMetres(camera.east(coords[i + 1]), camera.north(coords[i]), 0.0, tmp, 0)
                        out[i] = tmp[0].toDouble()
                        out[i + 1] = tmp[1].toDouble()
                    }
                },
            )
        )
        // Both the 3D carriages near centre and the badge/headsign above the roof are drawn.
        assertTrue(nonEmptyPixels(bmp, 180, 270, 460, 360) > 1_200)
        assertTrue(nonEmptyPixels(bmp, 240, 170, 400, 290) > 400)
        // Tapping the 3D carriage roof/side selects the tram.
        assertEquals("t9", drawing.hit(PointF(320f, 308f), dp)?.tripId)
    }

    @Test fun tunnelUndergroundRendersInFlat2dAtReducedOpacity() {
        val dp = 2f
        val pxPerM = 2.46f * dp
        val box = BBox.newBuilder()
            .setSouthWest(atMetres(-200.0, -200.0))
            .setNorthEast(atMetres(200.0, 200.0)).build()
        val tunnels = TunnelNetwork(
            box, 17.0,
            listOf(TransportLine("rail", tunnel = true, points = listOf(atMetres(-150.0, 0.0), atMetres(150.0, 0.0)))),
        )
        val train = vehicle("u1", Mode.MODE_RAIL, "S1", "S", "BLS", eastM = 0.0, northM = 0.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null)), received = 1_000L)

        val surfaceBmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        drawing.drawProjected(
            Canvas(surfaceBmp), dp, pxPerM, zoom = 17.0, tilt = 0.0, dark = true,
            bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
            project = planarProjector(pxPerM),
        )
        val tunnelBmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        drawing.drawProjected(
            Canvas(tunnelBmp), dp, pxPerM, zoom = 17.0, tilt = 0.0, dark = true,
            bodies = null, tunnels = tunnels, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
            project = planarProjector(pxPerM),
        )
        // Body interior along carriage 1 (12.5 m east of the centre bellows joint) is 50% alpha inside the tunnel.
        val sampleX = (320f + 12.5f * pxPerM).toInt()
        val surfaceAlpha = Color.alpha(surfaceBmp.getPixel(sampleX, 320))
        val tunnelAlpha = Color.alpha(tunnelBmp.getPixel(sampleX, 320))
        assertTrue("surface body should be opaque", surfaceAlpha > 220)
        assertTrue("tunnel body should be translucent (50%)", tunnelAlpha in 60..170)
    }

    @Test fun renderer3dPopulatesRoofHitSegmentsAndMiddleCarAnchorWithoutMutatingPixels() {
        val dp = 2f
        val train = vehicle("ic", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = 0.0, northM = 0.0, heading = 90f)
        val motion = VehicleMotion(train, null)
        val coordinates = DoubleArray(motion.len)
        motion.sample(0.0, coordinates, 0)
        val camera = MapProjection3d(640, 640, dp.toDouble(), originLon, originLat, 18.0, 0.0, 45.0, 36.87, 320.0, 320.0)
        val ground = DoubleArray(motion.len)
        val tmp = FloatArray(2)
        for (i in coordinates.indices step 2) {
            camera.projectMetres(camera.east(coordinates[i + 1]), camera.north(coordinates[i]), 0.0, tmp, 0)
            ground[i] = tmp[0].toDouble()
            ground[i + 1] = tmp[1].toDouble()
        }
        val originalY = ground[1]
        val hitSegments = FloatArray(motion.body.cars * 4)
        val hitHalves = FloatArray(motion.body.cars)
        val anchor = FloatArray(2)
        val renderer = VehicleRenderer3d(dp)
        renderer.begin()
        val radius = renderer.add(
            camera, motion, 0xffeb0000.toInt(), 0, coordinates, ground,
            4.91f * dp, 18.0, 640, 640, null, 255, hitSegments, hitHalves, anchor,
        )
        assertTrue(radius > 0f)
        assertTrue(renderer.lastHitCount > 0)
        assertEquals("ground pixels stay intact when hit buffers are supplied", originalY, ground[1], 0.0)
        assertTrue("roof anchor sits above ground centre", anchor[1] < originalY.toFloat())
        assertTrue((0 until renderer.lastHitCount).all { hitHalves[it] > 1f })
    }

    @Test fun placeResultsTemporarilyOwnLabelsWithoutDroppingTheLiveFleet() {
        val bus = vehicle("bus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = 0.0, northM = 0.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(bus, null)), received = 1_000L)
        fun render(focus: Boolean): Int {
            val bitmap = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
            drawing.placesInFocus = focus
            drawing.drawProjected(
                Canvas(bitmap), 2f, 1.24f, zoom = 15.2, tilt = 0.0, dark = false,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
                project = planarProjector(1.24f),
            )
            assertEquals("bus", drawing.hit(PointF(320f, 320f), 2f)?.tripId)
            return nonEmptyPixels(bitmap, 296, 260, 344, 304)
        }
        val badges = render(false)
        assertTrue(badges > 150)
        assertEquals(0, render(true))
        assertEquals(badges, render(false))
    }

    @Test fun selectedVehicleHidesAsideBadgesAndFallbackDiscStaysTappable() {
        val dp = 2f
        val pxPerM = 0.62f * dp
        val focused = vehicle("focus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = -60.0, northM = 0.0, heading = null)
        val aside = vehicle("aside", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = 60.0, northM = 0.0, heading = 90f)
        val drawing = VehicleDrawing(
            listOf(VehicleMotion(aside, null, selected = false), VehicleMotion(focused, null, selected = true)),
            received = 1_000L,
        )
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 15.2, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 2_000L, engineNowS = 100.0,
                project = planarProjector(pxPerM),
            )
        )
        val focusX = (320f - 60f * pxPerM).toInt()
        val asideX = (320f + 60f * pxPerM).toInt()
        // Focused vehicle without direction draws fallback disc + floating badge + focus ring and stays tappable.
        assertTrue(nonEmptyPixels(bmp, focusX - 24, 260, focusX + 24, 310) > 150)
        assertEquals("focus", drawing.hit(PointF(focusX.toFloat(), 320f), dp)?.tripId)
        // Aside vehicle hides its floating badge above the body at zoom >= 15 (matching web aside(k)).
        assertEquals(0, nonEmptyPixels(bmp, asideX - 20, 260, asideX + 20, 304))
        // Aside vehicle body itself remains dimmed and tappable.
        assertEquals("aside", drawing.hit(PointF(asideX.toFloat(), 320f), dp)?.tripId)
    }

    @Test fun zoom16TiltedBernTramAndArticulatedBusRenderWindowsShadingAndOutlines() {
        val dp = 2.625f
        val zoom = 16.2
        val pxPerM = (dp * 2.0.pow(zoom) / 78271.51696 / cos(Math.toRadians(originLat))).toFloat()
        val camera = MapProjection3d(
            640, 640, dp.toDouble(), originLon, originLat,
            zoom, 0.0, 50.0, 36.86989764584402, 320.0, 320.0,
        )
        // Bern tram 9 (7 short cars: 4.14..7.28 m) near centre and articulated bus 10 (10.5 m + 7.2 m)
        // further north so its rear car projects to ~9.5 dp (the exact city-zoom case from map08-city).
        val tram = vehicle("tram9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 0.0, northM = -20.0, heading = 90f)
        val bus = vehicle("bus10", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = 0.0, northM = 45.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null), VehicleMotion(bus, null)), received = 1_000L)
        val renderer = VehicleRenderer3d(dp)
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        val tmp = FloatArray(2)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = zoom, tilt = 50.0, dark = true,
                bodies = renderer, tunnels = null, view3d = camera, nowMs = 2_000L, engineNowS = 100.0,
                project = { coords, out ->
                    for (i in coords.indices step 2) {
                        camera.projectMetres(camera.east(coords[i + 1]), camera.north(coords[i]), 0.0, tmp, 0)
                        out[i] = tmp[0].toDouble()
                        out[i + 1] = tmp[1].toDouble()
                    }
                },
            )
        )

        fun regionStats(left: Int, top: Int, right: Int, bottom: Int): Pair<Int, Set<Int>> {
            var glassPixels = 0
            val opaqueColors = HashSet<Int>()
            for (y in top until bottom) for (x in left until right) {
                val px = bmp.getPixel(x, y)
                if (Color.alpha(px) < 220) continue
                opaqueColors.add(px)
                val r = Color.red(px)
                val g = Color.green(px)
                val b = Color.blue(px)
                if (b >= 200 && g >= 170 && b > r + 40) glassPixels++
            }
            return glassPixels to opaqueColors
        }

        // Bern tram 9 body (below its floating badge): must have visible window glass and shaded/outlined tones.
        val tramCenter = FloatArray(2)
        camera.projectMetres(0.0, -20.0, 0.0, tramCenter, 0)
        val ty = tramCenter[1].toInt()
        val (tramGlass, tramColors) = regionStats(250, ty - 24, 390, ty + 10)
        assertTrue("Bern tram 9 should render visible window band at zoom 16.2 (got $tramGlass px)", tramGlass > 80)
        assertTrue("Bern tram 9 should render shaded tones + outline, not a flat slab (got ${tramColors.size} colors)", tramColors.size >= 4)

        // Articulated bus 10 rear carriage (left of joint at x ~ 315) and front carriage (right of joint):
        // both carriages must retain window glass rather than dropping the 7.2 m rear car to a flat slab.
        val (busRearGlass, busRearColors) = regionStats(286, 206, 314, 232)
        val (busFrontGlass, _) = regionStats(316, 206, 352, 232)
        assertTrue("Bus 10 rear carriage should render window band (got $busRearGlass px)", busRearGlass > 15)
        assertTrue("Bus 10 front carriage should render window band (got $busFrontGlass px)", busFrontGlass > 20)
        assertTrue("Bus 10 rear carriage should be shaded and outlined (got ${busRearColors.size} colors)", busRearColors.size >= 4)
    }

    @Test fun snapshotSwapCarriesGlidedPositionAndFollowPointWithoutJumping() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()

        val v1 = Vehicle.newBuilder()
            .setTripId("glide-9").setServiceDate("2026-12-17").setLine(line)
            .setFrom(start).setTo(end).setDep(0).setArr(100).setNextSeq(2).setFrac(0.20f)
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()
        val d1 = VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)

        val bmp1 = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            d1.drawProjected(
                Canvas(bmp1), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 1_000L, engineNowS = 20.0,
                project = planarProjector(pxPerM),
            )
        )
        // 20% along [-200..+200] is -120 m east of centre.
        val initialX = 320f - 120f * pxPerM
        assertEquals("glide-9", d1.hit(PointF(initialX, 320f), dp)?.tripId)

        // Swap to a new VehicleDrawing whose raw answer jumps 180 m ahead to frac = 0.65 (+60 m east).
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 = VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)

        val bmp2 = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            d2.drawProjected(
                Canvas(bmp2), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 1_033L, engineNowS = 20.033,
                project = planarProjector(pxPerM),
            )
        )
        val jumpedX = 320f + 60f * pxPerM
        assertTrue(d2.animating)
        assertEquals("vehicle stays near its carried position on swap", "glide-9", d2.hit(PointF(initialX, 320f), dp, exact = true)?.tripId)
        assertNull("vehicle must not teleport to raw +60 m answer on swap", d2.hit(PointF(jumpedX, 320f), dp, exact = true))

        val followNow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.0, nowMs = 1_033L, engineNowS = 20.033))
        val followEastM = (followNow.lonE7 / 1e7 - originLon) * kx
        assertTrue("follow camera also tracks glided position instead of jumping (got $followEastM m)", followEastM < -110.0)
    }

    @Test fun twoSameDirectionTramsAtSamePlatformQueueInsteadOfDoubling() {
        val dp = 2f
        val pxPerM = 2.0f
        val platform = atMetres(0.0, 0.0)
        val onwardStop = atMetres(200.0, 0.0)
        val line9 = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val line6 = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("6").setCategory("T").setOperator("BERNMOBIL").build()

        val first = Vehicle.newBuilder()
            .setTripId("front-tram").setServiceDate("2026-12-17").setLine(line9)
            .setFrom(platform).setTo(platform).setPoint(platform).setDep(200).setNextSeq(4)
            .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(200).setArr(260))
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()
        val second = Vehicle.newBuilder()
            .setTripId("queued-tram").setServiceDate("2026-12-17").setLine(line6)
            .setFrom(platform).setTo(platform).setPoint(platform).setDep(230).setNextSeq(4)
            .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(230).setArr(290))
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()

        val drawing = VehicleDrawing(
            listOf(VehicleMotion(first, engineTime = 150), VehicleMotion(second, engineTime = 150)),
            received = 1_000L,
        )
        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            drawing.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 16.5, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 1_000L, engineNowS = 150.0,
                project = planarProjector(pxPerM),
            )
        )
        // Platform centre (320, 320) hits the first-departing tram; ~44 m behind hits the queued tram.
        assertEquals("front-tram", drawing.hit(PointF(320f, 320f), dp, exact = true)?.tripId)
        assertEquals("queued-tram", drawing.hit(PointF(320f - 44f * pxPerM, 320f), dp, exact = true)?.tripId)
    }

    @Test fun reducedMotionShowsHonestUpdatesImmediatelyWithoutGlideAndPreservesRouteFollowAtOneHertz() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()

        val v1 = Vehicle.newBuilder()
            .setTripId("honest-9").setServiceDate("2026-12-17").setLine(line)
            .setFrom(start).setTo(end).setDep(0).setArr(100).setNextSeq(2).setFrac(0.20f)
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()
        val d1 = VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)

        val bmp = Bitmap.createBitmap(640, 640, Bitmap.Config.ARGB_8888)
        assertTrue(
            d1.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 1_000L, engineNowS = 20.0,
                reducedMotion = true, project = planarProjector(pxPerM),
            )
        )
        assertFalse("reduced motion must not request 30 fps animation", d1.animating)

        // New answer jumps to frac = 0.65 (+60 m east): reduced motion places directly at +60 m on swap without 3 s glide.
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 = VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        assertTrue(
            d2.drawProjected(
                Canvas(bmp), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
                bodies = null, tunnels = null, view3d = null, nowMs = 1_033L, engineNowS = 20.0,
                reducedMotion = true, project = planarProjector(pxPerM),
            )
        )
        val updatedX = 320f + 60f * pxPerM
        val staleX = 320f - 120f * pxPerM
        assertFalse(d2.animating)
        assertEquals("honest-9", d2.hit(PointF(updatedX, 320f), dp, exact = true)?.tripId)
        assertNull(d2.hit(PointF(staleX, 320f), dp, exact = true))

        // Mid-second pan frame (+400 ms) keeps geographic coordinate fixed; +1000 ms low-rate tick advances 4 m/s * 1 s = +4 m east.
        d2.drawProjected(
            Canvas(bmp), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
            bodies = null, tunnels = null, view3d = null, nowMs = 1_433L, engineNowS = 20.4,
            reducedMotion = true, project = planarProjector(pxPerM),
        )
        val midFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 1_433L, engineNowS = 20.4))
        assertEquals(60.0, (midFollow.lonE7 / 1e7 - originLon) * kx, 0.5)

        d2.drawProjected(
            Canvas(bmp), dp, pxPerM, zoom = 16.0, tilt = 0.0, dark = true,
            bodies = null, tunnels = null, view3d = null, nowMs = 2_033L, engineNowS = 21.0,
            reducedMotion = true, project = planarProjector(pxPerM),
        )
        val steppedFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 2_033L, engineNowS = 21.0))
        assertEquals(64.0, (steppedFollow.lonE7 / 1e7 - originLon) * kx, 0.5)
    }
}
