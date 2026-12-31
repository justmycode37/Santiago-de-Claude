package app.omniroute.santiago.map

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.terrain.TerrainVehicles
import app.omniroute.santiago.terrain.told
import app.omniroute.santiago.tracking.Fix
import app.omniroute.santiago.tracking.Geo
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.OwnSwitch
import app.omniroute.santiago.tracking.OwnVehicle
import app.omniroute.santiago.tracking.decodeLL
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.Base64
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Span
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** Trains through Bern on the surveyed tracks, with the app's own files and the rules from Rust. */
class RailWaysTest {
    @get:Rule val rules = SharedRules.use()

    @Before fun on() = OwnSwitch.run { isOn = true }

    @After fun off() = OwnSwitch.run { isOn = BuildConfig.OWN_VEHICLE }

    private val rides =
        JSONObject(File("../../ios/SantiagoTests/Fixtures/bern-rides.json").readText()).let { f ->
            val paths = f.getJSONArray("ways")
            val rides = f.getJSONArray("rides")
            List(rides.length()) { vehicle(it, rides.getJSONObject(it), paths) }
        }

    private fun JSONArray.coord(): Coord = coord(getDouble(0), getDouble(1))

    private fun vehicle(i: Int, ride: JSONObject, paths: JSONArray): Vehicle {
        fun way(o: JSONObject?): HopWay? {
            if (o == null) return null
            val span = Span.newBuilder().setStart(o.getDouble("start").toFloat()).setEnd(o.getDouble("end").toFloat())
            return HopWay.newBuilder().setPath(paths.getString(o.getInt("path"))).setSpan(span).build()
        }
        val from = ride.getJSONArray("from").coord()
        val category = ride.getString("name").takeWhile { it.isLetter() }
        return Vehicle.newBuilder()
            .setTripId("$i")
            .setServiceDate("2026-12-17")
            .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory(category).setName(category))
            .setFrom(from)
            .setTo(ride.getJSONArray("to").coord())
            .setPoint(from)
            .setDep(100)
            .setArr(160)
            .setFrac(0.5f)
            .setNextSeq(4)
            .apply {
                way(ride.optJSONObject("behind"))?.let(::setBehind)
                way(ride.optJSONObject("way"))?.let(::setWay)
                way(ride.optJSONObject("onward"))?.let {
                    val to = ride.getJSONArray("onto").coord()
                    setOnward(Onward.newBuilder().setTo(to).setDep(200).setArr(900).setNextSeq(5).setWay(it))
                }
            }
            .build()
    }

    private fun file(name: String): InputStream =
        File("../../ios/Santiago/Resources/Data/Map", name.removePrefix("rails/")).inputStream()

    private fun surveyed() = RailWays().apply { learn(::file) }

    private fun rule(what: String, input: Any) = Rules.ask(RuleName.RAILWAY, JSONObject().put(what, input))

    private val graph by lazy {
        val rails = Base64.getEncoder().encodeToString(file("rails.bin").use { it.readBytes() })
        (rule("open", JSONObject().put("files", JSONArray().put(rails)).put("ids", false)) as JSONObject).getInt("id")
    }

    /** Whether a surveyed track is within a metre. */
    private fun isOnTrack(lat: Double, lon: Double): Boolean {
        val near = JSONObject().put("id", graph).put("point", JSONArray().put(lon).put(lat)).put("room", 1.0)
        return (rule("near", near) as JSONArray).length() > 0
    }

    private fun Fleet.at(now: Double, nowMs: Long = 2_000L): VehiclePicture {
        step(FleetView(null, 16.0, nowMs, now))
        return VehiclePicture(this)
    }

    private fun VehiclePicture.beside() =
        rows.count { r -> r.getJSONArray("at").let { !isOnTrack(it.getDouble(0), it.getDouble(1)) } }

    @Test
    fun everyTrainRunsOnItsOwnTrack() {
        val asSent = Fleet(RailWays()).told(rides, 130).at(130.0)
        val fleet = Fleet(surveyed()).told(rides, 130)
        val laid = fleet.at(130.0)
        assertEquals(asSent.rows.size, laid.rows.size)
        assertTrue("${laid.rows.size}", laid.rows.size > 90)
        println("Beside every track: ${asSent.beside()} as sent, ${laid.beside()} laid, of ${laid.rows.size} trains")
        assertTrue("sent beside them: ${asSent.beside()}", asSent.beside() > rides.size / 4)
        assertTrue("laid beside them: ${laid.beside()}", laid.beside() * 50 <= rides.size)
        // The next answer has them where they are.
        val again = fleet.told(rides.map { it.toBuilder().setHeadsign("Bern").build() }, 130, 2_000L).at(130.0, 2_001L)
        for ((a, b) in laid.rows.zip(again.rows)) assertTrue(apart(a.getJSONArray("at"), b.getJSONArray("at")) < 0.5)
    }

    private fun apart(a: JSONArray, b: JSONArray) =
        hypot(a.getDouble(0) - b.getDouble(0), (a.getDouble(1) - b.getDouble(1)) * cos(Math.toRadians(a.getDouble(0)))) *
            METRES_PER_DEG

    @Test
    fun theTerrainHasThemOnTheSameTracks() {
        val none = OwnVehicle({ 0.0 }, { 0.0 }, { 0L }, RailWays())
        fun beside(rails: RailWays): Int {
            val terrain = TerrainVehicles(none, 200, rails) { null }.told(rides)
            terrain.step(FleetView(null, 16.0, 1_000L, 130.0))
            assertTrue(terrain.bodies.size > 90)
            // (the front of each)
            return terrain.bodies.count { !isOnTrack(it.ends[0], it.ends[1]) }
        }
        assertTrue(beside(RailWays()) > rides.size / 4)
        assertTrue(beside(surveyed()) * 20 <= rides.size)
    }

    @Test
    fun whatIsNotOnRailsOrHasNoWayStaysAsItWasSent() {
        val train = rides[19]
        val rails = surveyed()
        fun sent(v: Vehicle) = VehicleMotion(v, 130).sent("a")
        assertNull(sent(train.toBuilder().setLine(Line.newBuilder().setMode(Mode.MODE_BUS)).build()))
        val lost = train.toBuilder().clearWay().clearBehind().clearOnward().build()
        val placed = requireNotNull(rails.place(listOfNotNull(sent(train), sent(lost))))
        assertEquals(2, placed.length())
        assertTrue(placed.isNull(1))
        val motion = VehicleMotion(train, 130)
        assertTrue(motion.record("a").getBoolean("raw"))
        motion.placed = placed.getJSONObject(0)
        assertFalse(motion.record("a").getBoolean("raw"))
        assertNotNull(motion.record("a").getJSONObject("way").getJSONArray("laid"))
    }

    @Test
    fun withoutItsFilesEverythingGoesAsItWasSent() {
        val expected = Fleet(RailWays()).told(rides, 130).at(130.0).rows.map { it.getJSONArray("at").toString() }
        val missing = RailWays().apply { learn { throw FileNotFoundException(it) } }
        val damaged = RailWays().apply { learn { "no survey".byteInputStream() } }
        for (rails in listOf(missing, damaged)) {
            val got = Fleet(rails).told(rides, 130).at(130.0).rows.map { it.getJSONArray("at").toString() }
            assertEquals(expected, got)
        }
        // Without the platforms' tracks they are still on some track.
        val noPlatforms =
            RailWays().apply { learn { if ("platform" in it) throw FileNotFoundException(it) else file(it) } }
        assertTrue(Fleet(noPlatforms).told(rides, 130).at(130.0).beside() * 50 <= rides.size)
    }

    @Test
    fun theSurveyIsReadAgainAfterItWasLetGo() {
        val rails = surveyed()
        val sent = listOfNotNull(VehicleMotion(rides[19], 130).sent("a"))
        val first = rails.place(sent).toString()
        rails.release()
        assertEquals(first, rails.place(sent).toString())
    }

    @Test
    fun whoSitsInATrainIsOnTheTrackItIsDrawnOn() {
        val rails = surveyed()
        val train = rides[19].toBuilder().setDep(4600).setArr(4780).clearFrac().clearPoint().build()
        var device = 960
        val unconfined = { CoroutineScope(Dispatchers.Unconfined) }
        val own =
            OwnVehicle(
                { device + 3600.0 },
                { device.toDouble() },
                { 0L },
                rails,
                unconfined,
                Dispatchers.Unconfined,
            )
        fun place(c: Coord) = listOf(c.lat, c.lon)
        val hop =
            OwnWire.Hop(
                from = place(train.from),
                to = place(train.to),
                dep = 4600.0,
                arr = 4780.0,
                seq = 4,
                mode = OwnWire.Mode.RAIL,
                way = OwnWire.HopWay(path = train.way.path),
            )
        val survey = requireNotNull(rails.own(listOf("19" to hop), linked = false)?.single()?.way?.survey)
        val line = decodeLL(survey.points)
        // The phone goes along that track, and leaves on time.
        var metres = 0.0
        while (device < 1080) {
            val speed = min(12.0, max(0.0, (device - 1000) * 0.6))
            metres += speed
            if (device % 20 == 0) own.know(listOf(train))
            val (at, ahead) = along(line, metres)
            own.fix(Fix(at, 5.0, device * 1000L, Geo.bearingDeg(at, ahead).toFloat(), speed.toFloat()))
            device++
        }
        assertEquals("19|2026-12-17", own.key)
        val fleet = Fleet(rails)
        val map = OwnOnMap(own, fleet) { null }.apply { start() }
        fleet.told(listOf(train), 4680)
        val row = fleet.at(4680.0).rows.single()
        assertTrue(fleet.hasOwn)
        val at = row.getJSONArray("at")
        assertTrue("$at", isOnTrack(at.getDouble(0), at.getDouble(1)))
        val dot = requireNotNull(map.dot)
        assertTrue(isOnTrack(dot.lat, dot.lon))
        map.stop()
    }

    /** The place so many metres along [line], and one after it. */
    private fun along(line: List<LL>, metres: Double): Pair<LL, LL> {
        var left = metres
        for ((a, b) in line.zipWithNext()) {
            val long = hypot(b.lat - a.lat, (b.lon - a.lon) * cos(Math.toRadians(a.lat))) * METRES_PER_DEG
            if (left <= long && long > 0) {
                val f = left / long
                return LL(a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f) to b
            }
            left -= long
        }
        return line.last() to line.last()
    }
}
