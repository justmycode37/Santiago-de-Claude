package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import java.io.File
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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
class FleetTest {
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

    private fun Fleet.at(
        nowMs: Long = 2_000L,
        engineNowS: Double = 100.0,
        zoom: Double = 16.0,
        reducedMotion: Boolean = false,
    ): VehiclePicture {
        wait = step(FleetView(null, zoom, nowMs, engineNowS, 2f, reducedMotion))
        return VehiclePicture(this)
    }

    /** What the last step said of the next one (ms). */
    private var wait = 0L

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
        val drawing = Fleet().told(vehicles)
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
        assertTrue("stationary vehicles must not trigger animation ticks: $wait", wait >= 1_000L)
        assertEquals("tram", drawing.members[tram.getString("id")]?.vehicle?.tripId)
    }

    @Test
    fun trainsRunAtTheirLikelyTimesAndThoseOfTheJourneyAsTold() {
        fun train(id: String, northM: Double) =
            vehicle(id, Mode.MODE_RAIL, "IC61", "IC", "SBB", heading = null)
                .toBuilder()
                .clearPoint()
                .setFrom(atMetres(0.0, northM))
                .setTo(atMetres(6_000.0, northM))
                .setNextSeq(1)
                .setDep(100)
                .setArr(400)
                .build()
        val trains = listOf(train("mine", 0.0), train("other", 500.0))
        val shown = Fleet().told(trains, 100, journey = setOf("mine|2026-12-17")).at(engineNowS = 110.0)
        assertTrue("on its way as told", shown.east("mine") > 100.0)
        assertEquals("long-distance trains leave later than told", 0.0, shown.east("other"), 1.0)
    }

    @Test
    fun whatIsNotLiveIsToldApart() {
        val live = vehicle("live", Mode.MODE_BUS, "10")
        val planned = vehicle("planned", Mode.MODE_BUS, "10", eastM = 80.0, liveState = LiveState.LIVE_STATE_TIMETABLE)
        val drawing = Fleet().told(listOf(live, planned))
        val fresh = drawing.at()
        assertTrue(fresh.of("live").getBoolean("live"))
        assertFalse(fresh.of("planned").getBoolean("live"))
        assertFalse(fresh.of("live").getBoolean("stale"))
        assertTrue(drawing.at(nowMs = 1_000L + VEHICLE_DIM_MS).of("live").getBoolean("stale"))
        assertEquals(1_000L + VEHICLE_EXPIRE_MS, drawing.expiresAt)
        assertTrue(drawing.at(nowMs = 1_000L + VEHICLE_EXPIRE_MS).rows.isEmpty())
        assertTrue(drawing.members.isEmpty())
    }

    @Test
    fun placesAndASelectedVehicleSetTheOthersAside() {
        val focused = vehicle("focus", Mode.MODE_BUS, "10", "B", "BERNMOBIL", eastM = -60.0, heading = null)
        val aside = vehicle("aside", Mode.MODE_BUS, "12", "B", "BERNMOBIL", eastM = 60.0)
        val plain = Fleet().told(listOf(aside))
        assertFalse(plain.at().json.getBoolean("aside"))
        plain.placesInFocus = true
        assertTrue(plain.at().json.getBoolean("aside"))
        assertEquals(1, plain.at().rows.size)
        plain.placesInFocus = false
        assertFalse(plain.at().json.getBoolean("aside"))

        val drawing = Fleet().told(listOf(focused, aside), selected = "focus")
        val picture = drawing.at()
        assertTrue(picture.json.getBoolean("aside"))
        assertEquals(picture.of("focus").getString("id"), picture.json.getString("focus"))
        assertTrue("it has no direction, so no body either", picture.of("focus").isNull("cars"))
    }

    /** A tram that is told 180 m further on by the second answer: drawn just after it. */
    private fun movedOn(reducedMotion: Boolean): Pair<Fleet, Vehicle> {
        val first =
            vehicle("tram", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", heading = null)
                .toBuilder()
                .clearPoint()
                .setFrom(atMetres(-200.0, 0.0))
                .setTo(atMetres(200.0, 0.0))
                .setDep(0)
                .setArr(100)
                .setNextSeq(2)
                .setFrac(0.20f)
                .build()
        val fleet = Fleet().told(listOf(first), 20, 1_000L, selected = "tram")
        assertEquals(-120.0, fleet.at(1_000L, 20.0, reducedMotion = reducedMotion).east("tram"), 1.0)
        val second = first.toBuilder().setFrac(0.65f).build()
        fleet.told(listOf(second), 20, 1_033L, selected = "tram")
        return fleet to second
    }

    @Test
    fun theCameraFollowsAVehicleWhereItIsDrawn() {
        val (fleet, tram) = movedOn(reducedMotion = false)
        assertTrue("it glides there", fleet.at(1_033L, 20.033).east("tram") < -110.0)
        assertTrue("$wait", wait in 1L..200L)
        val now = checkNotNull(fleet.followPoint(tram.key, 0.0, 1_033L, false))
        assertTrue("and so does the camera", (now.lonE7 / 1e7 - originLon) * kx < -110.0)
        val later = checkNotNull(fleet.followPoint(tram.key, 0.5, 1_033L, false))
        assertTrue("which looks ahead", later.lonE7 > now.lonE7)
        assertNull(fleet.followPoint(tram.key.copy(tripId = "other"), 0.0, 1_033L, false))
    }

    @Test
    fun withReducedMotionItIsPlacedOnceASecond() {
        val (fleet, tram) = movedOn(reducedMotion = true)
        assertEquals(60.0, fleet.at(1_033L, 20.0, reducedMotion = true).east("tram"), 0.5)
        assertEquals("no animation ticks", 1_000L, wait)
        fun followed(nowMs: Long, engineNowS: Double): Double {
            fleet.at(nowMs, engineNowS, reducedMotion = true)
            return (checkNotNull(fleet.followPoint(tram.key, 0.52, nowMs, true)).lonE7 / 1e7 - originLon) * kx
        }
        assertEquals(60.0, followed(1_433L, 20.4), 0.5)
        assertEquals(64.0, followed(2_033L, 21.0), 0.5)
    }

    @Test
    fun theTripThatIsLookedAtStandsInForAVehicleTheFeedDoesNotHave() {
        val position = Position.newBuilder().setT(100).setState(PositionState.POSITION_STATE_AT).setSeq(1)
        val trip =
            Trip.newBuilder()
                .setTripId("trip")
                .setServiceDate("2026-12-17")
                .setLine(Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9"))
                .setPosition(position.setPoint(atMetres(80.0, 0.0)))
                .build()
        val fleet = Fleet().told(listOf(vehicle("a", Mode.MODE_BUS, "10")), 100, 1_000L, trip = trip)
        val picture = fleet.at(1_000L, 100.0)
        assertEquals(setOf("a", "trip"), fleet.keys.map { it.tripId }.toSet())
        assertEquals("trip|2026-12-17", picture.json.getString("focus"))
        assertFalse("it is not seen live", picture.of("trip").getBoolean("live"))
        // It is as old as its place, however late it was opened.
        fleet.at(2_000L, 220.0)
        assertEquals(setOf("a"), fleet.keys.map { it.tripId }.toSet())
        // The feed has it by now: that is the one. (It misses the bus, which stays for one answer more.)
        fleet.told(listOf(vehicle("trip", Mode.MODE_TRAM, "9")), 221, 3_000L, trip = trip)
        assertTrue(fleet.at(3_000L, 221.0).of("trip").getBoolean("live"))
        assertEquals(listOf("a", "trip"), fleet.members.values.map { it.vehicle.tripId }.sorted())
    }

    @Test
    fun unnamedVehiclesAreOthersInEveryAnswer() {
        val some = listOf(0.0, 50.0).map { vehicle("", Mode.MODE_BUS, "10", eastM = it) }
        val fleet = Fleet().told(some, 100, 1_000L)
        assertEquals(2, fleet.at(1_000L).rows.size)
        fleet.told(some.take(1), 115, 16_000L)
        assertEquals(1, fleet.at(16_000L).rows.size)
    }

    @Test
    fun whatIsKnownOfALineIsDrawnAsTheOperatorsOwnVehicle() {
        val root =
            generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "data/vehicles3d").isDirectory }
        val polybahn = vehicle("p", Mode.MODE_FUNICULAR, "24", category = "FUN", operator = "Poly-Bahn Zürich")
        fun look(): JSONObject? {
            val make = Fleet().told(listOf(polybahn), 100).at(1_000L, 100.0).of("p").getJSONObject("make")
            return make.optJSONArray("looks")?.optJSONObject(0)
        }
        // (another test's map may have looked for them already)
        VehicleBodies.forgetForTests()
        assertNull(look())
        try {
            VehicleBodies.learn { File(root, "data/vehicles3d/" + it.removePrefix("vehicles/")).inputStream() }
            val file = look()!!.getString("model").substringBefore('/')
            assertTrue(file, File(root, "apps/ios/Santiago/Resources/Vehicles/$file.svm").isFile)
            val picture = Fleet().told(listOf(polybahn), 100).at(1_000L, 100.0)
            assertEquals("asset:/vehicles/", picture.json.getString("art"))
        } finally {
            VehicleBodies.forgetForTests()
        }
    }
}
