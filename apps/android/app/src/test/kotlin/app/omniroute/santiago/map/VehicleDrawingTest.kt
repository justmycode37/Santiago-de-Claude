package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Vehicle
import kotlin.math.cos
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleDrawingTest {
    @get:Rule val rules = SharedRules.use()

    private val originLat = 46.9488
    private val originLon = 7.4391
    private val kx = 111_195.0 * cos(Math.toRadians(originLat))
    private val ky = 111_195.0

    private fun atMetres(eastM: Double, northM: Double) = coord(originLat + northM / ky, originLon + eastM / kx)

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
        val builder =
            Vehicle.newBuilder()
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

    private fun VehicleDrawing.at(
        nowMs: Long = 2_000L,
        engineNowS: Double = 100.0,
        zoom: Double = 16.0,
        tunnels: TunnelNetwork? = null,
        reducedMotion: Boolean = false,
    ): VehiclePicture {
        step(null, zoom, tunnels, nowMs, engineNowS, reducedMotion)
        return VehiclePicture(this)
    }

    private fun VehiclePicture.east(tripId: String) = east(tripId, originLat, originLon)

    @Test
    fun theMapIsToldEveryVehicleOfAHubAtAnyZoom() {
        val vehicles =
            listOf(
                vehicle("train", Mode.MODE_RAIL, "IC61", "IC", "SBB", eastM = 0.0, northM = 14.0),
                vehicle("tram", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", eastM = 6.0, headsign = "Wabern"),
                vehicle("bus", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = -8.0, northM = -14.0, extra = true),
                vehicle("boat", Mode.MODE_BOAT, "1", "BAT", "BLS", eastM = 90.0, northM = -40.0),
            )
        val drawing = VehicleDrawing(vehicles.map { VehicleMotion(it, null) }, received = 1_000L)
        // Too far away for bodies, but each vehicle stands where it is.
        val far = drawing.at(zoom = 14.0)
        assertEquals(4, far.rows.size)
        assertTrue(far.rows.all { it.isNull("cars") })
        assertEquals(90.0, far.east("boat"), 0.5)

        val near = drawing.at(zoom = 17.0)
        assertTrue(near.rows.all { it.getJSONArray("cars").length() > 0 })
        val tram = near.of("tram")
        assertEquals("9", tram.getString("label"))
        assertEquals("Wabern", tram.getString("headsign"))
        assertEquals(Mode.MODE_TRAM.number, tram.getInt("mode"))
        assertEquals(4, tram.getJSONArray("colors").length())
        assertEquals(listOf(false, true), listOf("tram", "bus").map { near.of(it).getBoolean("extra") })
        assertFalse("stationary vehicles must not trigger animation ticks", drawing.animating)
        assertEquals("tram", drawing.vehicle(tram.getString("id"))?.tripId)
    }

    @Test
    fun whatIsNotLiveIsToldApart() {
        val live = vehicle("live", Mode.MODE_BUS, "10")
        val planned = vehicle("planned", Mode.MODE_BUS, "10", eastM = 80.0, liveState = LiveState.LIVE_STATE_TIMETABLE)
        val drawing = VehicleDrawing(listOf(live, planned).map { VehicleMotion(it, null) }, received = 1_000L)
        val fresh = drawing.at()
        assertTrue(fresh.of("live").getBoolean("live"))
        assertFalse(fresh.of("planned").getBoolean("live"))
        assertFalse(fresh.of("live").getBoolean("stale"))
        assertTrue(drawing.at(nowMs = 1_000L + VEHICLE_DIM_MS).of("live").getBoolean("stale"))
        assertTrue(drawing.at(nowMs = 1_000L + VEHICLE_EXPIRE_MS).rows.isEmpty())
    }

    @Test
    fun coachesInATunnelAreMarkedOneByOne() {
        val box = BBox.newBuilder().setSouthWest(atMetres(-200.0, -200.0)).setNorthEast(atMetres(200.0, 200.0)).build()
        val points = listOf(atMetres(-150.0, 0.0), atMetres(150.0, 0.0))
        val tunnels = TunnelNetwork(box, 17.0, listOf(TransportLine("rail", tunnel = true, points = points)))
        val train = vehicle("u1", Mode.MODE_RAIL, "S1", "S", "BLS")
        val drawing = VehicleDrawing(listOf(VehicleMotion(train, null)), received = 1_000L)
        assertFalse(drawing.at(zoom = 17.0).tunnels("u1").any { it })
        val under = drawing.at(zoom = 17.0, tunnels = tunnels)
        assertTrue(under.tunnels("u1").all { it })
        assertEquals(under.cars("u1"), under.tunnels("u1").size)
    }

    @Test
    fun placesAndASelectedVehicleSetTheOthersAside() {
        val focused = vehicle("focus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = -60.0, heading = null)
        val aside = vehicle("aside", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = 60.0)
        val plain = VehicleDrawing(listOf(VehicleMotion(aside, null)), received = 1_000L)
        assertFalse(plain.at().json.getBoolean("aside"))
        plain.placesInFocus = true
        assertTrue(plain.at().json.getBoolean("aside"))
        assertEquals(1, plain.at().rows.size)
        plain.placesInFocus = false
        assertFalse(plain.at().json.getBoolean("aside"))

        val drawing =
            VehicleDrawing(
                listOf(VehicleMotion(focused, null, selected = true), VehicleMotion(aside, null)),
                received = 1_000L,
            )
        val picture = drawing.at()
        assertTrue(picture.json.getBoolean("aside"))
        assertEquals(picture.of("focus").getString("id"), picture.json.getString("focus"))
        assertTrue("it has no direction, so no body either", picture.of("focus").isNull("cars"))
    }

    @Test
    fun aTramAndAnArticulatedBusHaveTheirCars() {
        val tram = vehicle("tram9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", northM = -20.0)
        val bus = vehicle("bus10", Mode.MODE_BUS, "10", "B", "BERNMOBIL", northM = 45.0)
        val drawing = VehicleDrawing(listOf(VehicleMotion(tram, null), VehicleMotion(bus, null)), received = 1_000L)
        val picture = drawing.at(zoom = 16.2)
        assertEquals(7, picture.cars("tram9"))
        assertEquals(2, picture.cars("bus10"))
    }

    @Test
    fun snapshotSwapCarriesGlidedPositionAndFollowPointWithoutJumping() {
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()

        val v1 =
            Vehicle.newBuilder()
                .setTripId("glide-9")
                .setServiceDate("2026-12-17")
                .setLine(line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val d1 =
            VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        // 20% along [-200..+200] is -120 m east of centre.
        assertEquals(-120.0, d1.at(1_000L, 20.0).east("glide-9"), 1.0)

        // Swap to a new VehicleDrawing whose raw answer jumps 180 m ahead to frac = 0.65 (+60 m east).
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 =
            VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        assertTrue("vehicle stays near its carried position on swap", d2.at(1_033L, 20.033).east("glide-9") < -110.0)
        assertTrue(d2.animating)

        val followNow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.0, nowMs = 1_033L, engineNowS = 20.033))
        val followEastM = (followNow.lonE7 / 1e7 - originLon) * kx
        assertTrue(
            "follow camera also tracks glided position instead of jumping (got $followEastM m)",
            followEastM < -110.0,
        )
    }

    @Test
    fun twoSameDirectionTramsAtSamePlatformQueueInsteadOfDoubling() {
        val platform = atMetres(0.0, 0.0)
        val onwardStop = atMetres(200.0, 0.0)
        val line9 =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val line6 =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("6").setCategory("T").setOperator("BERNMOBIL").build()

        val first =
            Vehicle.newBuilder()
                .setTripId("front-tram")
                .setServiceDate("2026-12-17")
                .setLine(line9)
                .setFrom(platform)
                .setTo(platform)
                .setPoint(platform)
                .setDep(200)
                .setNextSeq(4)
                .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(200).setArr(260))
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val second =
            Vehicle.newBuilder()
                .setTripId("queued-tram")
                .setServiceDate("2026-12-17")
                .setLine(line6)
                .setFrom(platform)
                .setTo(platform)
                .setPoint(platform)
                .setDep(230)
                .setNextSeq(4)
                .setOnward(Onward.newBuilder().setNextSeq(5).setTo(onwardStop).setDep(230).setArr(290))
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()

        val drawing =
            VehicleDrawing(
                listOf(VehicleMotion(first, engineTime = 150), VehicleMotion(second, engineTime = 150)),
                received = 1_000L,
            )
        // The first to depart stands at the platform, the other about 44 m behind it.
        val picture = drawing.at(1_000L, 150.0, zoom = 16.5)
        assertEquals(0.0, picture.east("front-tram"), 1.0)
        assertEquals(-44.0, picture.east("queued-tram"), 4.0)
    }

    @Test
    fun reducedMotionShowsHonestUpdatesImmediatelyWithoutGlideAndPreservesRouteFollowAtOneHertz() {
        val start = atMetres(-200.0, 0.0)
        val end = atMetres(200.0, 0.0)
        val line =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").setCategory("T").setOperator("BERNMOBIL").build()
        val sharedLayout = FleetLayout()

        val v1 =
            Vehicle.newBuilder()
                .setTripId("honest-9")
                .setServiceDate("2026-12-17")
                .setLine(line)
                .setFrom(start)
                .setTo(end)
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .build()
        val d1 =
            VehicleDrawing(listOf(VehicleMotion(v1, engineTime = 20, selected = true, receivedAt = 1_000L)), 1_000L)
        d1.attachLayout(sharedLayout)
        d1.at(1_000L, 20.0, reducedMotion = true)
        assertFalse("reduced motion must not request 30 fps animation", d1.animating)

        // New answer jumps to frac = 0.65 (+60 m east): reduced motion places directly at +60 m on swap without 3 s
        // glide.
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        val d2 =
            VehicleDrawing(listOf(VehicleMotion(v2, engineTime = 20, selected = true, receivedAt = 1_033L)), 1_033L)
        d2.attachLayout(sharedLayout)
        val updated = d2.at(1_033L, 20.0, reducedMotion = true)
        assertFalse(d2.animating)
        assertEquals(60.0, updated.east("honest-9"), 0.5)

        // Mid-second tick (+400 ms) keeps geographic coordinate fixed; +1000 ms low-rate tick advances 4 m/s * 1 s = +4
        // m east.
        d2.at(1_433L, 20.4, reducedMotion = true)
        val midFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 1_433L, engineNowS = 20.4))
        assertEquals(60.0, (midFollow.lonE7 / 1e7 - originLon) * kx, 0.5)

        d2.at(2_033L, 21.0, reducedMotion = true)
        val steppedFollow = checkNotNull(d2.followPointAt(v2.key, ahead = 0.52, nowMs = 2_033L, engineNowS = 21.0))
        assertEquals(64.0, (steppedFollow.lonE7 / 1e7 - originLon) * kx, 0.5)
    }

    @Test
    fun vehicleUpdateDelayBoundsRateByScreenSpeedAndStopsWhenIdleOrPaused() {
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
