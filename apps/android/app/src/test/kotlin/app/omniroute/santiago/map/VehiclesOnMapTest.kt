package app.omniroute.santiago.map

import android.content.Context
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.OwnVehicle
import java.util.Base64
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Vehicle
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What the map is told of the vehicles, and what it says of them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class VehiclesOnMapTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val bern = coord(46.95, 7.44)
    private val wabern = coord(46.93, 7.45)
    private val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").build()
    private val tram =
        Vehicle.newBuilder().setTripId("a").setServiceDate("2026-12-17").setLine(line).setPoint(bern).build()

    private val said = mutableListOf<JSONObject>()
    private val hits = HashMap<String, String>()
    private val rides = mutableListOf<Boolean>()

    private val vehicles =
        VehiclesOnMap(
            ApplicationProvider.getApplicationContext<Context>(),
            tell = { said += JSONObject(it) },
            read = { part, then -> then(hits[part]) },
            near = { _, _ -> error("nobody goes anywhere") },
            own = OwnVehicle(),
            onRide = { rides += it },
        )

    private fun frame(
        journey: Journey? = null,
        explorer: VehicleExplorer? = null,
        overlay: VehicleOverlay? = null,
        follow: FollowState? = null,
        live: Boolean = true,
        covered: Boolean = false,
    ) =
        MapFrame(
            dark = false,
            satellite = false,
            origin = null,
            destination = null,
            route = RouteInput(journey, null, false, null, SignText()),
            userLocation = null,
            heading = null,
            places = emptyList(),
            selectedPlace = null,
            platform = null,
            camera = null,
            topInset = 0.dp,
            bottomInset = 0.dp,
            trails = emptyList(),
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
            explorer = explorer,
            overlay = overlay,
            follow = follow,
            liveVehicles = live,
            covered = covered,
        )

    private fun JSONObject.said(): Set<String> = names()?.let { all -> List(all.length(), all::getString).toSet() }.orEmpty()

    private fun known(stale: Boolean = false) =
        JSONObject()
            .put("vehicle", Base64.getEncoder().encodeToString(tram.toByteArray()))
            .put("stale", stale)
            .put("at", JSONArray(listOf(46.94, 7.445)))
            .toString()

    @Test
    fun theMapIsToldWhatIsNewAndOnlyThat() {
        vehicles.bind(frame())
        vehicles.isRunning = true
        assertEquals(listOf("no", "yes"), said.map { it.getString("seen") })
        assertTrue(said[0].getBoolean("on") && said[1].said() == setOf("seen"))
        vehicles.bind(frame())
        assertEquals("nothing is new", 2, said.size)
        vehicles.bind(frame(live = false, covered = true))
        assertEquals("""{"on":false,"seen":"no"}""", said.last().toString())
        // The same again after something else is news again.
        vehicles.bind(frame())
        assertEquals("""{"on":true,"seen":"yes"}""", said.last().toString())
    }

    @Test
    fun theOneWhoseCardIsOpenIsReadFromTheMapAndSoAreTheOthersOfItsLine() {
        val explorer = VehicleExplorer()
        explorer.explore(line, emptyList(), lineSearchBox(bern))
        val overlay = VehicleOverlay(null, false, null, null, explorer.session)
        vehicles.bind(frame(explorer = explorer, overlay = overlay))
        assertEquals(line.explorerKey, said.last().getJSONObject("line").getString("key"))
        assertNull("no answer yet", explorer.peers)
        val sent = Base64.getEncoder().encodeToString(tram.toByteArray())
        hits["vehicles.line"] = """{"answered":false,"vehicles":[]}"""
        vehicles.changed()
        assertNull("nor now", explorer.peers)
        hits["vehicles.line"] = """{"answered":true,"vehicles":["$sent"]}"""
        vehicles.changed()
        assertEquals(listOf(tram), explorer.peers)

        explorer.inspect(tram)
        hits["vehicles.${tram.key.id}"] = known()
        vehicles.bind(frame(explorer = explorer, overlay = overlay.copy(key = tram.key, session = explorer.session)))
        assertEquals(tram.key.id, said.last().getString("open"))
        assertEquals(KnownVehicle(tram, false, coord(46.94, 7.445)), explorer.known?.second)
        hits["vehicles.${tram.key.id}"] = known(stale = true)
        vehicles.changed()
        assertEquals(true, explorer.known?.second?.isStale)
        hits.clear()
        vehicles.changed()
        assertEquals("the map has it no more", tram.key to null, explorer.known)
    }

    @Test
    fun theVehicleOfTheirRideStandsForThemAsLongAsTheMapHasIt() {
        fun call(seq: Int, at: kante.v1.Coord) = StopCall.newBuilder().setSeq(seq).setQuay(Quay.newBuilder().setPos(at))
        val ride = RideLeg.newBuilder().setTripId("a").setServiceDate("2026-12-17").setLine(line)
        val leg = Leg.newBuilder().setRide(ride.setFrom(call(1, bern)).setTo(call(2, wabern)))
        val journey = Journey.newBuilder().addLegs(leg).build()
        val follow = FollowState(journey = journey, legIndex = 0, position = bern, gps = false, onBoard = true)
        hits["vehicles.${tram.key.id}"] = known()
        vehicles.bind(frame(journey = journey, follow = follow))
        val trips = said.last().getJSONObject("trips")
        assertEquals("""["${tram.key.id}"]""", trips.getJSONArray("ids").toString())
        assertEquals("[[46.93,7.44,46.95,7.45]]", trips.getJSONArray("ways").toString())
        assertEquals(tram.key.id, said.last().getString("mine"))
        hits.clear()
        vehicles.changed()
        vehicles.changed()
        assertEquals(listOf(true, false), rides)
        vehicles.bind(frame())
        assertTrue(said.last().isNull("trips") && said.last().isNull("mine"))
        assertEquals(setOf("trips", "mine"), said.last().said() - "told")
    }

    @Test
    fun aVehicleWhoseBadgeIsSeenIsReadOut() {
        fun one(id: String, live: Boolean) =
            JSONObject("""{"id":"$id","mode":${Mode.MODE_TRAM_VALUE},"label":"9","headsign":"Wabern","live":$live}""")
        val all = JSONArray()
        all.put(one("a", true).put("badge", JSONArray("[1,2,3,4]")))
        all.put(one("b", false).put("badge", JSONArray("[5,6,7,8]")))
        all.put(one("c", true))
        val marks = JSONArray(spoken("""[{"kind":"stop","spoken":"Bern"}]""", all.toString(), VehicleWords()))
        assertEquals(
            listOf("Bern", "Tram 9, Wabern", "Tram 9, Wabern: Timetable only"),
            List(marks.length()) { marks.getJSONObject(it).getString("spoken") },
        )
        assertEquals("[1,2,3,4]", marks.getJSONObject(1).getJSONArray("rect").toString())
        assertEquals("[]", spoken(null, null, VehicleWords()))
    }
}
