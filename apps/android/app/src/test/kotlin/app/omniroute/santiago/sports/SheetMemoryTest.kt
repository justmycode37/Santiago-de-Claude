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
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

private const val M_LIST = """[{"id":"testhorn","n":"Testhorn/Nebenhorn","b":[6.99,45.99,7.02,46.02]}]"""
private const val M_AREA =
    """{"n":"Testhorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Testhorn-Express","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "pistes":[{"n":"Blue 1","r":"1","d":"easy","c":[[7.0,46.01],[7.01,46.005],[7.0,46.0002]]},{"n":"Red 2","r":"2","d":"intermediate","c":[[7.0,46.01],[7.0,46.0002]]}],
 "places":[{"n":"Hütte","k":"restaurant","c":[7.0,46.0052]}]}"""

class SheetMemoryTest {
    @get:Rule val rules = SharedRules.use()

    private val files = mapOf("ski/areas.json" to M_LIST, "ski/testhorn.json" to M_AREA)
    private val reads = ArrayList<String>()
    private val repo =
        SportsRepository(
            SportsSource { path ->
                synchronized(reads) { reads.add(path) }
                files[path]
            },
        )
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val top = Endpoint("Top", LngLat(7.0, 46.01))
    private val bottom = Endpoint("Bottom", LngLat(7.0, 46.0))

    private fun controller() = SportsController(Sport.SKI, repo, SportsStore(null), scope, null)

    private fun until(what: String, cond: () -> Boolean) = runBlocking {
        withTimeout(5000) { while (!cond()) delay(5) }
    }

    private fun readsOfArea() = synchronized(reads) { reads.count { it == "ski/testhorn.json" } }

    @Test
    fun anInferredResortStaysOffLiftRadarOnSelectionAndReturn() {
        val store = SportsStore(null).apply { setLiftStatus(true) }
        val reads = java.util.concurrent.atomic.AtomicInteger()
        val radar =
            LiftRadar(
                JsonFetcher {
                    reads.incrementAndGet()
                    null
                },
            )
        fun sheet() = SportsController(Sport.SKI, repo, store, scope, radar)
        val c = sheet()
        until("index") { c.indexState == Load.READY }
        val trip = SportsTripRequest(1, false, "testhorn", top.at, "Top", bottom.at, "Base", true)
        assertTrue(c.openTrip(trip))
        until("route") { c.options.isNotEmpty() }
        val back = sheet()
        back.restore(c.snapshot())
        until("area") { back.indexState == Load.READY && back.area != null }
        assertFalse(back.liftStatusOn)
        runBlocking { back.checkDayLifts(back.open!!, back.area!!) }
        assertEquals(0, reads.get())
        assertTrue(back.openTrip(trip.copy(publicTrip = true)))
        until("public resort") { reads.get() > 0 }
        assertTrue(back.liftStatusOn)
    }

