package app.omniroute.santiago.map

import android.content.Context
import android.graphics.PointF
import android.os.Looper
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.FollowState
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Vehicle
import kante.v1.Walk
import kante.v1.WalkPoint
import kotlin.coroutines.CoroutineContext
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapPerformancePassTest {
    @get:Rule val rules = SharedRules.use()

    private class ControlledWorkDispatcher : CoroutineDispatcher() {
        val tasks = ArrayDeque<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.addLast(block)
        }

        fun drain() {
            while (tasks.isNotEmpty()) {
                tasks.removeFirst().run()
            }
        }
    }

    private val originLat = 46.9488
    private val originLon = 7.4391
    private val ky = METRES_PER_DEG
    private val kx = METRES_PER_DEG * cos(Math.toRadians(originLat))

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val workQueue = ControlledWorkDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var nowMs = 10_000L
    private var engineNowS = 100.0

    private val tram9Line: Line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

    @Before
    fun setUp() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
        FollowMarkerSprites.trim()
    }

    @After
    fun tearDown() {
        scope.cancel()
    }

    private fun atMetres(eastM: Double, northM: Double): Coord = coord(originLat + northM / ky, originLon + eastM / kx)

    private fun bbox(delta: Double): BBox =
        BBox.newBuilder()
            .setSouthWest(coord(originLat - delta, originLon - delta))
            .setNorthEast(coord(originLat + delta, originLon + delta))
            .build()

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

    private fun pointVehicle(
        id: String,
        eastM: Double,
        northM: Double,
        headsign: String = "Wabern",
    ): Vehicle =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(tram9Line)
            .setHeadsign(headsign)
            .setPoint(atMetres(eastM, northM))
            .setHeading(90f)
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
            .build()

    private fun planarProjector(
        pxPerMetre: Float,
        centerLat: Double = originLat,
        centerLon: Double = originLon,
        cx: Float = 320f,
        cy: Float = 320f,
    ): (DoubleArray, DoubleArray) -> Unit = { coords, out ->
        for (i in coords.indices step 2) {
            val eastM = (coords[i + 1] - centerLon) * kx
            val northM = (coords[i] - centerLat) * ky
            out[i] = cx + eastM * pxPerMetre
            out[i + 1] = cy - northM * pxPerMetre
        }
    }

    private fun walkJourney(): Journey {
        val origin = coord(originLat, originLon)
        val walk =
            Walk.newBuilder()
                .setFrom(WalkPoint.newBuilder().setName("Bern").setPos(origin))
                .setTo(WalkPoint.newBuilder().setName("Bern").setPos(atMetres(100.0, 0.0)))
                .build()
        return Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).build()
    }

    private fun frameFor(
        vehicles: List<Vehicle> = emptyList(),
        vehicleTime: Int? = null,
        dark: Boolean = false,
        satellite: Boolean = false,
        userLocation: Coord? = null,
        heading: Float? = null,
        accuracy: Float? = null,
        follow: FollowState? = null,
        camera: MapCamera? = null,
        topInset: Dp = 0.dp,
        bottomInset: Dp = 0.dp,
        covered: Boolean = false,
        onVehicle: (Vehicle) -> Unit = {},
    ): MapFrame =
        MapFrame(
            covered = covered,
            dark = dark,
            satellite = satellite,
            origin = null,
            destination = null,
            route = RouteInput(null, null, dark, null, SignText()),
            userLocation = userLocation,
            heading = heading,
            vehicles = vehicles,
            places = emptyList(),
            selectedPlace = null,
            platform = null,
            camera = camera,
            topInset = topInset,
            bottomInset = bottomInset,
            trails = emptyList(),
            vehicleTime = vehicleTime,
            rotateGestures = true,
            buildings = false,
            hiking = false,
            stations3d = false,
            relief = false,
            accuracy = accuracy,
            error = "",
            onTap = {},
            onPlace = {},
            onVehicle = onVehicle,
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
            follow = follow,
        )

    private fun createMarkers(): MapMarkers =
        MapMarkers(
                context = context,
                scope = scope,
                allowMeshes = false,
                work = workQueue,
                clockMs = { nowMs },
                engineClockS = { engineNowS },
                platforms = { null },
            )
            .apply {
                layout(0, 0, 640, 640)
                running = true
            }

    private fun drainAll() {
        while (workQueue.tasks.isNotEmpty()) {
            workQueue.drain()
            shadowOf(Looper.getMainLooper()).idle()
        }
    }

    @Test
    fun visibleBoundsCacheReusesStationaryBoxAndInvalidatesOnMoveResizeInsetsBearingTilt() {
        val view = createMarkers()
        val box1 = bbox(0.01)
        val box2 = bbox(0.02)

        // Stationary 30 Hz calls compute visible bounds only once.
        repeat(30) {
            val resolved = view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 0.0, 0.0, null) { box1 }
            assertSame(box1, resolved)
        }
        assertEquals(1, view.visibleBoundsComputesForTest)
        assertTrue(view.hasCachedVisibleBoundsForTest)

        // Camera move invalidates immediately.
        view.onCameraMove()
        assertFalse(view.hasCachedVisibleBoundsForTest)
        assertSame(box2, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 0.0, 0.0, null) { box2 })
        assertEquals(2, view.visibleBoundsComputesForTest)

        // Bearing change invalidates.
        assertSame(box1, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 35.0, 0.0, null) { box1 })
        assertEquals(3, view.visibleBoundsComputesForTest)
        assertSame(box1, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 35.0, 0.0, null) { box2 })
        assertEquals(3, view.visibleBoundsComputesForTest)

        // Tilt change invalidates.
        assertSame(box2, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 35.0, 45.0, null) { box2 })
        assertEquals(4, view.visibleBoundsComputesForTest)
        assertSame(box2, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 35.0, 45.0, null) { box1 })
        assertEquals(4, view.visibleBoundsComputesForTest)

        // Camera padding (insets) change invalidates; equal values hit cache.
        val padA = doubleArrayOf(0.0, 120.0, 0.0, 240.0)
        assertSame(box1, view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 35.0, 45.0, padA) { box1 })
        assertEquals(5, view.visibleBoundsComputesForTest)
        assertSame(
            box1,
            view.resolveVisibleBoundsForTest(
                originLat,
                originLon,
                16.0,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 240.0),
            ) {
                box2
            },
        )
        assertEquals(5, view.visibleBoundsComputesForTest)
        assertSame(
            box2,
            view.resolveVisibleBoundsForTest(
                originLat,
                originLon,
                16.0,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box2
            },
        )
        assertEquals(6, view.visibleBoundsComputesForTest)

        // Zoom and target move invalidate.
        assertSame(
            box1,
            view.resolveVisibleBoundsForTest(
                originLat,
                originLon,
                16.5,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box1
            },
        )
        assertEquals(7, view.visibleBoundsComputesForTest)
        assertSame(
            box2,
            view.resolveVisibleBoundsForTest(
                originLat + 0.001,
                originLon,
                16.5,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box2
            },
        )
        assertEquals(8, view.visibleBoundsComputesForTest)

        // View resize invalidates via onSizeChanged.
        view.layout(0, 0, 800, 640)
        assertFalse(view.hasCachedVisibleBoundsForTest)
        assertSame(
            box1,
            view.resolveVisibleBoundsForTest(
                originLat + 0.001,
                originLon,
                16.5,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box1
            },
        )
        assertEquals(9, view.visibleBoundsComputesForTest)

        // Compose topInset / bottomInset changes invalidate cached bounds.
        view.bind(frameFor(topInset = 0.dp, bottomInset = 0.dp))
        assertSame(
            box1,
            view.resolveVisibleBoundsForTest(
                originLat + 0.001,
                originLon,
                16.5,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box1
            },
        )
        assertEquals(9, view.visibleBoundsComputesForTest)
        view.bind(frameFor(topInset = 120.dp, bottomInset = 0.dp))
        assertFalse(view.hasCachedVisibleBoundsForTest)
        assertSame(
            box2,
            view.resolveVisibleBoundsForTest(
                originLat + 0.001,
                originLon,
                16.5,
                35.0,
                45.0,
                doubleArrayOf(0.0, 120.0, 0.0, 320.0),
            ) {
                box2
            },
        )
        assertEquals(10, view.visibleBoundsComputesForTest)
        view.bind(frameFor(topInset = 120.dp, bottomInset = 96.dp))
        assertFalse(view.hasCachedVisibleBoundsForTest)

        // Style detach and release invalidate cleanly.
        view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 0.0, 0.0, null) { box1 }
        assertTrue(view.hasCachedVisibleBoundsForTest)
        view.attachStyle(null, dark = false)
        assertFalse(view.hasCachedVisibleBoundsForTest)

        view.resolveVisibleBoundsForTest(originLat, originLon, 16.0, 0.0, 0.0, null) { box1 }
        assertTrue(view.hasCachedVisibleBoundsForTest)
        view.release()
        assertFalse(view.hasCachedVisibleBoundsForTest)

        // Pure cache rejects null, zero dimensions, and non-finite coordinates.
        val raw = VisibleBoundsCache()
        raw.prime(originLat, originLon, 16.0, 0.0, 0.0, null, 640, 640, null)
        assertFalse(raw.hasCached)
        raw.prime(Double.NaN, originLon, 16.0, 0.0, 0.0, null, 640, 640, box1)
        assertFalse(raw.hasCached)
        raw.prime(originLat, originLon, 16.0, 0.0, 0.0, null, 0, 640, box1)
        assertFalse(raw.hasCached)
    }

    @Test
    fun headingAndUserLocationOnlyUpdatesSkipFullFleetStepAndPreserveSelection() {
        val view = createMarkers()
        val tram = pointVehicle("tram-9", eastM = 0.0, northM = 0.0)
        val fleetList = listOf(tram)
        var tappedId: String? = null
        val userStart = atMetres(30.0, 0.0)

        view.viewportCenterOverride = originLat to originLon
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = userStart,
                heading = 0f,
                accuracy = 12f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        drainAll()
        view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f, projectBulk = planarProjector(2f))

        val vehStepsBefore = view.vehicleStepsForTest
        val followStepsBefore = view.followStepsForTest

        // 10 Hz compass stream via fast updateHeading() path must not re-step the vehicle fleet.
        for (i in 1..10) {
            nowMs += 100L
            view.updateHeading(i * 10f)
        }
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)
        assertEquals(followStepsBefore + 10, view.followStepsForTest)
        assertEquals(100f, view.currentFollowScene.gpsHeading, 0.01f)

        // Heading-only bind() also skips full fleet stepping.
        nowMs += 100L
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = userStart,
                heading = 145f,
                accuracy = 12f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)
        assertEquals(145f, view.currentFollowScene.gpsHeading, 0.01f)

        // User-location + accuracy-only bind() updates Follow layer without re-stepping vehicles.
        nowMs += 100L
        val movedUser = atMetres(55.0, 20.0)
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = movedUser,
                heading = 145f,
                accuracy = 8f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)
        val scene = view.currentFollowScene
        assertEquals(movedUser.lat, scene.latitude(scene.gpsY.toDouble()), 1e-5)
        assertEquals(movedUser.lon, scene.longitude(scene.gpsX.toDouble()), 1e-5)

        // Vehicle selection stays accurate after follow-only updates.
        assertTrue(view.select(PointF(320f, 320f), exact = true))
        assertEquals("tram-9", tappedId)

        // Without any GPS dot or Follow state, compass updates do zero work on both channels.
        nowMs += 100L
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = null,
                heading = 10f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        val vehNoUser = view.vehicleStepsForTest
        val followNoUser = view.followStepsForTest
        nowMs += 100L
        view.updateHeading(45f)
        nowMs += 100L
        view.updateHeading(90f)
        nowMs += 100L
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = null,
                heading = 180f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        assertEquals(vehNoUser, view.vehicleStepsForTest)
        assertEquals(followNoUser, view.followStepsForTest)
        view.release()
    }

    @Test
    fun movingVehicleAdvancesOnScheduleUnderFollowAnimationWithoutStalePosition() {
        val view = createMarkers()
        val pxPerM = 2f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val moving =
            Vehicle.newBuilder()
                .setTripId("moving-tram")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)).build())
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val vehicles = listOf(moving)
        val userPos = coord(originLat, originLon)
        var tappedId: String? = null

        nowMs = 10_000L
        engineNowS = 20.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(
            frameFor(
                vehicles = vehicles,
                vehicleTime = 20,
                userLocation = userPos,
                heading = 0f,
                accuracy = 10f,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        drainAll()
        val firstDelay =
            view.stepFleetForTest(
                originLat,
                originLon,
                zoom = 16.2,
                pxPerMetre = pxPerM,
                projectBulk = planarProjector(pxPerM),
            )
        assertEquals(188L, firstDelay)
        val initialBadgeX = view.currentVehicleScene.badgeF[0]
        val vehSteps0 = view.vehicleStepsForTest

        // Enter Follow with GPS and trigger smooth heading interpolation (33 ms cadence).
        nowMs = 10_010L
        engineNowS = 20.01
        val follow =
            FollowState(
                journey = walkJourney(),
                legIndex = 0,
                position = userPos,
                bearing = 0f,
                gps = true,
                accuracyM = 10f,
            )
        view.bind(
            frameFor(
                vehicles = vehicles,
                vehicleTime = 20,
                userLocation = userPos,
                heading = 0f,
                accuracy = 10f,
                follow = follow,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        assertEquals(vehSteps0, view.vehicleStepsForTest)

        nowMs = 10_020L
        engineNowS = 20.02
        view.updateHeading(90f)
        assertEquals(vehSteps0, view.vehicleStepsForTest)

        val followStepsBefore = view.followStepsForTest
        for (tickAt in listOf(10_053L, 10_086L, 10_119L, 10_152L)) {
            nowMs = tickAt
            engineNowS = 20.0 + (tickAt - 10_000L) / 1000.0
            assertTrue(view.stepTickForTest() > 0L)
            assertEquals(
                "follow tick before vehicle deadline must not re-step fleet",
                vehSteps0,
                view.vehicleStepsForTest,
            )
        }
        assertEquals(followStepsBefore + 4, view.followStepsForTest)

        // Vehicle deadline arrives at 10_188 ms: fleet advances on time with no starvation.
        nowMs = 10_188L
        engineNowS = 20.188
        view.stepTickForTest()
        assertEquals(vehSteps0 + 1, view.vehicleStepsForTest)

        // Continue ticking across 2.4 seconds: once Follow animation settles, only vehicles step and move east.
        var settledFollowSteps = -1
        for (step in 1..8) {
            nowMs += 300L
            engineNowS += 0.3
            view.stepTickForTest()
            if (step == 2) settledFollowSteps = view.followStepsForTest
        }
        assertEquals(
            "settled follow layer must stop stepping during vehicle ticks",
            settledFollowSteps,
            view.followStepsForTest,
        )
        assertTrue(
            "vehicle must advance east without stale position",
            view.currentVehicleScene.badgeF[0] > initialBadgeX + 5f,
        )

        // Selection hits the tram at its advanced position (~-109.65 m east).
        tappedId = null
        assertTrue(view.select(PointF(320f - 109.65f * pxPerM, 320f), exact = true))
        assertEquals("moving-tram", tappedId)
        view.release()
    }

    @Test
    fun vehiclesBehindAFullHeightSheetStepSlowlyAndCatchUpWhenItIsPulledDown() {
        val view = createMarkers()
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val vehicles =
            listOf(
                Vehicle.newBuilder()
                    .setTripId("moving-tram")
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setFrom(start)
                    .setTo(end)
                    .setDep(0)
                    .setArr(100)
                    .setNextSeq(2)
                    .setFrac(0.20f)
                    .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)).build())
                    .setLive(LiveState.LIVE_STATE_OBSERVED)
                    .build(),
            )
        engineNowS = 20.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(vehicles, vehicleTime = 20))
        drainAll()
        fun step() =
            view.stepFleetForTest(originLat, originLon, zoom = 16.2, pxPerMetre = 2f, projectBulk = planarProjector(2f))
        assertEquals(188L, step())

        // Half the map is free: nothing changes. Only a strip at the top is: the vehicles keep up twice a second.
        val density = context.resources.displayMetrics.density
        view.bind(frameFor(vehicles, vehicleTime = 20, bottomInset = (320 / density).dp))
        assertEquals(188L, step())
        view.bind(frameFor(vehicles, vehicleTime = 20, bottomInset = (640 / density - 60).dp))
        assertEquals(500L, step())
        val steps = view.vehicleStepsForTest
        nowMs += 200L
        engineNowS += 0.2
        assertEquals(300L, view.stepTickForTest())
        assertEquals(steps, view.vehicleStepsForTest)

        // Pulled down again: the vehicles are where they belong in the same frame.
        view.bind(frameFor(vehicles, vehicleTime = 20, bottomInset = (320 / density).dp))
        assertEquals(steps + 1, view.vehicleStepsForTest)
        view.release()
    }

    @Test
    fun vehiclesBehindAnOpaquePageStandStillAndCatchUpWhenItMoves() {
        val view = createMarkers()
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val vehicles =
            listOf(
                Vehicle.newBuilder()
                    .setTripId("moving-tram")
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setFrom(start)
                    .setTo(end)
                    .setDep(0)
                    .setArr(100)
                    .setNextSeq(2)
                    .setFrac(0.20f)
                    .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)).build())
                    .setLive(LiveState.LIVE_STATE_OBSERVED)
                    .build(),
            )
        engineNowS = 20.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(vehicles, vehicleTime = 20))
        drainAll()
        fun step() =
            view.stepFleetForTest(originLat, originLon, zoom = 16.2, pxPerMetre = 2f, projectBulk = planarProjector(2f))
        assertEquals(188L, step())

        // Settings covers the map: no step is due however long it stays, and no timer runs for one.
        view.bind(frameFor(vehicles, vehicleTime = 20, covered = true))
        val steps = view.vehicleStepsForTest
        assertEquals(-1L, view.stepTickForTest())
        nowMs += 5_000L
        engineNowS += 5.0
        assertEquals(-1L, view.stepTickForTest())
        assertEquals(steps, view.vehicleStepsForTest)

        // As soon as the page moves, the vehicles are where they belong.
        view.bind(frameFor(vehicles, vehicleTime = 20))
        assertEquals(steps + 1, view.vehicleStepsForTest)
        assertTrue(view.stepTickForTest() > 0L)
        view.release()
    }

    @Test
    fun themeOrDarkSwitchWhileCoveredSkipsMainThreadStepAndCatchesUpWhenUncovered() {
        val view = createMarkers()
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val vehicles =
            listOf(
                Vehicle.newBuilder()
                    .setTripId("moving-tram")
                    .setServiceDate("2026-12-17")
                    .setLine(tram9Line)
                    .setFrom(start)
                    .setTo(end)
                    .setDep(0)
                    .setArr(100)
                    .setNextSeq(2)
                    .setFrac(0.20f)
                    .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)).build())
                    .setLive(LiveState.LIVE_STATE_OBSERVED)
                    .build(),
            )
        engineNowS = 20.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(vehicles, vehicleTime = 20, dark = false))
        drainAll()
        val initialSteps = view.vehicleStepsForTest

        view.bind(frameFor(vehicles, vehicleTime = 20, dark = false, covered = true))
        val coveredSteps = view.vehicleStepsForTest
        assertEquals(initialSteps, coveredSteps)

        view.bind(frameFor(vehicles, vehicleTime = 20, dark = true, covered = true))
        assertEquals(coveredSteps, view.vehicleStepsForTest)
        assertEquals(-1L, view.stepTickForTest())
        assertTrue("Expected theme prewarm task off main", workQueue.tasks.isNotEmpty())
        drainAll()
        assertEquals(coveredSteps, view.vehicleStepsForTest)

        view.bind(frameFor(vehicles, vehicleTime = 20, dark = true, satellite = true, covered = true))
        assertEquals(coveredSteps, view.vehicleStepsForTest)
        assertEquals(-1L, view.stepTickForTest())
        drainAll()
        assertEquals(coveredSteps, view.vehicleStepsForTest)

        view.bind(frameFor(vehicles, vehicleTime = 20, dark = true, satellite = true, covered = false))
        assertEquals(coveredSteps + 1, view.vehicleStepsForTest)
        view.release()
    }

    @Test
    fun batterySaverLetsVehiclesMoveTenTimesASecondAtMost() {
        fun firstDelay(): Long {
            val view = createMarkers()
            val start = atMetres(-200.0, 0.0)
            val end = atMetres(200.0, 0.0)
            engineNowS = 20.0
            view.viewportCenterOverride = originLat to originLon
            view.bind(
                frameFor(
                    listOf(
                        Vehicle.newBuilder()
                            .setTripId("moving-tram")
                            .setServiceDate("2026-12-17")
                            .setLine(tram9Line)
                            .setFrom(start)
                            .setTo(end)
                            .setDep(0)
                            .setArr(100)
                            .setNextSeq(2)
                            .setFrac(0.20f)
                            .setWay(HopWay.newBuilder().setPath(encodeHopPath(start, end)).build())
                            .setLive(LiveState.LIVE_STATE_OBSERVED)
                            .build(),
                    ),
                    vehicleTime = 20,
                ),
            )
            drainAll()
            return view
                .stepFleetForTest(originLat, originLon, zoom = 16.2, pxPerMetre = 8f, projectBulk = planarProjector(8f))
                .also { view.release() }
        }
        assertEquals(47L, firstDelay())
        val power = shadowOf(context.getSystemService(android.os.PowerManager::class.java))
        power.setIsPowerSaveMode(true)
        try {
            assertEquals(100L, firstDelay())
        } finally {
            power.setIsPowerSaveMode(false)
        }
    }

    @Test
    fun compassOnlyFollowUpdatesPreserveGlidingGpsPositionWithoutResteppingFleet() {
        val view = createMarkers()
        val tram = pointVehicle("tram-9", eastM = 0.0, northM = 0.0)
        val fleetList = listOf(tram)
        val startPos = coord(originLat, originLon)
        val targetPos = atMetres(80.0, 0.0)

        nowMs = 10_000L
        engineNowS = 100.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = startPos,
                heading = 0f,
                accuracy = 10f,
                follow =
                    FollowState(
                        journey = walkJourney(),
                        legIndex = 0,
                        position = startPos,
                        bearing = 0f,
                        gps = true,
                        accuracyM = 10f,
                    ),
            ),
        )
        drainAll()
        view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f, projectBulk = planarProjector(2f))
        val vehStepsBefore = view.vehicleStepsForTest

        // Start a 600ms GPS glide along the walk leg.
        nowMs = 10_100L
        view.bind(
            frameFor(
                vehicles = fleetList,
                vehicleTime = 100,
                userLocation = targetPos,
                heading = 0f,
                accuracy = 10f,
                follow =
                    FollowState(
                        journey = walkJourney(),
                        legIndex = 0,
                        position = targetPos,
                        bearing = 0f,
                        gps = true,
                        accuracyM = 10f,
                    ),
            ),
        )
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)

        // Mid-glide compass-only ticks must keep advancing GPS toward targetPos and rotate heading.
        nowMs = 10_250L
        view.updateHeading(90f)
        val midScene = view.currentFollowScene
        val midLon = midScene.longitude(midScene.gpsX.toDouble())
        assertTrue(
            "GPS dot must remain on glide between start and target",
            midLon > startPos.lon && midLon < targetPos.lon,
        )
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)

        // Settle both glide and heading smoothly; follow ticks must stop once settled.
        nowMs = 10_800L
        val settledDelay = view.stepTickForTest()
        assertTrue(
            "settled follow must stop requesting 33ms ticks (got $settledDelay)",
            settledDelay < 0L || settledDelay > MIN_VEHICLE_STEP_MS,
        )
        val settledFollowSteps = view.followStepsForTest
        val endScene = view.currentFollowScene
        assertEquals(targetPos.lat, endScene.latitude(endScene.gpsY.toDouble()), 1e-5)
        assertEquals(targetPos.lon, endScene.longitude(endScene.gpsX.toDouble()), 1e-5)
        assertEquals(90f, endScene.gpsHeading, 0.5f)
        nowMs = 10_850L
        view.stepTickForTest()
        assertEquals(settledFollowSteps, view.followStepsForTest)
        assertEquals(vehStepsBefore, view.vehicleStepsForTest)
        view.release()
    }

    @Test
    fun prewarmWarmsSelectedAndNearestHeadsignsBoundedRespectsNightMapAndZoomGate() {
        val density = 2f
        val motions =
            (0 until 39).map { i ->
                VehicleMotion(
                    pointVehicle("v-$i", eastM = i * 5.0, northM = 0.0, headsign = "Station $i"),
                    engineTime = 100,
                )
            } +
                VehicleMotion(
                    pointVehicle("sel", eastM = 500.0, northM = 0.0, headsign = "Selected Terminus"),
                    engineTime = 100,
                    selected = true,
                )
        val drawing = VehicleDrawing(motions, received = 1_000L)

        // Dark mode over aerial imagery: badges use dark=true, headsigns use nightMap=false.
        drawing.prewarm(
            density = density,
            dark = true,
            nightMap = false,
            includeHeadsigns = true,
            maxNewHeadsigns = 12,
        )
        assertNotNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Selected Terminus", dark = false), density))
        assertNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Selected Terminus", dark = true), density))
        val warmedRegular =
            (0 until 39).count { i ->
                VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Station $i", dark = false), density) != null
            }
        assertTrue("nearest station headsigns should warm within cap (got $warmedRegular)", warmedRegular in 8..11)

        // Cooperative cancellation stops prewarm before creating new sprites.
        VehicleGlyphCache.trim()
        drawing.prewarm(
            density = density,
            dark = true,
            nightMap = true,
            includeHeadsigns = true,
            shouldContinue = { false },
        )
        assertNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Selected Terminus", dark = true), density))

        // Low-memory cache caps headsign warmup by byte budget as well as count.
        VehicleGlyphCache.configure(lowMemory = true)
        VehicleGlyphCache.trim()
        val allHeadsigns = (0 until 40).map { VehicleHeadsignKey("→ Long Station Name $it Bahnhof", dark = false) }
        val createdLowMem = VehicleGlyphCache.prewarmHeadsigns(allHeadsigns, density = density, maxNew = 24)
        assertTrue("low-memory headsign prewarm must be bounded (got $createdLowMem)", createdLowMem in 1..20)

        // MapMarkers gates off-main headsign prewarm by zoom and respects nightMap.
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
        val dp = context.resources.displayMetrics.density
        val view = createMarkers()
        val hbTram = pointVehicle("hb-tram", eastM = 0.0, northM = 0.0, headsign = "Zürich HB")

        view.bind(
            frameFor(
                vehicles = listOf(hbTram),
                vehicleTime = 100,
                dark = true,
                satellite = false,
                camera = MapCamera(1L, zoom = 13.0),
            ),
        )
        drainAll()
        assertNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Zürich HB", dark = true), dp))

        view.bind(
            frameFor(
                vehicles = listOf(hbTram),
                vehicleTime = 101,
                dark = true,
                satellite = false,
                camera = MapCamera(2L, zoom = 16.5),
            ),
        )
        drainAll()
        assertNotNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Zürich HB", dark = true), dp))

        view.bind(
            frameFor(
                vehicles = listOf(hbTram),
                vehicleTime = 102,
                dark = true,
                satellite = true,
                camera = MapCamera(3L, zoom = 16.5),
            ),
        )
        drainAll()
        assertNotNull(VehicleGlyphCache.peekHeadsign(VehicleHeadsignKey("→ Zürich HB", dark = false), dp))
        view.release()
    }
}
