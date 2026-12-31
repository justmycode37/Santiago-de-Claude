package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.OwnShown
import java.io.File
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.cos
import org.json.JSONArray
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
        val trains = listOf(train("mine", 0.0), train("other", 500.0), train("third", 1_000.0))
        val fleet = Fleet().told(trains, 100, journey = setOf("mine|2026-12-17"))
        val shown = fleet.at(engineNowS = 110.0)
        assertTrue("on its way as told", shown.east("mine") > 100.0)
        assertEquals("long-distance trains leave later than told", 0.0, shown.east("other"), 1.0)
        // The other one is taken into the journey: its times are those of all that is said of it. It drives there, as
        // after any answer with other times: for a minute at up to twice its pace, then it is where it was told to be.
        fleet.told(trains, 100, 2_000L, journey = trains.take(2).map { it.key.id }.toSet())
        val drive =
            (0..85).map { s ->
                val now = fleet.at(nowMs = 2_000L + s * 1_000, engineNowS = 110.0 + s)
                trains.map { now.east(it.tripId) }
            }
        val pace = 6_000.0 / 300
        for ((was, now) in drive.zipWithNext()) {
            assertTrue("neither back nor in a leap: $was, $now", now[1] - was[1] in 0.0..2 * pace + 1)
        }
        for ((mine, other, third) in drive.drop(80)) {
            assertEquals("both as told", mine, other, 1.0)
            assertTrue("one that is not theirs stays behind: $mine, $third", mine - third > 100)
        }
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
    fun coachesInATunnelAreMarkedOneByOne() {
        // (a railway leaves Bern to the north below the city)
        fun one(id: String, mode: Mode, eastM: Double = -88.5) =
            vehicle(id, mode, "S1", "S", "BLS", eastM = eastM, northM = 608.2, heading = 5.25f)
        val drawing =
            Fleet()
                .told(
                    listOf(
                        one("under", Mode.MODE_RAIL),
                        one("street", Mode.MODE_BUS),
                        one("open", Mode.MODE_RAIL, 60.0),
                    ),
                )
                .at(zoom = 17.0)
        assertTrue(drawing.tunnels("under").all { it })
        assertEquals(drawing.cars("under"), drawing.tunnels("under").size)
        for (id in listOf("street", "open")) {
            assertTrue(id, drawing.cars(id) > 0)
            assertEquals(id, emptyList<Boolean>(), drawing.tunnels(id))
        }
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

    @Test
    fun aTramAndAnArticulatedBusHaveTheirCars() {
        val tram = vehicle("tram9", Mode.MODE_TRAM, "9", "T", "BERNMOBIL", northM = -20.0)
        val bus = vehicle("bus10", Mode.MODE_BUS, "10", "B", "BERNMOBIL", northM = 45.0)
        val drawing = Fleet().told(listOf(tram, bus))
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
        val drawing = Fleet()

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
        drawing.told(listOf(v1), 20, 1_000L, selected = v1.tripId)
        // 20% along [-200..+200] is -120 m east of centre.
        assertEquals(-120.0, drawing.at(1_000L, 20.0).east("glide-9"), 1.0)

        // A new answer jumps 180 m ahead to frac = 0.65 (+60 m east).
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        drawing.told(listOf(v2), 20, 1_033L, selected = v2.tripId)
        assertTrue(
            "vehicle stays near its carried position on swap",
            drawing.at(1_033L, 20.033).east("glide-9") < -110.0,
        )
        assertTrue("$wait", wait in 1L..200L)

        val followNow = checkNotNull(drawing.followPoint(v2.key, 0.0, 1_033L, false))
        val followEastM = (followNow.lonE7 / 1e7 - originLon) * kx
        assertTrue(
            "follow camera also tracks glided position instead of jumping (got $followEastM m)",
            followEastM < -110.0,
        )
        assertTrue(drawing.followPoint(v2.key.copy(tripId = "other"), 0.0, 1_033L, false) == null)
        val later = checkNotNull(drawing.followPoint(v2.key, 0.5, 1_033L, false))
        assertTrue("and looks ahead with it", later.lonE7 > followNow.lonE7)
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

        val drawing = Fleet().told(listOf(first, second), 150)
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
        val drawing = Fleet()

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
        drawing.told(listOf(v1), 20, 1_000L, selected = v1.tripId)
        drawing.at(1_000L, 20.0, reducedMotion = true)
        assertEquals("reduced motion must not request 30 fps animation", 1_000L, wait)

        // New answer jumps to frac = 0.65 (+60 m east): reduced motion places directly at +60 m on swap without 3 s
        // glide.
        val v2 = v1.toBuilder().setFrac(0.65f).build()
        drawing.told(listOf(v2), 20, 1_033L, selected = v2.tripId)
        val updated = drawing.at(1_033L, 20.0, reducedMotion = true)
        assertEquals(1_000L, wait)
        assertEquals(60.0, updated.east("honest-9"), 0.5)

        // Mid-second tick (+400 ms) keeps geographic coordinate fixed; +1000 ms low-rate tick advances 4 m/s * 1 s = +4
        // m east.
        drawing.at(1_433L, 20.4, reducedMotion = true)
        val midFollow = checkNotNull(drawing.followPoint(v2.key, 0.52, 1_433L, true))
        assertEquals(60.0, (midFollow.lonE7 / 1e7 - originLon) * kx, 0.5)

        drawing.at(2_033L, 21.0, reducedMotion = true)
        val steppedFollow = checkNotNull(drawing.followPoint(v2.key, 0.52, 2_033L, true))
        assertEquals(64.0, (steppedFollow.lonE7 / 1e7 - originLon) * kx, 0.5)
    }

    @Test
    fun theVehicleTheyAreInComesToABetterTrackAsReducedMotionAsks() {
        // Its tracks are read while they are under way, nine metres beside the line it was sent with.
        fun line(northM: Double, laid: JSONArray?) =
            Track(listOf(atMetres(0.0, northM), atMetres(8000.0, northM)), HopWay.getDefaultInstance())
                .reference()
                .put("laid", laid)
        val train =
            vehicle("own", Mode.MODE_RAIL, "S1", category = "S")
                .toBuilder()
                .setFrom(atMetres(0.0, 0.0))
                .setTo(atMetres(8000.0, 0.0))
                .setDep(0)
                .setArr(400)
                .setNextSeq(2)
                .build()
        /** How far it goes to the side in a tenth of a second at most, and where it is at the end. */
        fun ride(isCalm: Boolean): Pair<Double, Double> {
            val (sent, better) = line(0.0, null) to line(9.0, JSONArray(listOf(0, 7)))
            var t = 105.0
            val fleet = Fleet().told(listOf(train), 105)
            fleet.own = { id, motion ->
                val record = JSONObject(motion.record(id).toString()).put("raw", false)
                val f = t * 20 / 8000
                val shown =
                    OwnShown(id, 2, f, 20.0, null, t * 20, elsewhere = false, jumped = false, isEntering = false)
                OwnPlaced(record.put("way", if (t < 110) sent else better), shown, f)
            }
            var (last, most) = 0.0 to 0.0
            for (k in 0 until 300) {
                t = 105 + k / 10.0
                val at = fleet.at(1_000L + k * 100, t, reducedMotion = isCalm).of("own").getJSONArray("at")
                assertEquals("where the phone says", t * 20, (at.getDouble(1) - originLon) * kx, 1.0)
                val aside = (at.getDouble(0) - originLat) * ky
                most = maxOf(most, abs(aside - last))
                last = aside
            }
            return most to last
        }
        val (calmly, calm) = ride(isCalm = true)
        val (unseen, seen) = ride(isCalm = false)
        assertEquals(9.0, calm, 0.1)
        assertEquals(9.0, seen, 0.1)
        // (two metres in a picture, at most 4 cm to the side for each)
        assertTrue("$calmly m to the side", calmly < 0.1)
        assertTrue("$unseen m, while nobody sees it", unseen > 8)
    }

    @Test
    fun answersAreForgivenTwiceAndAnotherScopeForgivesNobody() {
        val a = vehicle("a", Mode.MODE_BUS, "10")
        val b = vehicle("b", Mode.MODE_BUS, "10", eastM = 60.0)
        val fleet = Fleet().told(listOf(a, b), 100, 1_000L)
        fun ids() = fleet.keys.map { it.tripId }.sorted()
        fleet.at(1_000L)
        fleet.told(listOf(a), 115, 16_000L)
        assertEquals(listOf("a", "b"), ids())
        // The same answer for another view is no second miss, and a late one is not heard.
        repeat(3) { fleet.told(listOf(a), 115, 16_000L, again = true) }
        fleet.told(emptyList(), 110, 16_500L)
        assertEquals(listOf("a", "b"), ids())
        fleet.told(listOf(a), 130, 31_000L)
        assertEquals(listOf("a", "b"), ids())
        fleet.told(listOf(a), 145, 46_000L)
        assertEquals(listOf("a"), ids())
        fleet.told(listOf(b), 160, 61_000L, scope = "line:12")
        assertEquals(listOf("b"), ids())
        fleet.clear()
        assertEquals("{}", fleet.picture)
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
