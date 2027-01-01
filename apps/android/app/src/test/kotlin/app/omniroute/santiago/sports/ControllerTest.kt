package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

private const val LIST =
    """[{"id":"testhorn","n":"Testhorn/Nebenhorn","b":[6.99,45.99,7.02,46.02]},{"id":"gone","n":"Gone","b":[8.0,46.0,8.1,46.1]}]"""
private const val AREA =
    """{"n":"Testhorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Testhorn-Express","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "pistes":[{"n":"Blue 1","r":"1","d":"easy","c":[[7.0,46.01],[7.01,46.005],[7.0,46.0002]]},{"n":"Red 2","r":"2","d":"intermediate","c":[[7.0,46.01],[7.0,46.0002]]}],
 "places":[{"n":"Hütte","k":"restaurant","c":[7.0,46.0052]}]}"""
private const val LINKS = """{"testhorn":{"url":"https://example.org/piste.jpg","w":10,"h":10,"p":[]}}"""

class ControllerTest {
    @get:Rule val rules = SharedRules.use()

    private val files = mapOf("ski/areas.json" to LIST, "ski/testhorn.json" to AREA, "ski/maps.json" to LINKS)
    private val reads = ArrayList<String>()
    private val repo =
        SportsRepository(
            SportsSource { path ->
                reads.add(path)
                files[path]
            },
        )
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private fun controller() = SportsController(Sport.SKI, repo, SportsStore(null), scope, null)

    private fun until(what: String, cond: () -> Boolean) = runBlocking {
        withTimeout(5000) { while (!cond()) delay(5) }
    }

    @Test
    fun theAreasAndOneAreaAreReadOnceAndKept() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        assertEquals(listOf("testhorn", "gone"), c.areas.map { it.id })
        c.openArea(c.areas[0])
        until("area") { c.areaState == Load.READY && c.area != null }
        assertEquals(1, c.area!!.lifts.size)
        until("piste map") { c.pisteMap.isNotEmpty() }
        assertEquals(listOf("https://example.org/piste.jpg"), c.pisteMap)
        assertNotNull(c.fit)
        // opened again: from memory, not read again
        val before = reads.count { it == "ski/testhorn.json" }
        c.closeArea()
        c.openArea(c.areas[0])
        until("area again") { c.area != null }
        assertEquals(before, reads.count { it == "ski/testhorn.json" })
    }

    @Test
    fun anAreaWhoseFileIsMissingFailsAndCanBeLeft() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas[1])
        until("failed") { c.areaState == Load.FAILED }
        assertNull(c.area)
        assertTrue(c.back())
        assertNull(c.open)
        assertFalse(c.back())
    }

    @Test
    fun aRouteIsPlannedFromTwoPickedPointsAndDrawnOnTheMap() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until("area") { c.area != null }
        // the lift's valley station is the end, a tap on the blue run the start: the top of that run
        c.beginRoute(to = c.endpoint(Pick(PickType.LIFT, 0), false))
        assertTrue(c.planning)
        assertEquals(Side.START, c.picking)
        c.mapTap(LngLat(7.01, 46.005))
        until("options") { c.options.isNotEmpty() }
        assertEquals("Testhorn-Express", c.end!!.title)
        assertEquals("Blue 1", c.start!!.title)
        assertNull(c.picking)
        assertTrue(c.options[0].s > 0)
        val lines = mapLinesFor(c.area, c.planning, c.options, c.chosen, c.picked, c.status, c.roads, false)
        assertTrue(lines.isNotEmpty())
        assertEquals(c.options[0].legs.count { it.points.size >= 2 }, lines.size - (c.options.size - 1))
        // slower skiing, longer time
        val before = c.options[0].s
        c.setSkiSpeed(15.0)
        until("slower") { !c.computing && c.options.isNotEmpty() && c.options[0].s > before }
        c.swap()
        until("swapped") { !c.computing && c.start!!.title == "Testhorn-Express" && c.options.isNotEmpty() }
        assertEquals("Testhorn-Express → Blue 1", c.routeTitle())
        assertTrue(c.back()) // ends the route
        assertFalse(c.planning)
        assertTrue(c.options.isEmpty())
    }

    @Test
    fun aRouteBetweenPointsFarFromEveryRunSaysSo() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until("area") { c.area != null }
        c.beginRoute(to = Endpoint("Far", LngLat(7.015, 46.015)), from = Endpoint("Also far", LngLat(7.019, 46.019)))
        until("note") { !c.computing && c.note != null }
        assertTrue(c.options.isEmpty())
    }

    @Test
    fun aTapOnTheMapOpensTheAreaThereThenPicksWhatIsThere() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.mapTap(LngLat(7.0, 46.005))
        until("opened") { c.area != null }
        assertEquals("testhorn", c.open!!.id)
        c.mapTap(LngLat(7.0, 46.0052))
        assertEquals(Pick(PickType.SPOT, 0), c.picked)
        c.mapTap(LngLat(7.5, 46.5))
        assertNull(c.picked)
        c.pick(Pick(PickType.LIFT, 0))
        val lines = mapLinesFor(c.area, false, emptyList(), 0, c.picked, null, false, false)
        // the area's runs and lift, and the lift again in the highlight colour
        assertEquals(c.area!!.tracks.size + 1 + 1, lines.size)
        assertEquals(SportsColors.HIGHLIGHT, lines.last().color)
        assertEquals(listOf("open"), lines.mapNotNull { it.lift })
    }

    @Test
    fun speedsAreKeptAndReadBack() {
        val store = SportsStore(null)
        assertEquals(25.0, store.skiKmh(), 0.0)
        store.setSkiKmh(40.0)
        assertEquals(40.0, store.skiKmh(), 0.0)
        assertEquals(1, store.bikePreset())
        store.setBikePreset(2)
        assertEquals(2, store.bikePreset())
        assertFalse(store.liftStatus())
        store.setLiftStatus(true)
        assertTrue(store.liftStatus())
    }

    @Test
    fun routeLinesDrawTheOthersGreyAndTheChosenInItsColours() {
        val area = parseArea(Sport.SKI, AREA)!!
        val options = SkiRouter.options(area, LngLat(7.0, 46.01), LngLat(7.0, 46.0), 25.0)
        assertEquals(2, options.size)
        val lines = routeLines(Sport.SKI, options, 1, false)
        assertEquals(SportsColors.ROUTE_OTHER, lines.first().color)
        assertTrue(lines.drop(1).any { it.color == SportsColors.grade(Sport.SKI, 2, false) })
        assertTrue(lines.drop(1).none { it.color == SportsColors.ROUTE_OTHER })
        assertNotNull(boxOfLines(lines))
    }
}
