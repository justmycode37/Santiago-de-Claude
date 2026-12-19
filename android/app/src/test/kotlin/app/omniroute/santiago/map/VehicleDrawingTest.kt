package app.omniroute.santiago.map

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
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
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

    private fun featuresOf(json: String): List<JSONObject> {
        val arr = JSONObject(json).getJSONArray("features")
        return List(arr.length()) { arr.getJSONObject(it) }
    }

    @Test fun zoom14EmitsCircularModeIconsAndMatchesWebTapFootprint() {
        val dp = 2f
        val pxPerM = 0.31f * dp
        val train = vehicle("t1", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = -150.0, northM = 0.0)
        val boat = vehicle("b1", Mode.MODE_BOAT, "BAT", "BAT", "BLS", eastM = 150.0, northM = 0.0)
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null), VehicleMotion(boat, null)), 1_000L)
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 14.2, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        assertTrue(frame.hasVisibleVehicles)
        val badges = featuresOf(frame.symbolJson).filter { it.getJSONObject("properties").getString("kind") == "badge" }
        assertEquals(2, badges.size)
        assertTrue(frame.neededBadges.size >= 2)
        for (key in frame.neededBadges) {
            val sprite = checkNotNull(VehicleGlyphCache.badge(key, dp))
            assertTrue(sprite.bitmap.density >= 320)
            assertTrue(Color.alpha(sprite.bitmap.getPixel(sprite.bitmap.width / 2, sprite.bitmap.height / 2)) > 200)
        }

        val proj = planarProjector(pxPerM)
        val trainX = 320f - 150f * pxPerM
        val boatX = 320f + 150f * pxPerM
        // Direct centre tap and edge tap within 16 dp tolerance both hit the vehicle.
        assertEquals("t1", drawing.hitAt(PointF(trainX, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj)?.tripId)
        assertEquals("b1", drawing.hitAt(PointF(boatX + 18f * dp, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj)?.tripId)
        assertNull(drawing.hitAt(PointF(320f, 320f), dp, pxPerM, 14.2, 0.0, true, project = proj))
    }

    @Test fun zoom15BernHubEmitsBodiesAndAllFloatingCircularBadgesWithoutCollisionDrop() {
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
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 15.2, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        val bodyFeatures = featuresOf(frame.bodyJson)
        val carFeatures = bodyFeatures.filter { it.getJSONObject("properties").getString("kind") == "car" }
        val bellowsFeatures = bodyFeatures.filter { it.getJSONObject("properties").getString("kind") == "bellows" }
        assertTrue("all vehicles emit coach polygons", carFeatures.size >= 10)
        assertTrue("multi-car vehicles emit bellows connectors", bellowsFeatures.isNotEmpty())

        // All 4 floating badges are emitted without collision drop.
        val badgeFeatures = featuresOf(frame.symbolJson).filter { it.getJSONObject("properties").getString("kind") == "badge" }
        assertEquals(4, badgeFeatures.size)
        assertTrue(badgeFeatures.all { !it.getJSONObject("properties").getBoolean("aside") })

        val proj = planarProjector(pxPerM)
        val boatX = 320f + 90f * pxPerM
        val boatY = 320f + 40f * pxPerM
        // Tapping a vehicle body OR its floating badge selects that vehicle.
        assertEquals("boat", drawing.hitAt(PointF(boatX, boatY), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
        assertEquals("boat", drawing.hitAt(PointF(boatX, boatY - 28f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)

        // Closely spaced vehicles in the hub all stay tappable.
        val trainY = 320f - 14f * pxPerM
        val busY = 320f + 14f * pxPerM
        assertEquals("train", drawing.hitAt(PointF(320f - 45f * pxPerM, trainY), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
        assertNotNull(drawing.hitAt(PointF(320f - 8f * pxPerM, busY), dp, pxPerM, 15.2, 0.0, true, project = proj))
    }

    @Test fun zoom16EmitsPillsAndZoom17EmitsHeadsignsWithoutSpuriousAnimation() {
        val dp = 2f
        val pxPerM = 2.46f * dp // zoom 17
        val vehicles = (1..5).map { i ->
            vehicle(
                "v$i", Mode.MODE_TRAM, "${i + 5}", "T", "BERNMOBIL",
                eastM = (i - 3) * 55.0, northM = 0.0, headsign = "Wabern $i",
            )
        }
        val drawing = VehicleDrawing(vehicles.map { VehicleMotion(it, null) }, received = 1_000L)
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 17.0, pxPerMetre = pxPerM, density = dp, dark = false,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        assertFalse("stationary vehicles must not trigger animation ticks", drawing.animating)
        assertFalse(frame.hasVisibleMoving)

        val badges = featuresOf(frame.symbolJson).filter { it.getJSONObject("properties").getString("kind") == "badge" }
        assertEquals(5, badges.size)
        val headsigns = badges.map { it.getJSONObject("properties").getString("headsign") }.toSet()
        assertEquals((1..5).map { "→ Wabern $it" }.toSet(), headsigns)
        for (badge in badges) {
            val props = badge.getJSONObject("properties")
            assertNotEquals("pill sprite id differs from circular icon id", props.getString("icon"), props.getString("pill"))
        }
        val pillKeys = frame.neededBadges.filter { it.label.isNotEmpty() }
        assertEquals(5, pillKeys.size)
        for (key in pillKeys) {
            val sprite = checkNotNull(VehicleGlyphCache.badge(key, dp))
            assertTrue(sprite.widthDp > VehicleGlyphMetrics.BADGE_HEIGHT_DP)
        }
    }

    @Test fun closeZoom18Tilted3dEmitsExtrudedCoachesAndTappableRoofFootprints() {
        val dp = 2f
        val pxPerM = 4.91f * dp // zoom 18
        val camera = MapProjection3d(
            640, 640, dp.toDouble(), originLon, originLat,
            18.0, 15.0, 45.0, 36.86989764584402, 320.0, 320.0,
        )
        val tram = vehicle("t9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 0.0, northM = 0.0, heading = 90f, headsign = "Wabern")
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null, selected = true)), received = 1_000L)
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 18.0, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        val cars = featuresOf(frame.bodyJson).filter { it.getJSONObject("properties").getString("kind") == "car" }
        assertEquals(7, cars.size)
        assertTrue(cars.all { it.getJSONObject("properties").getDouble("height") > 3.0 })
        assertTrue(cars.all { it.getJSONObject("properties").getString("tone") == "solid" })

        val symbols = featuresOf(frame.symbolJson)
        assertTrue(symbols.any { it.getJSONObject("properties").getString("kind") == "focus" })
        assertTrue(symbols.any {
            val p = it.getJSONObject("properties")
            p.getString("kind") == "badge" && p.getString("headsign") == "→ Wabern"
        })

        val tmp = FloatArray(2)
        val proj: (DoubleArray, DoubleArray) -> Unit = { coords, out ->
            for (i in coords.indices step 2) {
                camera.projectMetres(camera.east(coords[i + 1]), camera.north(coords[i]), 0.0, tmp, 0)
                out[i] = tmp[0].toDouble()
                out[i + 1] = tmp[1].toDouble()
            }
        }
        // Tapping the tilted 3D carriage roof/side selects the tram.
        assertEquals("t9", drawing.hitAt(PointF(320f, 308f), dp, pxPerM, 18.0, 45.0, true, project = proj)?.tripId)
    }

    @Test fun tunnelUndergroundEmitsDimmedFlatFeaturesForTunnelStyling() {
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

        val surfaceFrame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 17.0, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        val tunnelFrame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 17.0, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = tunnels, nowMs = 2_000L, engineNowS = 100.0,
        )
        val surfaceCars = featuresOf(surfaceFrame.bodyJson).filter { it.getJSONObject("properties").getString("kind") == "car" }
        val tunnelCars = featuresOf(tunnelFrame.bodyJson).filter { it.getJSONObject("properties").getString("kind") == "car" }
        assertTrue(surfaceCars.isNotEmpty())
        assertEquals(surfaceCars.size, tunnelCars.size)

        assertTrue(surfaceCars.all {
            val p = it.getJSONObject("properties")
            !p.getBoolean("under") && p.getString("tone") == "solid" && p.getDouble("opacity") > 0.9 && p.getDouble("height") > 3.0
        })
        assertTrue(tunnelCars.all {
            val p = it.getJSONObject("properties")
            p.getBoolean("under") && p.getString("tone") == "dim" && p.getDouble("opacity") in 0.45..0.55 && p.getDouble("height") <= 0.25
        })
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
        val proj = planarProjector(1.24f)
        fun step(focus: Boolean): VehicleGeoJsonFrame {
            drawing.placesInFocus = focus
            val frame = drawing.stepGeoJson(
                visibleBounds = null, zoom = 15.2, pxPerMetre = 1.24f, density = 2f, dark = false,
                tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
            )
            assertEquals("bus", drawing.hitAt(PointF(320f, 320f), 2f, 1.24f, 15.2, 0.0, false, project = proj)?.tripId)
            return frame
        }
        val normal = step(false)
        val focused = step(true)
        val restored = step(false)

        val normalBadge = featuresOf(normal.symbolJson).single { it.getJSONObject("properties").getString("kind") == "badge" }
        val focusedBadge = featuresOf(focused.symbolJson).single { it.getJSONObject("properties").getString("kind") == "badge" }
        val restoredBadge = featuresOf(restored.symbolJson).single { it.getJSONObject("properties").getString("kind") == "badge" }
        assertFalse(normalBadge.getJSONObject("properties").getBoolean("aside"))
        assertTrue(focusedBadge.getJSONObject("properties").getBoolean("aside"))
        assertFalse(restoredBadge.getJSONObject("properties").getBoolean("aside"))

        val focusedCars = featuresOf(focused.bodyJson).filter { it.getJSONObject("properties").getString("kind") == "car" }
        assertTrue(focusedCars.isNotEmpty())
        assertTrue(focusedCars.all { it.getJSONObject("properties").getString("tone") == "aside" })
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
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = 15.2, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        val symbols = featuresOf(frame.symbolJson)
        assertTrue("focused vehicle without heading emits fallback disc", symbols.any { it.getJSONObject("properties").getString("kind") == "disc" })
        assertTrue("focused vehicle emits focus ring", symbols.any { it.getJSONObject("properties").getString("kind") == "focus" })
        val badges = symbols.filter { it.getJSONObject("properties").getString("kind") == "badge" }
        assertEquals(2, badges.size)
        // Selected vehicle is sorted last with aside=false; aside vehicle has aside=true so MapLibre hides its floating badge.
        assertTrue(badges.first().getJSONObject("properties").getBoolean("aside"))
        assertFalse(badges.last().getJSONObject("properties").getBoolean("aside"))

        val proj = planarProjector(pxPerM)
        val focusX = 320f - 60f * pxPerM
        val asideX = 320f + 60f * pxPerM
        assertEquals("focus", drawing.hitAt(PointF(focusX, 320f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
        assertEquals("aside", drawing.hitAt(PointF(asideX, 320f), dp, pxPerM, 15.2, 0.0, true, project = proj)?.tripId)
    }

    @Test fun zoom16BernTramAndArticulatedBusEmitMultiCarTaperedCoachPolygonsAndBellows() {
        val dp = 2.625f
        val zoom = 16.2
        val pxPerM = (dp * 2.0.pow(zoom) / 78271.51696 / cos(Math.toRadians(originLat))).toFloat()
        val tram = vehicle("tram9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 0.0, northM = -20.0, heading = 90f)
        val bus = vehicle("bus10", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = 0.0, northM = 45.0, heading = 90f)
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null), VehicleMotion(bus, null)), received = 1_000L)
        val frame = drawing.stepGeoJson(
            visibleBounds = null, zoom = zoom, pxPerMetre = pxPerM, density = dp, dark = true,
            tunnels = null, nowMs = 2_000L, engineNowS = 100.0,
        )
        val bodyFeatures = featuresOf(frame.bodyJson)
        val cars = bodyFeatures.filter { it.getJSONObject("properties").getString("kind") == "car" }
        val bellows = bodyFeatures.filter { it.getJSONObject("properties").getString("kind") == "bellows" }
        // Tram 9 (7 cars, 6 bellows) + Articulated Bus 10 (2 cars, 1 bellows) = 9 cars, 7 bellows.
        assertEquals(9, cars.size)
        assertEquals(7, bellows.size)
        assertTrue(cars.all { it.getJSONObject("properties").getDouble("height") > 2.5 })
        // Front cab polygons have tapered corners (> 5 ring vertices vs 5 for plain rectangle).
        assertTrue(cars.any {
            it.getJSONObject("geometry").getJSONArray("coordinates").getJSONArray(0).length() >= 7
        })
    }

    @Test fun snapshotSwapCarriesGlidedPositionAndFollowPointWithoutJumping() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()
        val proj = planarProjector(pxPerM)

        val v1 = Vehicle.newBuilder()
            .setTripId("glide-9").setServiceDate("2026-12-17").setLine(line)
            .setFrom(start).setTo(end).setDep(0).setArr(100).setNextSeq(2).setFrac(0.20f)
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()
        val d1 = VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        d1.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 1_000L, 20.0)

        // 20% along [-200..+200] is -120 m east of centre.
        val initialX = 320f - 120f * pxPerM
        assertEquals("glide-9", d1.hitAt(PointF(initialX, 320f), dp, pxPerM, 16.0, 0.0, true, project = proj)?.tripId)

        // Swap to a new VehicleDrawing whose raw answer jumps 180 m ahead to frac = 0.65 (+60 m east).
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 = VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        d2.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 1_033L, 20.033)

        val jumpedX = 320f + 60f * pxPerM
        assertTrue(d2.animating)
        assertEquals("vehicle stays near its carried position on swap", "glide-9", d2.hitAt(PointF(initialX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj)?.tripId)
        assertNull("vehicle must not teleport to raw +60 m answer on swap", d2.hitAt(PointF(jumpedX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj))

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
        drawing.stepGeoJson(null, 16.5, pxPerM, dp, true, null, 1_000L, 150.0)
        val proj = planarProjector(pxPerM)
        // Platform centre (320, 320) hits the first-departing tram; ~44 m behind hits the queued tram.
        assertEquals("front-tram", drawing.hitAt(PointF(320f, 320f), dp, pxPerM, 16.5, 0.0, true, exact = true, project = proj)?.tripId)
        assertEquals("queued-tram", drawing.hitAt(PointF(320f - 44f * pxPerM, 320f), dp, pxPerM, 16.5, 0.0, true, exact = true, project = proj)?.tripId)
    }

    @Test fun reducedMotionShowsHonestUpdatesImmediatelyWithoutGlideAndPreservesRouteFollowAtOneHertz() {
        val dp = 2f
        val pxPerM = 1.24f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()
        val proj = planarProjector(pxPerM)

        val v1 = Vehicle.newBuilder()
            .setTripId("honest-9").setServiceDate("2026-12-17").setLine(line)
            .setFrom(start).setTo(end).setDep(0).setArr(100).setNextSeq(2).setFrac(0.20f)
            .setLive(LiveState.LIVE_STATE_OBSERVED).build()
        val d1 = VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        d1.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 1_000L, 20.0, reducedMotion = true)
        assertFalse("reduced motion must not request 30 fps animation", d1.animating)

        // New answer jumps to frac = 0.65 (+60 m east): reduced motion places directly at +60 m on swap without 3 s glide.
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 = VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        d2.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 1_033L, 20.0, reducedMotion = true)
        val updatedX = 320f + 60f * pxPerM
        val staleX = 320f - 120f * pxPerM
        assertFalse(d2.animating)
        assertEquals("honest-9", d2.hitAt(PointF(updatedX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj)?.tripId)
        assertNull(d2.hitAt(PointF(staleX, 320f), dp, pxPerM, 16.0, 0.0, true, exact = true, project = proj))

        // Mid-second tick (+400 ms) keeps geographic coordinate fixed; +1000 ms low-rate tick advances 4 m/s * 1 s = +4 m east.
        d2.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 1_433L, 20.4, reducedMotion = true)
        val midFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 1_433L, engineNowS = 20.4))
        assertEquals(60.0, (midFollow.lonE7 / 1e7 - originLon) * kx, 0.5)

        d2.stepGeoJson(null, 16.0, pxPerM, dp, true, null, 2_033L, 21.0, reducedMotion = true)
        val steppedFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 2_033L, engineNowS = 21.0))
        assertEquals(64.0, (steppedFollow.lonE7 / 1e7 - originLon) * kx, 0.5)
    }

    @Test fun vehicleUpdateDelayBoundsRateByScreenSpeedAndStopsWhenIdleOrPaused() {
        // Paused or empty or off-screen: stop ticking completely.
        assertEquals(-1L, vehicleUpdateDelayMs(false, false, true, true, true, 15.0, 2f, -1L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, false, false, false, 0.0, 2f, -1L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, true, false, false, 15.0, 2f, 5_000L, false))
        assertEquals(-1L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, -1L, false))

        // Stationary vehicle with upcoming departure or dim event wakes only at that event (>= 1 s).
        assertEquals(12_000L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, 12_000L, false))
        assertEquals(1_000L, vehicleUpdateDelayMs(true, false, true, true, false, 0.0, 2f, 200L, false))

        // Moving vehicles scale delay to <= 1.5 px/step, capped at [33 ms .. 500 ms].
        assertEquals(MIN_VEHICLE_STEP_MS, vehicleUpdateDelayMs(true, false, true, true, true, 30.0, 4f, -1L, false))
        assertEquals(150L, vehicleUpdateDelayMs(true, false, true, true, true, 5.0, 2f, -1L, false))
        assertEquals(MAX_MOVING_STEP_MS, vehicleUpdateDelayMs(true, false, true, true, true, 0.5, 0.5f, -1L, false))

        // Reduced motion ticks at 1 Hz; active follow interpolation ticks at 30 Hz.
        assertEquals(REDUCED_MOTION_STEP_MS, vehicleUpdateDelayMs(true, true, true, true, true, 30.0, 4f, -1L, false))
        assertEquals(MIN_VEHICLE_STEP_MS, vehicleUpdateDelayMs(true, false, false, false, false, 0.0, 2f, -1L, true))
    }
}