    @Test
    fun backFromTravelKeepsSkiDayThenReturnsToTheSameArea() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas.single())
        until("area") { c.area != null }
        c.tab = AreaTab.LIFTS
        c.skiDay = SkiDayDraft(java.time.LocalDate.of(2027, 1, 3), java.time.LocalTime.of(10, 15), null, selected = 0)
        val back = controller()
        back.restore(c.snapshot())
        assertEquals(c.skiDay, back.skiDay)
        assertTrue(back.back())
        assertNull(back.skiDay)
        assertEquals(AreaTab.LIFTS, back.tab)
        assertEquals("testhorn", back.open?.id)
        assertTrue(back.back())
        assertNull(back.open)
    }

    /**
     * An area open with a filter, a run picked, a route from the top to the bottom and its second alternative chosen.
     */
    private fun planned(): SportsController {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until("area") { c.area != null }
        c.tab = AreaTab.LIFTS
        c.grades = setOf(2)
        c.inQuery = "red"
        c.query = "test"
        c.pick(Pick(PickType.TRACK, 1))
        c.beginRoute(to = bottom, from = top)
        until("options") { !c.computing && c.options.size == 2 }
        c.choose(1)
        return c
    }

    @Test
    fun theAreaFiltersPickRouteAndAlternativeComeBack() {
        val c = planned()
        val box = c.fit!!.box
        val memory = SportsSheetMemory()
        memory.saved = c.snapshot()
        c.closeArea()
        val before = readsOfArea()

        val back = controller()
        back.restore(memory.take(Sport.SKI)!!)
        assertEquals("testhorn", back.open!!.id)
        assertEquals(AreaTab.LIFTS, back.tab)
        assertEquals(setOf(2), back.grades)
        assertEquals("red", back.inQuery)
        assertEquals("test", back.query)
        assertEquals(Pick(PickType.TRACK, 1), back.picked)
        assertTrue(back.planning)
        assertEquals("Top", back.start!!.title)
        assertEquals("Bottom", back.end!!.title)
        assertEquals(2, back.options.size)
        assertEquals(1, back.chosen)
        // the map is moved to the same box again, the area is not read again
        assertEquals(box, back.fit!!.box)
        until("area") { back.area != null && back.areaState == Load.READY }
        assertEquals(before, readsOfArea())
        assertFalse(back.computing)
        assertEquals(1, back.chosen)
    }

    @Test
    fun routesWorkedOutAgainKeepTheChosenAlternativeUntilYouChangeTheRoute() {
        val c = planned()
        // left while still working the routes out: none kept
        val snap = c.snapshot().copy(options = emptyList())
        c.closeArea()
        val back = controller()
        back.restore(snap)
        until("again") { !back.computing && back.options.size == 2 }
        assertEquals(1, back.chosen)
        // your own change starts from the quickest again
        back.swap()
        until("swapped") { !back.computing && back.start!!.title == "Bottom" }
        assertEquals(0, back.chosen)
    }

    @Test
    fun aStartAtYourPositionIsTakenFromYourNextFixNotKept() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until("area") { c.area != null }
        c.updateUser(LngLat(7.0, 46.01))
        c.beginRoute(to = bottom)
        assertTrue(c.start!!.you)
        until("options") { !c.computing && c.options.size == 2 }
        c.choose(1)
        val snap = c.snapshot()
        assertNull(snap.start)
        assertEquals(Side.START, snap.positionSide)
        assertNull(snap.lastFit)
        assertTrue(snap.options.isEmpty())
        c.closeArea()

        val back = controller()
        back.restore(snap)
        assertNull(back.start)
        assertEquals(Side.START, back.picking)
        until("area") { back.area != null }
        back.updateUser(LngLat(7.0, 46.01))
        assertTrue(back.start!!.you)
        assertEquals(LngLat(7.0, 46.01), back.start!!.at)
        until("options") { !back.computing && back.options.size == 2 }
        assertEquals(1, back.chosen)
    }

    @Test
    fun aSwappedPositionUsesANewFixAtTheEndAndNeverReplacesAManualPick() {
        val c = planned()
        c.updateUser(top.at)
        c.setEndpoint(Side.START, c.yourPosition())
        c.swap()
        assertTrue(c.end!!.you)
        val snap = c.snapshot()
        assertEquals(Side.END, snap.positionSide)
        assertEquals(bottom, snap.start)
        assertNull(snap.end)
        assertNull(snap.lastFit)
        assertTrue(snap.options.isEmpty())
        c.closeArea()

        val back = controller()
        back.restore(snap)
        assertEquals(Side.END, back.picking)
        back.updateUser(LngLat(8.0, 47.0))
        assertNull(back.end)
        val fresh = LngLat(7.0, 46.0095)
        back.updateUser(fresh)
        assertEquals(fresh, back.end!!.at)
        assertEquals(bottom, back.start)
        back.closeArea()

        val manual = controller()
        manual.restore(snap)
        manual.setEndpoint(Side.END, top)
        manual.updateUser(fresh)
        assertEquals(top, manual.end)
        manual.closeArea()
    }

    @Test
    fun anotherSportOrNothingKeptRestoresNothing() {
        val memory = SportsSheetMemory()
        assertNull(memory.take(Sport.SKI))
        val c = planned()
        memory.saved = c.snapshot()
        assertNull(memory.take(Sport.BIKE))
        val bike = SportsController(Sport.BIKE, repo, SportsStore(null), scope, null)
        bike.restore(memory.saved!!)
        assertNull(bike.open)
        assertFalse(bike.planning)
    }

    @Test
    fun aDifferentTripStillOpensOverWhatCameBack() {
        val c = planned()
        val snap = c.snapshot()
        c.closeArea()
        val back = controller()
        until("index") { back.indexState == Load.READY }
        back.restore(snap)
        until("area") { back.area != null }
        val trip =
            SportsTripRequest(
                SportsTripRequest.nextId(),
                false,
                "testhorn",
                LngLat(7.0, 46.01),
                "From",
                LngLat(7.0, 46.0),
                "To",
                downOnly = false,
            )
        assertTrue(back.openTrip(trip))
        assertEquals("From", back.start!!.title)
        assertEquals("To", back.end!!.title)
        assertNull(back.picked)
        until("options") { !back.computing && back.options.isNotEmpty() }
        assertEquals(0, back.chosen)
    }

    @Test
    fun leavingAnAreaIsKeptAsNoAreaButTheSearch() {
        val c = controller()
        until("index") { c.indexState == Load.READY }
        c.query = "horn"
        val snap = c.snapshot()
        val back = controller()
        back.restore(snap)
        assertEquals("horn", back.query)
        assertNull(back.open)
        assertFalse(back.planning)
    }
}
