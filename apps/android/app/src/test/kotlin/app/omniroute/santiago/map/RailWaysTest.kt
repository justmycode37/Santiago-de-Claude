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

    /** Whether a surveyed track is within so many metres. */
    private fun isOnTrack(lat: Double, lon: Double, room: Double = 0.3): Boolean {
        val near = JSONObject().put("id", graph).put("point", JSONArray().put(lon).put(lat)).put("room", room)
        return (rule("near", near) as JSONArray).length() > 0
    }

    private fun Fleet.at(now: Double, nowMs: Long = 2_000L): VehiclePicture {
        step(FleetView(null, 16.0, nowMs, now))
        return VehiclePicture(this)
    }

    /** The ends of all its cars. The middle of a train lies beside the track in a bend. */
    private fun VehiclePicture.ends(): List<Coord> = rows.flatMap { r ->
        val cars = r.getJSONArray("cars")
        List(cars.length(), cars::getJSONArray).flatMap { car -> List(2) { car.getJSONArray(it).coord() } }
    }

    private fun List<Coord>.beside() = count { !isOnTrack(it.lat, it.lon) }

    /** Of each train alone: these rides are from all day, and on one map they would make room for each other. */
    private fun drawn(rails: RailWays) = rides.flatMap { ride ->
        Fleet(rails = rails).told(listOf(ride), 130).at(130.0).ends().also { assertTrue(it.size > 1) }
    }

    @Test
    fun everyTrainRunsOnItsOwnTrack() {
        val asSent = drawn(RailWays())
        val laid = drawn(surveyed())
        println("Ends of cars beside every track: ${asSent.beside()} as sent, ${laid.beside()} laid, of ${laid.size}")
        assertEquals(asSent.size, laid.size)
        assertTrue("sent beside them: ${asSent.beside()}", asSent.beside() > laid.size / 3)
        assertEquals("laid beside them", 0, laid.beside())
    }

    @Test
    fun theNextAnswerHasATrainWhereItIs() {
        val fleet = Fleet(rails = surveyed())
        for (ride in listOf(rides[0], rides[19])) {
            val first = fleet.told(listOf(ride), 130, scope = ride.tripId).at(130.0)
            val next = ride.toBuilder().setHeadsign("Bern").build()
            val again = fleet.told(listOf(next), 130, 2_000L, scope = ride.tripId).at(130.0, 2_001L)
            for ((a, b) in first.ends().zip(again.ends())) assertTrue(apart(a, b) < 0.1)
            fleet.clear()
        }
    }

    private fun apart(a: Coord, b: Coord) =
        hypot(a.lat - b.lat, (a.lon - b.lon) * cos(Math.toRadians(a.lat))) * METRES_PER_DEG

    @Test
    fun theTerrainHasThemOnTheSameTracks() {
        val none = OwnVehicle({ 0.0 }, { 0.0 }, { 0L }, RailWays())
        fun beside(rails: RailWays): Int =
            rides
                .flatMap { ride ->
                    val terrain = TerrainVehicles(none, 200, rails = rails) { null }.told(listOf(ride))
                    terrain.step(FleetView(null, 16.0, 1_000L, 130.0))
                    val ends = terrain.bodies.single().ends
                    List(ends.size / 2) { coord(ends[2 * it], ends[2 * it + 1]) }
                }
                .beside()
        assertTrue(beside(RailWays()) > rides.size)
        assertEquals(0, beside(surveyed()))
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
        val expected =
            Fleet(rails = RailWays()).told(rides, 130).at(130.0).rows.map { it.getJSONArray("at").toString() }
        val missing = RailWays().apply { learn { throw FileNotFoundException(it) } }
        val damaged = RailWays().apply { learn { "no survey".byteInputStream() } }
        for (rails in listOf(missing, damaged)) {
            val got = Fleet(rails = rails).told(rides, 130).at(130.0).rows.map { it.getJSONArray("at").toString() }
            assertEquals(expected, got)
        }
        // Without the platforms' tracks they are still on some track.
        val noPlatforms =
            RailWays().apply { learn { if ("platform" in it) throw FileNotFoundException(it) else file(it) } }
        assertEquals(0, drawn(noPlatforms).beside())
    }

    /** The hop of [v] as the rules of the vehicle somebody sits in have it. */
    private fun RailWays.hop(v: Vehicle): OwnWire.Hop {
        fun place(c: Coord) = listOf(c.lat, c.lon)
        val way = OwnWire.HopWay(path = v.way.path)
        val hop =
            OwnWire.Hop(
                from = place(v.from),
                to = place(v.to),
                dep = 100.0,
                arr = 160.0,
                seq = 4,
                mode = OwnWire.Mode.RAIL,
                way = way,
            )
        return requireNotNull(own(listOf(OwnWire.Trip(hop, v.tripId)), linked = false)).single()
    }

    @Test
    fun howFastTrainsMayGoComesWithTheirTracks() {
        val noSpeeds = RailWays().apply { learn { if ("speeds" in it) throw FileNotFoundException(it) else file(it) } }
        val (with, without) = listOf(surveyed(), noSpeeds).map { requireNotNull(it.hop(rides[19]).way.survey) }
        assertTrue(requireNotNull(with.limits).any { it > 0 })
        assertNull(without.limits)
        assertEquals(with.points, without.points)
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
        val survey = requireNotNull(rails.own(listOf(OwnWire.Trip(hop, "19")), linked = false)?.single()?.way?.survey)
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
        val fleet = Fleet(rails = rails)
        val map = OwnOnMap(own, fleet) { null }.apply { start() }
        fleet.told(listOf(train), 4680)
        val ends = fleet.at(4680.0).ends()
        assertTrue(fleet.hasOwn && ends.size > 1)
        assertEquals(0, ends.beside())
        val dot = requireNotNull(map.dot)
        assertTrue(isOnTrack(dot.lat, dot.lon, room = 1.0))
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
