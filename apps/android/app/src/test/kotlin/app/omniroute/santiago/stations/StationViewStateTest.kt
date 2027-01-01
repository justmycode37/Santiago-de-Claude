package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationTrain.Coach
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the station's screen tells the engine, and what it makes of the answers. */
class StationViewStateTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    private fun state(from: StationPoint? = null, to: StationPoint? = null) =
        StationViewState(
            "8507000",
            CoroutineScope(Dispatchers.Unconfined),
            from,
            to,
            StationRouter.Prefs(day = StationRouterTest.DAY),
        )

    private fun boarding() =
        state().withEngine().apply {
            open("_fixture", StationCatalog.Loaded(F))
            board(
                StationTrain.layout(
                    F,
                    "1",
                    listOf(
                        Coach(11, 1, listOf("A")),
                        Coach(12, 2, listOf("B"), recommended = true),
                        Coach(13, 2, listOf("C")),
                    ),
                    listOf("A", "B", "C"),
                ),
            )
        }

    private fun walking(messages: MutableList<Pair<String, JSONObject>>) = runBlocking {
        state(StationPoint.Platform("1"), StationPoint.Platform("3")).apply {
            attach { channel, message -> messages += channel to JSONObject(message) }
            open("_fixture", StationCatalog.Loaded(F))
            withTimeout(30_000) { while (routing) delay(5) }
        }
    }

    @Test
    fun coachesAreSteppedThroughInPlatformOrderOnTheTrainsOwnFloor() {
        val s = boarding()
        // Between two floors it is the nearest one there is.
        s.chooseFloor(-0.15)
        assertEquals(0.0, s.focusLevel!!, 1e-9)
        s.chooseFloor(-1.0)
        assertNull(s.trainFloor)

        val order = s.placedCoaches.map { it.index }
        assertEquals(3, order.size)
        assertTrue(s.showCoach(order[0]))
        assertNull(s.focusLevel)
        assertEquals(0.0, s.trainFloor!!, 1e-9)
        assertEquals(listOf(order[0]), s.shown.train)

        for (at in listOf(1, 2, 2)) {
            assertTrue(s.stepCoach(1))
            assertEquals(order[at], s.selectedCoach)
        }
        s.clearCoach()
        assertNull(s.selectedCoach)
        assertFalse(s.frameOnTrain)
        // One begins with a coach to board.
        s.stepCoach(1)
        assertEquals(12, s.selectedCar?.coach?.number)
        assertFalse(s.showCoach(9))
    }

    @Test
    fun allFloorsOrTheTrainOrOneFloor() {
        val s = boarding()
        assertNull(s.trainFloor)
        s.showTrain()
        assertEquals(0.0, s.trainFloor!!, 1e-9)
        assertTrue(s.frameOnTrain)
        s.chooseFloor(null)
        assertNull(s.trainFloor)
        s.chooseFloor(1.0)
        assertEquals(1.0, s.focusLevel!!, 0.0)
        s.showWholeStation()
        assertTrue(s.frameWhole)
        assertNull(s.focusLevel)
    }

    @Test
    fun aTapChoosesAPlatformAPlaceOrACoach() {
        val s = boarding()
        s.tap("""{"at":[4.0,14.0],"level":0,"platforms":["1","2","Z"]}""")
        assertEquals(listOf("1", "2"), s.tapped)
        val here = s.placeHereAtTap()!!
        val back = F.toLocal(here.latitude, here.longitude)
        assertEquals(4.0, back.x, 1e-6)
        assertEquals(14.0, back.y, 1e-6)
        assertEquals(0.0, here.level!!, 0.0)
        assertNull(s.tapped)

        s.tap("""{"coach":1}""")
        assertEquals(1, s.selectedCoach)
        assertTrue(s.frameOnTrain)
        // Once more, or beside everything: no coach any more.
        s.tap("""{"coach":1}""")
        assertNull(s.selectedCoach)
        s.tap("""{"coach":2}""")
        s.tap(null)
        assertNull(s.selectedCoach)
        assertFalse(s.frameOnTrain)
    }

    @Test
    fun whatTheEngineSaysCountsForTheWayItSaysItOf() {
        val messages = mutableListOf<Pair<String, JSONObject>>()
        val s = walking(messages)
        val route = assertNotNull(s.route).let { s.route!! }
        assertEquals("station", messages.first().first)
        val way = messages.last { it.first == "station.way" }.second.getJSONObject("way")
        assertEquals(route.points.size, way.getJSONObject("route").getJSONArray("points").length())
        assertFalse(way.getBoolean("stays"))

        fun told(n: Int, step: Int, cue: String) =
            s.told(
                """{"ready":true,"way":$n,"step":$step,"all":false,"playing":false,"eye":true,""" +
                    """"hasBuildings":false,"cue":$cue}""",
            )
        val change = route.steps.indexOfFirst { it.kind != StepKind.WALK }
        told(way.getInt("n"), 1, "[$change,17]")
        assertEquals(1, s.step)
        assertTrue(s.pov)
        val cue = s.cue()!!
        assertEquals(17, cue.metres)
        assertEquals(route.steps[change].kind, cue.kind)
        assertEquals(route.markers[change].toNumber, cue.toNumber, 0.0)
        // It has not yet heard of the last one.
        told(way.getInt("n") - 1, 1, "[$change,17]")
        assertNull(s.step)
        assertNull(s.cue())
    }

    @Test
    fun anEngineThatComesLaterIsToldEverythingTheStationFirst() {
        val s = walking(mutableListOf())
        s.goToStep(1)
        val again = mutableListOf<String>()
        s.attach { channel, _ -> again += channel }
        assertEquals("station", again.first())
        assertTrue(again.containsAll(listOf("station.do", "station.how", "station.way")))
        s.detach()
        again.clear()
        s.goToStep(2)
        assertTrue(again.isEmpty())
    }

    @Test
    fun theTrainsAreToldWithTheirDoorsAndSigns() = runBlocking {
        val s = boarding()
        var told: JSONObject? = null
        s.attach { channel, message -> if (channel == "station.trains") told = JSONObject(message) }
        s.rides = listOf(StationTrain.Ride("bus", "0000002", "A", heading = 90.0, title = "Bus 12", arriving = true))
        s.tellTrains(null)
        val trains = told!!.getJSONArray("trains")
        assertEquals(2, trains.length())
        val own = trains.getJSONObject(0)
        assertEquals("board", own.getString("role"))
        assertEquals("[1]", own.getJSONArray("targets").toString())
        val signs = own.getJSONObject("layout").getJSONArray("cars")
        assertEquals(
            setOf("11", "12", "13"),
            List(signs.length()) { signs.getJSONObject(it).getJSONObject("coach").getString("sign") }.toSet(),
        )
        val bus = trains.getJSONObject(1)
        assertEquals("alight", bus.getString("role"))
        assertEquals("Bus 12", bus.getString("title"))
        assertEquals("bus", bus.getJSONObject("layout").getString("kind"))
    }
}
