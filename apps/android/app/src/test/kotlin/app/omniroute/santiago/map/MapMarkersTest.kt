package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PointF
import android.os.Looper
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.util.concurrent.TimeUnit
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle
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
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapMarkersTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private class ControlledWorkDispatcher : CoroutineDispatcher() {
        val tasks = ArrayDeque<Runnable>()
        var dispatched = 0
            private set

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            dispatched++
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
    private var scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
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

    private fun hopWay(vararg points: Coord): HopWay = HopWay.newBuilder().setPath(encodeHopPath(*points)).build()

    private fun pointVehicle(id: String, eastM: Double, northM: Double): Vehicle =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(tram9Line)
            .setHeadsign("Wabern")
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

    private fun frameFor(
        vehicles: List<Vehicle>,
        vehicleTime: Int?,
        trip: Trip? = null,
        places: List<Place> = emptyList(),
        selectedPlace: Place? = null,
        searchPins: Boolean = false,
        hiking: Boolean = false,
        reducedMotion: Boolean = false,
        onVehicle: (Vehicle) -> Unit = {},
    ): MapFrame =
        MapFrame(
            dark = false,
            satellite = false,
            origin = null,
            destination = null,
            route = RouteInput(null, trip, false, null, SignText()),
            userLocation = null,
            heading = null,
            vehicles = vehicles,
            places = places,
            selectedPlace = selectedPlace,
            platform = null,
            camera = null,
            topInset = 0.dp,
            bottomInset = 0.dp,
            trails = emptyList(),
            vehicleTime = vehicleTime,
            rotateGestures = true,
            buildings = false,
            hiking = hiking,
            stations3d = false,
            relief = false,
            accuracy = null,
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
            reducedMotion = reducedMotion,
            searchPins = searchPins,
        )

    private fun createMarkers(): MapMarkers =
        MapMarkers(
                context = context,
                scope = scope,
                allowMeshes = false,
                work = workQueue,
                clockMs = { nowMs },
                engineClockS = { engineNowS },
                // Keep both phases on the controlled worker instead of launching
                // an unrelated real-time asset decode outside the test scheduler.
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
    fun openingCachedTripAndFeedDoesNotResetPositionAge() {
        val view = createMarkers()
        val cached =
            Trip.newBuilder()
                .setTripId("old")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .addCalls(
                    StopCall.newBuilder().setSeq(1).setDep(100).setQuay(Quay.newBuilder().setPos(atMetres(80.0, 0.0))),
                )
                .setPosition(
                    Position.newBuilder()
                        .setT(100)
                        .setState(PositionState.POSITION_STATE_AT)
                        .setSeq(1)
                        .setPoint(atMetres(80.0, 0.0)),
                )
                .build()
        val feed = listOf(pointVehicle("second", eastM = 20.0, northM = 0.0))
        assertFalse(isTripSubstituteExpired(cached, nowMs, nowMs, 219.9))
        engineNowS = 220.0
        assertTrue(isTripSubstituteExpired(cached, nowMs, nowMs, engineNowS))
        view.bind(frameFor(vehicles = feed, vehicleTime = 100, trip = cached))
        drainAll()
        assertTrue(view.activeKeysSnapshot.isEmpty())
        view.bind(frameFor(vehicles = feed, vehicleTime = 220, trip = cached))
        drainAll()
        assertEquals(setOf("second"), view.activeKeysSnapshot.map { it.tripId }.toSet())
        view.release()
    }

    @Test
    fun panOver800mNeverBuildsInsideOnDrawCoalescesRapidPansAndBuildsOffMain() {
        val view = createMarkers()
        val westCluster = (1..360).map { i -> pointVehicle("west-$i", eastM = i * 0.5, northM = 0.0) }
        val eastCluster = (1..360).map { i -> pointVehicle("east-$i", eastM = 3_200.0 + i * 0.5, northM = 0.0) }
        val largeFeed = westCluster + eastCluster

        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(vehicles = largeFeed, vehicleTime = 100))

        // Heavy resolution and motion construction happen off-main, not synchronously inside bind().
        assertEquals(0, view.activeDrawing.vehicleCount)
        assertEquals(1, workQueue.dispatched)
        drainAll()
        assertEquals(FLEET_MAX_VEHICLES, view.activeDrawing.vehicleCount)
        assertTrue(view.activeDrawing.containsKey(VehicleKey("west-1", "2026-12-17")))
        assertFalse(view.activeDrawing.containsKey(VehicleKey("east-360", "2026-12-17")))

        // First >800 m pan: step pass itself must NOT run or dispatch fleet build synchronously.
        val beforeFirstPan = workQueue.dispatched
        nowMs += 16L
        val pan1 = atMetres(950.0, 0.0)
        view.stepFleetForTest(
            pan1.lat,
            pan1.lon,
            zoom = 15.2,
            pxPerMetre = 1.24f,
            projectBulk = planarProjector(1.24f, pan1.lat, pan1.lon),
        )
        assertEquals("step pass must never schedule/build synchronously", beforeFirstPan, workQueue.dispatched)

        // Posted callback dispatches off-main once step returns.
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(beforeFirstPan + 1, workQueue.dispatched)
        drainAll()

        // Rapid multi-step pan across 1.9 km -> 3.3 km within the coalesce window coalesces into a single off-main
        // build.
        val beforeBurst = workQueue.dispatched
        for (eastM in listOf(1_900.0, 2_400.0, 2_900.0, 3_300.0)) {
            nowMs += 15L
            val target = atMetres(eastM, 0.0)
            view.stepFleetForTest(
                target.lat,
                target.lon,
                zoom = 15.2,
                pxPerMetre = 1.24f,
                projectBulk = planarProjector(1.24f, target.lat, target.lon),
            )
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("burst pan frames within coalesce window must not spam builds", beforeBurst, workQueue.dispatched)

        nowMs += 40L
        shadowOf(Looper.getMainLooper()).idleFor(100, TimeUnit.MILLISECONDS)
        assertEquals("coalesced pan dispatches exactly one off-main reselect", beforeBurst + 1, workQueue.dispatched)
        drainAll()

        assertEquals(FLEET_MAX_VEHICLES, view.activeDrawing.vehicleCount)
        // The pan ends at 3,300 m. east-200 is centred, while east-1 is
        // 99.5 m away and outside the nearest 300 (a radius of about 75 m).
        assertTrue(view.activeDrawing.containsKey(VehicleKey("east-200", "2026-12-17")))
        assertFalse(view.activeDrawing.containsKey(VehicleKey("east-1", "2026-12-17")))
        assertFalse(view.activeDrawing.containsKey(VehicleKey("west-1", "2026-12-17")))
    }

    @Test
    fun poiTapAndPanWhileAnswerQueuedPreserveNewAnswerAndMissedGraceContinuity() {
        val view = createMarkers()
        val v1 = pointVehicle("v1", eastM = 0.0, northM = 0.0)
        val v2 = pointVehicle("v2", eastM = 30.0, northM = 0.0)

        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(vehicles = listOf(v1, v2), vehicleTime = 100))
        drainAll()
        assertEquals(setOf(v1.key, v2.key), view.activeKeysSnapshot)

        // Answer 2 omits v2 and moves v1 east; do NOT drain off-main queue yet.
        nowMs = 25_000L
        val v1Moved = pointVehicle("v1", eastM = 80.0, northM = 0.0)
        val answer2List = listOf(v1Moved)
        view.bind(frameFor(vehicles = answer2List, vehicleTime = 115))

        // While Answer 2 is still in flight, user taps a POI and selects a trip (newAnswer = false rebinds).
        val tappedPoi =
            Place.newBuilder()
                .setId("poi:cafe")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setName("Café Federal")
                .setPos(atMetres(25.0, 15.0))
                .build()
        val routeTrip =
            Trip.newBuilder()
                .setTripId("v1")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .addCalls(
                    StopCall.newBuilder().setSeq(1).setDep(100).setQuay(Quay.newBuilder().setPos(atMetres(80.0, 0.0))),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_AT)
                        .setSeq(1)
                        .setPoint(atMetres(80.0, 0.0)),
                )
                .build()
        view.bind(
            frameFor(
                vehicles = answer2List,
                vehicleTime = 115,
                trip = routeTrip,
                places = listOf(tappedPoi),
                selectedPlace = tappedPoi,
                searchPins = true,
            ),
        )
        drainAll()

        // Answer 2 was accepted and v2 survived with missed = 1 (not lost and not double-incremented).
        assertEquals(setOf(v1.key, v2.key), view.activeKeysSnapshot)
        view.stepFleetForTest(
            originLat,
            originLon,
            zoom = 15.5,
            pxPerMetre = 1.5f,
            projectBulk = planarProjector(1.5f),
        )
        assertTrue(view.activeDrawing.placesInFocus)

        // Answer 3 still omits v2 -> missed = 2 (still within FLEET_MISS_GRACE = 2).
        nowMs = 40_000L
        view.bind(frameFor(vehicles = listOf(v1Moved.toBuilder().build()), vehicleTime = 130))
        drainAll()
        assertEquals(setOf(v1.key, v2.key), view.activeKeysSnapshot)

        // Answer 4 still omits v2 -> missed = 3 > FLEET_MISS_GRACE -> dropped cleanly.
        nowMs = 55_000L
        view.bind(frameFor(vehicles = listOf(v1Moved.toBuilder().build()), vehicleTime = 145))
        drainAll()
        assertEquals(setOf(v1.key), view.activeKeysSnapshot)
    }

    @Test
    fun disableAndReleaseDiscardInFlightBuildsAndClearCaches() {
        val view = createMarkers()
        val feed = (1..350).map { i -> pointVehicle("v-$i", eastM = i.toDouble(), northM = 0.0) }

        // Start an off-main build, then immediately disable the fleet (hiking mode) before worker finishes.
        view.bind(frameFor(vehicles = feed, vehicleTime = 200))
        assertEquals(1, workQueue.tasks.size)

        view.bind(frameFor(vehicles = emptyList(), vehicleTime = null, hiking = true))
        assertEquals(0, view.activeDrawing.vehicleCount)
        assertTrue(view.activeKeysSnapshot.isEmpty())
        assertEquals(0, view.cachedMotionCount)

        // Let the cancelled worker block finish; stale result must never commit over disabled state.
        drainAll()
        assertEquals(0, view.activeDrawing.vehicleCount)
        assertTrue(view.activeKeysSnapshot.isEmpty())
        assertEquals(0, view.cachedMotionCount)

        // Re-enable and commit, then queue another build and release() before worker finishes.
        view.bind(frameFor(vehicles = feed, vehicleTime = 210, hiking = false))
        drainAll()
        assertEquals(FLEET_MAX_VEHICLES, view.activeDrawing.vehicleCount)
        assertTrue(view.cachedMotionCount >= FLEET_MAX_VEHICLES)

        val refreshed = feed.map { it.toBuilder().setHeading(85f).build() }
        view.bind(frameFor(vehicles = refreshed, vehicleTime = 220))
        assertEquals(1, workQueue.tasks.size)
        view.release()
        assertEquals(0, view.activeDrawing.vehicleCount)
        assertEquals(0, view.cachedMotionCount)

        drainAll()
        assertEquals(0, view.activeDrawing.vehicleCount)
        assertEquals(0, view.cachedMotionCount)

        // Further binds after release() remain no-ops.
        view.bind(frameFor(vehicles = refreshed, vehicleTime = 230))
        drainAll()
        assertEquals(0, view.activeDrawing.vehicleCount)
    }

    @Test
    fun reducedMotionUsesOneSecondCadenceSkipsThreeSecondGlideAndStopsQueueShuffleOnPan() {
        val view = createMarkers()
        val pxPerM = 2.0f
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val track = hopWay(start, end)

        val moving1 =
            Vehicle.newBuilder()
                .setTripId("glide-rm")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setWay(track)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()

        val stop = atMetres(0.0, 60.0)
        val prevStop = atMetres(-200.0, 60.0)
        val nextStop = atMetres(200.0, 60.0)
        fun queuedTram(id: String, dep: Int): Vehicle =
            Vehicle.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .setFrom(stop)
                .setTo(stop)
                .setPoint(stop)
                .setDep(dep)
                .setNextSeq(4)
                .setBehind(hopWay(prevStop, stop))
                .setOnward(
                    Onward.newBuilder()
                        .setNextSeq(5)
                        .setTo(nextStop)
                        .setDep(dep)
                        .setArr(dep + 60)
                        .setWay(hopWay(stop, nextStop)),
                )
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()

        val qFront = queuedTram("q-front", 110)
        val qRear = queuedTram("q-rear", 160)
        val selectedTrip =
            Trip.newBuilder()
                .setTripId("glide-rm")
                .setServiceDate("2026-12-17")
                .setLine(tram9Line)
                .addCalls(StopCall.newBuilder().setSeq(1).setDep(0).setQuay(Quay.newBuilder().setPos(start)))
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(2)
                        .setPoint(start),
                )
                .build()

        // Normal motion steps the source every 1.5 px on screen: 4 m/s × 2 px/m = 8 px/s → 1500 / 8 ≈ 188 ms.
        nowMs = 10_000L
        engineNowS = 20.0
        view.bind(
            frameFor(
                vehicles = listOf(moving1, qFront, qRear),
                vehicleTime = 20,
                trip = selectedTrip,
                reducedMotion = false,
            ),
        )
        drainAll()
        val normalDelay =
            view.stepFleetForTest(
                originLat,
                originLon,
                zoom = 16.2,
                pxPerMetre = pxPerM,
                projectBulk = planarProjector(pxPerM),
            )
        assertEquals(188L, normalDelay)

        // Enable reduced motion and send an answer jumping moving1 from frac 0.20 (-120 m) to frac 0.65 (+60 m).
        var tappedId: String? = null
        val moving2 = moving1.toBuilder().setFrac(0.65f).build()
        nowMs = 10_080L
        engineNowS = 20.0
        view.bind(
            frameFor(
                vehicles = listOf(moving2, qFront, qRear),
                vehicleTime = 20,
                trip = selectedTrip,
                reducedMotion = true,
                onVehicle = { tappedId = it.tripId },
            ),
        )
        drainAll()

        val reducedDelay =
            view.stepFleetForTest(
                originLat,
                originLon,
                zoom = 16.2,
                pxPerMetre = pxPerM,
                projectBulk = planarProjector(pxPerM),
            )
        assertEquals("reduced motion must use 1000 ms low-rate cadence", 1000L, reducedDelay)

        // Honest updated location (+60 m east) is shown immediately without easing over 3 seconds.
        assertTrue(view.select(PointF(320f + 60f * pxPerM, 320f), exact = true))
        assertEquals("glide-rm", tappedId)
        val follow0 = checkNotNull(view.followPoint(moving2.key, ahead = 0.52))
        assertEquals(60.0, (follow0.lon - originLon) * kx, 0.5)

        // Lead queued tram departs at t = 112 s; step once at 1s tick, then pan 8 steps within <1000 ms.
        nowMs = 102_100L
        engineNowS = 112.0
        view.stepFleetForTest(
            originLat,
            originLon,
            zoom = 16.2,
            pxPerMetre = pxPerM,
            projectBulk = planarProjector(pxPerM),
        )
        val rearY = 320f - 60f * pxPerM
        // Find q-rear's geographic east offset at the start of the pan.
        val rearTramLen = VehicleBodies.forLine(tram9Line).length
        val expectedRearEastM = -(rearTramLen + 2.0 - (2.0 / 60.0) * 200.0).coerceAtLeast(0.0)

        for (step in 1..8) {
            nowMs += 20L
            engineNowS += 0.02
            val panCenter = atMetres(step * 15.0, 0.0)
            val delay =
                view.stepFleetForTest(
                    panCenter.lat,
                    panCenter.lon,
                    zoom = 16.2,
                    pxPerMetre = pxPerM,
                    projectBulk = planarProjector(pxPerM, panCenter.lat, panCenter.lon),
                )
            assertEquals(1000L, delay)
            val rearScreenX = 320f + (expectedRearEastM - step * 15.0).toFloat() * pxPerM
            tappedId = null
            assertTrue(
                "queued rear tram must not shuffle while panning (step $step)",
                view.select(PointF(rearScreenX, rearY), exact = true),
            )
            assertEquals("q-rear", tappedId)
        }
    }

    @Test
    fun mapMarkersDoesNotDrawWhenIdleAndStopsTickingWhenPausedOrEmpty() {
        val view = createMarkers()
        assertTrue("MapMarkers must set WILL_NOT_DRAW outside an active pin drag", view.willNotDraw())
        view.bind(frameFor(vehicles = emptyList(), vehicleTime = null))
        drainAll()
        assertEquals(-1L, view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f))
        view.running = false
        val v = pointVehicle("v1", eastM = 0.0, northM = 0.0)
        view.bind(frameFor(vehicles = listOf(v), vehicleTime = 100))
        drainAll()
        assertEquals(-1L, view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f))
        view.release()
    }
}
