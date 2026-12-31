package app.omniroute.santiago.map

import android.util.Base64
import app.omniroute.santiago.kante.RoadsWire
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.transfers.encodePath
import java.io.File
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Buses on the map's roads, through the fleet that the map and the 3D view draw. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class MapRoadsTest {
    @get:Rule val rules = SharedRules.use()

    /** A tile, ways through it, and where the website laid them on its roads. */
    private val known =
        generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "engine/rust/crates/rules/tests/roads/laid.json") }
            .first { it.isFile }
            .let { JSONObject(it.readText()) }
    private val tile = Base64.decode(known.getString("file"), Base64.DEFAULT)
    private val way = known.getJSONArray("ways").objects().single { it.getString("name") == "the other way" }
    private val sent = way.getJSONArray("way").places()
    private val laid = way.getJSONArray("laid").places()

    /** What the threads that bring files have to do. */
    private val work = ArrayDeque<Runnable>()
    private val asked = mutableListOf<Pair<String, Boolean>>()

    // (one process answers all tests: the tiles are forgotten, but a way that was laid stays so. Each has its own.)
    @Before
    fun forgotten() {
        RoadsWire.forget()
        ways++
    }

    private companion object {
        var ways = 0
    }

    private fun JSONArray.objects() = List(length(), ::getJSONObject)

    private fun JSONArray.places() = List(length()) { i -> getJSONArray(i).let { it.getDouble(0) to it.getDouble(1) } }

    private fun roads(file: ByteArray?, loads: Boolean = true, isDear: Boolean = false) =
        MapRoads(work::add, loads, { isDear }) { address, isLocal ->
            asked += address to isLocal
            file
        }

    private fun work() {
        while (work.isNotEmpty()) work.removeFirst().run()
    }

    private fun bus(id: String): Vehicle {
        // (it stands at its end as often as makes it another one)
        val path =
            (sent + List(ways) { sent.last() }).map { (lat, lon) ->
                Coord.newBuilder().setLatE7((lat * 1e5).roundToInt()).setLonE7((lon * 1e5).roundToInt()).build()
            }
        return Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(Line.newBuilder().setMode(Mode.MODE_BUS).setName("10").setCategory("B"))
            .setFrom(coord(sent.first().first, sent.first().second))
            .setTo(coord(sent.last().first, sent.last().second))
            .setDep(0)
            .setArr(100)
            .setNextSeq(2)
            .setFrac(0.3f)
            .setWay(HopWay.newBuilder().setPath(encodePath(path)))
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .build()
    }

    private fun Fleet.see(nowMs: Long, isPublic: Boolean = true, tilted: Boolean = false): List<JSONObject> {
        val (lat, lon) = sent[2]
        val bounds =
            BBox.newBuilder().setSouthWest(coord(lat - 1e-4, lon - 1e-4)).setNorthEast(coord(lat + 1e-4, lon + 1e-4))
        step(
            FleetView(
                bounds.build(),
                17.0,
                nowMs,
                30.0,
                2f,
                edgeMarginM = 2_000.0,
                tilted = tilted,
                isPublic = isPublic,
            ),
        )
        return VehiclePicture(this).rows
    }

    /** Metres from the middle of the bus to [line]. */
    private fun JSONObject.off(line: List<Pair<Double, Double>>): Double {
        val at = getJSONArray("at")
        val ky = 111_195.0
        val kx = ky * cos(Math.toRadians(at.getDouble(0)))
        val points = line.map { (lat, lon) -> (lon - at.getDouble(1)) * kx to (lat - at.getDouble(0)) * ky }
        return points.zipWithNext().minOf { (a, b) ->
            val (dx, dy) = b.first - a.first to b.second - a.second
            val square = dx * dx + dy * dy
            val t = if (square == 0.0) 0.0 else (-(a.first * dx + a.second * dy) / square).coerceIn(0.0, 1.0)
            hypot(a.first + t * dx, a.second + t * dy)
        }
    }

    @Test
    fun aBusWaitsForItsRoadAndDrivesOnTheRightOfIt() {
        val plain = Fleet().told(listOf(bus("plain")), 30).see(1_000L).single()
        assertTrue("without roads it goes as it was sent: ${plain.off(sent)}", plain.off(sent) < 1.0)
        assertTrue("which is not where it drives: ${plain.off(laid)}", plain.off(laid) > 2.0)

        val fleet = Fleet(roads(tile)).told(listOf(bus("a")), 30)
        assertEquals("it is not shown where it will not stay", 0, fleet.see(1_000L).size)
        work()
        assertTrue("$asked", asked.any { "/14/8530/5766" in it.first } && asked.all { it.second })
        fleet.see(1_100L)
        work()
        val placed = fleet.see(1_200L).single()
        assertTrue("on the right of its road: ${placed.off(laid)}", placed.off(laid) < 1.0)
    }

    @Test
    fun withoutTheFilesItGoesAsItWasSentAndNothingLooksForThemForEver() {
        val fleet = Fleet(roads(null)).told(listOf(bus("b")), 30)
        var shownAt = 0L
        for (at in 1_000L..60_000L step 250) {
            val placed = fleet.see(at).singleOrNull()
            work()
            if (placed == null) assertEquals("it does not go again", 0L, shownAt)
            else {
                if (shownAt == 0L) shownAt = at
                assertTrue("${placed.off(sent)}", placed.off(sent) < 1.0)
            }
        }
        assertTrue("$shownAt", shownAt in 1_500L..3_500L)
        assertEquals("$asked", 4, asked.size)
    }

    /** The 3D view has another ground: what is loaded for the buses there. */
    private fun loaded(isPublic: Boolean = true, isDear: Boolean = false): List<String> {
        val fleet = Fleet(roads(tile, loads = false, isDear)).told(listOf(bus("c")), 30)
        for (at in 1_000L..30_000L step 500) {
            fleet.see(at, isPublic, tilted = true)
            work()
        }
        assertTrue("it is looked for in any case", asked.isNotEmpty())
        return asked.filterNot { it.second }.map { it.first }
    }

    @Test
    fun the3DViewLoadsTheTileOfABusInViewOnce() {
        assertEquals(
            listOf("https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5766.pbf"),
            loaded(),
        )
    }

    @Test
    fun aViewThatTellsWhereSomebodyIsLoadsNothing() {
        assertEquals(emptyList<String>(), loaded(isPublic = false))
    }

    @Test
    fun offlineOrWithDataSaverNothingIsLoaded() {
        assertEquals(emptyList<String>(), loaded(isDear = true))
    }

    @Test
    fun withoutABusInViewNothingIsLoaded() {
        val roads = roads(tile, loads = false)
        val fleet = Fleet(roads).told(listOf(bus("d")), 30)
        val far = BBox.newBuilder().setSouthWest(coord(46.0, 7.0)).setNorthEast(coord(46.01, 7.01)).build()
        for (at in 1_000L..5_000L step 500) {
            fleet.step(FleetView(far, 17.0, at, 30.0, 2f, tilted = true, isPublic = true))
            work()
        }
        assertEquals(emptyList<Pair<String, Boolean>>(), asked)
    }
}
