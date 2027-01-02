package app.omniroute.santiago.map

import android.content.Context
import android.os.Looper
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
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
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** When vehicles are looked at again, and when the map hears of it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleStepTimingTest {
    @get:Rule val rules = SharedRules.use()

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

    private val tram9: Line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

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

    private fun frameFor(vehicles: List<Vehicle>, vehicleTime: Int): MapFrame =
        MapFrame(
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
            explorer = null,
            overlay = null,
        )

    private val handed = ArrayList<String>()

    private fun createMarkers(): MapMarkers =
        MapMarkers(
                context = context,
                scope = scope,
                work = work,
                clockMs = { nowMs },
                engineClockS = { engineNowS },
                platforms = { null },
                update = { channel, json -> if (channel == "vehicles") handed.add(json) },
            )
            .apply {
                layout(0, 0, 640, 640)
                running = true
            }

    @Test
    fun standingVisibleFleetUsesSlowStepsAndOffScreenWaitsUntilOneCanComeIntoView() {
        val stop = atMetres(0.0, 0.0)
        val nextStop = atMetres(200.0, 0.0)
        val standing =
            Vehicle.newBuilder()
                .setTripId("wait-1")
                .setServiceDate("2026-12-22")
                .setLine(tram9)
                .setFrom(stop)
                .setTo(stop)
                .setPoint(stop)
                .setDep(115)
                .setArr(115)
                .setNextSeq(2)
                .setOnward(
                    Onward.newBuilder()
                        .setNextSeq(3)
                        .setTo(nextStop)
                        .setDep(115)
                        .setArr(175)
                        .setWay(HopWay.newBuilder().setPath(encodeHopPath(stop, nextStop))),
                )
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
                .build()
        val fleet = Fleet().told(listOf(standing), 100, nowMs)

        // Visible standing vehicle waits for its onward departure in 15 s (not 33 ms).
        val visBox =
            BBox.newBuilder().setSouthWest(atMetres(-300.0, -300.0)).setNorthEast(atMetres(300.0, 300.0)).build()
        fun step(view: BBox) = fleet.step(FleetView(view, 16.0, nowMs, engineNowS, 2f))
        assertEquals(15_000L, step(visBox))

        // All of them off-screen: nothing to do until the tram has left and can have come so far.
        val awayBox =
            BBox.newBuilder().setSouthWest(atMetres(5_000.0, 5_000.0)).setNorthEast(atMetres(5_600.0, 5_600.0)).build()
        assertEquals(200_000.0, step(awayBox).toDouble(), 20_000.0)

        // Standing with no onward departure and already dimmed/past dim window stops once expired.
        val idleOnly =
            Vehicle.newBuilder()
                .setTripId("idle-1")
                .setServiceDate("2026-12-22")
                .setLine(tram9)
                .setFrom(stop)
                .setTo(stop)
                .setPoint(stop)
                .setLive(LiveState.LIVE_STATE_STALE)
                .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_STALE))
                .build()
        val idle = Fleet().told(listOf(idleOnly), 100, nowMs)
        val late = FleetView(visBox, 16.0, nowMs + VEHICLE_EXPIRE_MS - 1_000L, engineNowS + 119.0, 2f)
        assertEquals(1_000L, idle.step(late))
    }

    @Test
    fun anUnchangedFleetIsNotHandedToTheMapAgain() {
        val stands =
            Vehicle.newBuilder()
                .setTripId("stands")
                .setServiceDate("2026-12-22")
                .setLine(tram9)
                .setPoint(atMetres(0.0, 0.0))
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val view = createMarkers()
        view.bind(frameFor(listOf(stands), vehicleTime = 1_000))
        work.drain()
        view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f)
        assertTrue(handed.isNotEmpty())
        val before = handed.size
        nowMs += 1_000L
        view.stepFleetForTest(originLat, originLon, zoom = 16.0, pxPerMetre = 2f)
        assertEquals(before, handed.size)
        view.release()
        assertEquals("{}", handed.last())
    }

    /**
     * On a straight line eastwards through the origin, [centreM] metres from it at engine time 1000, [speed] m/s fast.
     */
    private fun running(id: String, line: Line, centreM: Double, speed: Double, northM: Double = 0.0): Vehicle {
        val from = atMetres(centreM - 100 * speed, northM)
        val to = atMetres(centreM + 100 * speed, northM)
        return Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-22")
            .setLine(line)
            .setFrom(from)
            .setTo(to)
            .setDep(900)
            .setArr(1_100)
            .setNextSeq(2)
            .setFrac(0.5f)
            .setWay(HopWay.newBuilder().setPath(encodeHopPath(from, to)))
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
            .build()
    }

    private fun box(halfM: Double): BBox =
        BBox.newBuilder().setSouthWest(atMetres(-halfM, -halfM)).setNorthEast(atMetres(halfM, halfM)).build()

    /** How long the next step may wait, at 4 pixels a metre. */
    private fun waitOf(vehicles: List<Vehicle>, view: BBox, edgeMarginM: Double, open: BBox? = view): Long =
        Fleet()
            // (as told, not at the times a train most likely runs at)
            .told(vehicles, 1_000, nowMs, journey = vehicles.map { it.key.id }.toSet())
            .step(FleetView(view, 17.5, nowMs, 1_000.0, 4f, edgeMarginM = edgeMarginM, open = open))

    @Test
    fun aTramOutsideTheScreenSetsNoPaceWhileTheCameraRests() {
        val tram = running("out", tram9, centreM = -230.0, speed = 8.0)
        // The camera moves: whatever it may bring into view is kept in motion.
        assertTrue(waitOf(listOf(tram), box(100.0), edgeMarginM = -1.0) < 100L)
        // It rests: about 90 m to go for the tram's front, 12 m/s at most.
        assertEquals(1_000L, waitOf(listOf(tram), box(100.0), edgeMarginM = 24.0))
        // Near the edge it is looked at again before it can get there.
        val near = running("near", tram9, centreM = -150.0, speed = 8.0)
        val wait = waitOf(listOf(near), box(100.0), edgeMarginM = 24.0)
        assertTrue("$wait", wait in 100L until 1_000L)
        // Its badge reaches the screen: full pace.
        val inside = running("in", tram9, centreM = -110.0, speed = 8.0)
        assertTrue(waitOf(listOf(inside), box(100.0), edgeMarginM = 24.0) < 100L)
    }

    @Test
    fun aFastTrainOutsideTheScreenDoesNotHurryASlowTramOnIt() {
        val s3 = Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("3").setOperator("VBZ").build()
        val slow = running("slow", tram9, centreM = 0.0, speed = 2.0)
        val fast = running("fast", s3, centreM = 0.0, speed = 25.0, northM = 240.0)
        val moving = waitOf(listOf(slow, fast), box(100.0), edgeMarginM = -1.0)
        assertTrue(waitOf(listOf(slow, fast), box(100.0), edgeMarginM = 24.0) > 3 * moving)
    }

    @Test
    fun aLongTrainCountsAsLongAsItsLastCoachIsOnTheScreen() {
        val ic = Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC61").setOperator("SBB").build()
        val train = running("ic", ic, centreM = 150.0, speed = 20.0)
        val half = VehicleMotion(train, 1_000, receivedAt = nowMs).body.length / 2
        assertTrue("a train of ${2 * half} m", half > 60)
        assertTrue(waitOf(listOf(train), box(100.0), edgeMarginM = 0.0) < 100L)
        val gone = running("ic", ic, centreM = 110.0 + half, speed = 20.0)
        assertTrue(waitOf(listOf(gone), box(100.0), edgeMarginM = 0.0) >= 100L)
    }

    @Test
    fun whatMovesUnderASheetIsLookedAtTwiceASecond() {
        val open = BBox.newBuilder().setSouthWest(atMetres(-100.0, 20.0)).setNorthEast(atMetres(100.0, 100.0)).build()
        val under = running("under", tram9, centreM = 0.0, speed = 8.0, northM = -60.0)
        assertTrue(waitOf(listOf(under), box(100.0), edgeMarginM = 24.0) < 100L)
        assertEquals(HIDDEN_STEP_MS, waitOf(listOf(under), box(100.0), edgeMarginM = 24.0, open = open))
        // One above the sheet as well: its pace.
        val above = running("above", tram9, centreM = 0.0, speed = 8.0, northM = 60.0)
        assertTrue(waitOf(listOf(under, above), box(100.0), edgeMarginM = 24.0, open = open) < 100L)
        // The camera moves: no difference.
        assertTrue(waitOf(listOf(under), box(100.0), edgeMarginM = -1.0, open = open) < 100L)
    }

    @Test
    fun whatMovedUnseenTakesItsPlaceAsSoonAsTheCameraMoves() {
        val view = createMarkers()
        val zoom = 17.5
        val pxPerM = 4f
        nowMs = 10_000L
        engineNowS = 1_000.0
        view.viewportCenterOverride = originLat to originLon
        view.bind(frameFor(listOf(running("out", tram9, centreM = -230.0, speed = 8.0)), vehicleTime = 1_000))
        work.drain()
        view.stepFleetForTest(originLat, originLon, zoom = zoom, pxPerMetre = pxPerM, visibleBounds = box(100.0))
        fun east() = VehiclePicture(view.currentVehicleScene).east("out", originLat, originLon)
        val before = east()

        view.cameraRests = true
        nowMs += 1_000L
        engineNowS += 1.0
        val delay =
            view.stepFleetForTest(originLat, originLon, zoom = zoom, pxPerMetre = pxPerM, visibleBounds = box(100.0))
        assertTrue("delay $delay", delay >= 500L)

        view.onCameraMove(MapNow(DoubleArray(MapNow.NUMBERS), 1.0, box(100.0)))
        assertFalse(view.cameraRests)
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(
            "moved ${east() - before}",
            east() - before > 4.0,
        )
        view.release()
    }
}
