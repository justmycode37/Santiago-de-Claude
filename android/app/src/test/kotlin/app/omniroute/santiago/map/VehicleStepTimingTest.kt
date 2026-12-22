package app.omniroute.santiago.map

import android.content.Context
import android.os.Looper
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Vehicle
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.coroutines.CoroutineContext
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.roundToInt

/** Regression tests for vehicle step pacing and the quarter-pixel publish gate. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleStepTimingTest {
    private class InlineWork : CoroutineDispatcher() {
        val tasks = ArrayDeque<Runnable>()
        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.addLast(block)
        }
        fun drain() {
            while (tasks.isNotEmpty()) {
                tasks.removeFirst().run()
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
    }

    private val originLat = 46.9488
    private val originLon = 7.4391
    private val ky = METRES_PER_DEG
    private val kx = METRES_PER_DEG * cos(Math.toRadians(originLat))
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val work = InlineWork()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var nowMs = 10_000L
    private var engineNowS = 100.0

    private val tram9: Line = Line.newBuilder()
        .setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

    @Before fun setUp() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
    }

    @After fun tearDown() {
        scope.cancel()
    }

    private fun atMetres(eastM: Double, northM: Double): Coord =
        coord(originLat + northM / ky, originLon + eastM / kx)

    private fun encodeHopPath(vararg points: Coord): String {
        val sb = StringBuilder()
        var prevLat = 0
        var prevLon = 0
        fun writeVarint(delta: Int) {
            var v = (delta shl 1) xor (delta shr 31)
            while (v >= 0x20) {
                sb.append(((0x20 or (v and 0x1f)) + 63).toChar())
                v = v ushr 5
            }
            sb.append((v + 63).toChar())
        }
        for (p in points) {
            val lat5 = (p.lat * 100_000.0).roundToInt()
            val lon5 = (p.lon * 100_000.0).roundToInt()
            writeVarint(lat5 - prevLat)
            writeVarint(lon5 - prevLon)
            prevLat = lat5
            prevLon = lon5
        }
        return sb.toString()
    }

    private fun frameFor(vehicles: List<Vehicle>, vehicleTime: Int): MapFrame = MapFrame(
        dark = false,
        satellite = false,
        origin = null,
        destination = null,
        route = RouteInput(null, null, false, null, SignText()),
        userLocation = null,
        heading = null,
        vehicles = vehicles,
        places = emptyList(),
        selectedPlace = null,
        platform = null,
        camera = null,
        topInset = 0.dp,
        bottomInset = 0.dp,
        trails = emptyList(),
        vehicleTime = vehicleTime,
        rotateGestures = true,
        buildings = false,
        hiking = false,
        stations3d = false,
        relief = false,
        accuracy = null,
        error = "",
        onTap = {},
        onPlace = {},
        onVehicle = {},
        onViewport = { _, _ -> },
        onGesture = {},
        onFailure = {},
        onLongPress = {},
        onMapReady = {},
        onCameraChanged = { _, _, _, _ -> },
        onPlatform = { _, _ -> },
        onPinMove = null,
        onStationCredits = {},
        explorer = null,
        overlay = null,
    )

    private fun createMarkers(): MapMarkers = MapMarkers(
        context = context,
        scope = scope,
        allowMeshes = false,
        work = work,
        clockMs = { nowMs },
        engineClockS = { engineNowS },
        platforms = { null },
    ).apply {
        layout(0, 0, 640, 640)
        running = true
    }

    @Test fun standingVisibleFleetUsesSlowStepsAndOffScreenStopsCompletely() {
        val stop = atMetres(0.0, 0.0)
        val nextStop = atMetres(200.0, 0.0)
        val standing = Vehicle.newBuilder()
            .setTripId("wait-1").setServiceDate("2026-12-22").setLine(tram9)
            .setFrom(stop).setTo(stop).setPoint(stop)
            .setDep(115).setArr(115).setNextSeq(2)
            .setOnward(
                Onward.newBuilder().setNextSeq(3).setTo(nextStop).setDep(115).setArr(175)
                    .setWay(HopWay.newBuilder().setPath(encodeHopPath(stop, nextStop)))
            )
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
            .build()
        val drawing = VehicleDrawing(listOf(VehicleMotion(standing, 100, receivedAt = nowMs)), nowMs)
        val scene = MarkerScene()
        scene.begin(originLon, originLat, dark = false, atlasGeneration = 0)
        val sprites = VehicleBenchFixture.WarmSprites()

        // Visible standing vehicle waits for its onward departure in 15 s (not 33 ms).
        val visBox = BBox.newBuilder().setSouthWest(atMetres(-300.0, -300.0)).setNorthEast(atMetres(300.0, 300.0)).build()
        val visStep = drawing.step(scene, sprites, visBox, 16.0, 2f, 2f, false, null, nowMs, engineNowS)
        assertFalse(visStep.hasVisibleMoving)
        val visDelay = vehicleUpdateDelayMs(
            true, false, visStep.hasAnyActiveVehicles, visStep.hasVisibleVehicles,
            visStep.hasVisibleMoving, visStep.maxVisibleSpeedMps, 2f, visStep.nextStaticEventMs, false,
        )
        assertEquals(15_000L, visDelay)

        // All active vehicles off-screen -> step stops completely (-1L).
        val awayBox = BBox.newBuilder().setSouthWest(atMetres(5_000.0, 5_000.0)).setNorthEast(atMetres(5_600.0, 5_600.0)).build()
        val awayStep = drawing.step(scene, sprites, awayBox, 16.0, 2f, 2f, false, null, nowMs, engineNowS)
        assertFalse(awayStep.hasVisibleVehicles)
        assertTrue(awayStep.hasAnyActiveVehicles)
        val awayDelay = vehicleUpdateDelayMs(
            true, false, awayStep.hasAnyActiveVehicles, awayStep.hasVisibleVehicles,
            awayStep.hasVisibleMoving, awayStep.maxVisibleSpeedMps, 2f, awayStep.nextStaticEventMs, false,
        )
        assertEquals(-1L, awayDelay)

        // Standing with no onward departure and already dimmed/past dim window stops once expired.
        val idleOnly = Vehicle.newBuilder()
            .setTripId("idle-1").setServiceDate("2026-12-22").setLine(tram9)
            .setFrom(stop).setTo(stop).setPoint(stop)
            .setLive(LiveState.LIVE_STATE_STALE)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_STALE))
            .build()
        val idleDrawing = VehicleDrawing(listOf(VehicleMotion(idleOnly, 100, receivedAt = nowMs)), nowMs)
        val idleStep = idleDrawing.step(scene, sprites, visBox, 16.0, 2f, 2f, false, null, nowMs + VEHICLE_EXPIRE_MS - 1_000L, engineNowS + 119.0)
        assertFalse(idleStep.hasVisibleMoving)
        assertEquals(1_000L, vehicleUpdateDelayMs(
            true, false, idleStep.hasAnyActiveVehicles, idleStep.hasVisibleVehicles,
            idleStep.hasVisibleMoving, idleStep.maxVisibleSpeedMps, 2f, idleStep.nextStaticEventMs, false,
        ))
    }

    @Test fun differsVisiblyIgnoresSubThresholdMotionButFlagsMetadataOrLargerMoves() {
        val a = MarkerScene().apply {
            begin(originLon, originLat, dark = false, atlasGeneration = 1)
            badge(10.0, 20.0, 1f, 1f, 0, 1, -1, false)
        }
        val tiny = MarkerScene().apply {
            begin(originLon, originLat, dark = false, atlasGeneration = 1)
            badge(10.2, 20.1, 1f, 1f, 0, 1, -1, false)
        }
        assertFalse(tiny.differsVisibly(a, 0.25f))
        assertTrue(tiny.differsVisibly(a, 0.20f))

        val recolored = MarkerScene().apply {
            begin(originLon, originLat, dark = false, atlasGeneration = 1)
            badge(10.0, 20.0, 0.5f, 1f, 0, 1, -1, false)
        }
        assertTrue(recolored.differsVisibly(a, 100f))

        val nanPos = MarkerScene().apply {
            begin(originLon, originLat, dark = false, atlasGeneration = 1)
            badge(Double.NaN, 20.0, 1f, 1f, 0, 1, -1, false)
        }
        assertTrue(nanPos.differsVisibly(a, 100f))

        val newGen = MarkerScene().apply {
            begin(originLon, originLat, dark = false, atlasGeneration = 2)
            badge(10.0, 20.0, 1f, 1f, 0, 1, -1, false)
        }
        assertTrue(newGen.differsVisibly(a, 100f))
    }

    @Test fun subQuarterPixelTickDoesNotPublishUntilAccumulatedDriftReachesThreshold() {
        val start = atMetres(-100.0, 0.0)
        val end = atMetres(100.0, 0.0)
        // 200 m over 2000 s = 0.10 m/s true speed (~0.147 Mercator m/s at Bern).
        val creeping = Vehicle.newBuilder()
            .setTripId("creep").setServiceDate("2026-12-22").setLine(tram9)
            .setFrom(start).setTo(end).setDep(0).setArr(2_000).setNextSeq(2).setFrac(0.5f)
            .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)))
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
            .build()

        val view = createMarkers()
        val dp = context.resources.displayMetrics.density
        val zoom = 16.0
        val pxPerM = (dp * 2.0.pow(zoom) / 78271.51696 / cos(Math.toRadians(originLat))).toFloat()

        nowMs = 10_000L
        engineNowS = 1_000.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(listOf(creeping), vehicleTime = 1_000))
        work.drain()
        view.stepFleetForTest(originLat, originLon, zoom = zoom, pxPerMetre = pxPerM)

        val publishedX0 = view.currentVehicleScene.badgeF[0]
        val skipped0 = view.skippedVehiclePublishesForTest

        // Advance 500 ms -> 0.05 m goal (~0.173 m glided = 0.253 Mercator m < 0.299 m = 0.25 px at dp=1). Must skip publish!
        nowMs = 10_500L
        engineNowS = 1_000.5
        view.stepTickForTest()
        assertEquals(skipped0 + 1, view.skippedVehiclePublishesForTest)
        assertEquals(publishedX0, view.currentVehicleScene.badgeF[0], 0f)

        // Advance engine clock by 5 s (0.50 m true = 0.73 Mercator m > 0.25 px) so glide crosses threshold and publishes.
        nowMs = 11_000L
        engineNowS = 1_005.0
        val delay = view.stepTickForTest()
        val after = view.currentVehicleScene.badgeF[0]
        assertTrue(
            "accumulated >= 0.25 px drift must publish (dp=$dp, zoom=$zoom, delay=$delay, skipped=$skipped0->${view.skippedVehiclePublishesForTest}, x0=$publishedX0, now=$after)",
            after > publishedX0 + 0.1f,
        )
        view.release()
    }
}
