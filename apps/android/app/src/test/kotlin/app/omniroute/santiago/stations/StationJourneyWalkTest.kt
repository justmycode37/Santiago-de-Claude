package app.omniroute.santiago.stations

import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.transfers.encodePath
import app.omniroute.santiago.transfers.layoutWalk
import app.omniroute.santiago.transfers.walkAt
import kante.v1.Coord
import kante.v1.Floor
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The journey's walk in a real station that has a layout only (Basel St. Johann). */
class StationJourneyWalkTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val uic = "8500016"
    private val station =
        StationScript.layout(java.io.File("../../../data/stations3d/layouts/85000.json").readText(), uic)
    private val middle = station.model.bbox.let { (w, s, e, n) -> XY((w + e) / 2, (s + n) / 2) }

    private fun at(x: Double, y: Double): Coord {
        val (lat, lon) = station.model.toLatLng(XY(middle.x + x, middle.y + y))
        return coord(lat, lon)
    }

    /** From 3 km away over the flat, up some stairs, then along the platform. */
    private fun way(change: Walk.Builder.() -> Unit = {}) =
        walk(60, 240, WalkKind.WALK_KIND_ACCESS) {
            val points = listOf(at(3000.0, 0.0), at(20.0, 0.0), at(10.0, 0.0), at(0.0, 0.0))
            setGeometry(encodePath(points))
            addAllLevels(listOf(0f, 0f, 1f, 1f).map { Floor.newBuilder().setLevel(it).build() })
            for ((i, step) in
                listOf(
                        WalkStepKind.WALK_STEP_KIND_DEPART to "Walk along the road",
                        WalkStepKind.WALK_STEP_KIND_STAIRS_UP to "Take the stairs up",
                        WalkStepKind.WALK_STEP_KIND_WALK to "Walk to the platform",
                    )
                    .withIndex()) addSteps(
                WalkStep.newBuilder().setKind(step.first).setText(step.second).setFrom(i).setTo(i + 1),
            )
            addSteps(WalkStep.newBuilder().setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE).setFrom(3).setTo(3))
            change()
        }

    @Test
    fun theWalkIsDrawnWhereItLiesInTheLayoutWithItsOwnDirections() {
        val r = station.route(StationJourneyWalk(listOf(way().walk), boarding = true), "1")!!
        assertEquals(
            listOf("Walk along the road", "Take the stairs up", "Walk to the platform"),
            r.steps.dropLast(1).map { it.text },
        )
        assertEquals(StationRouter.StepKind.STAIRS, r.steps[1].kind)
        assertEquals(StationRouter.StepKind.ARRIVE, r.steps.last().kind)
        assertEquals(1.0, r.points.last().level, 0.0)
        assertTrue(r.points.last().let { kotlin.math.hypot(it.x - middle.x, it.y - middle.y) } < 0.1)
        assertTrue("only the part in the station", r.points.first().x - middle.x < 2000)
        assertEquals(r.points.size, r.dists.size)
        assertEquals(r.points.size - 1, r.edges.size)
        // The 3D view can go along it.
        assertTrue(StationPlayClock(StationWalk.through(station.model, r), false).total > 0)
    }

    @Test
    fun straightLinesAreNoWays() {
        fun route(change: Walk.Builder.() -> Unit) =
            station.route(StationJourneyWalk(listOf(way(change).walk), boarding = true), "1")
        assertNull(route { setApproximate(true) })
        assertNull(route { setApproxStart(3) })
        val known = route { setApproxStart(1) }!!
        assertEquals("Take the stairs up", known.steps.first().text)
        assertNull(station.route(StationJourneyWalk(emptyList(), boarding = true), "1"))
    }

    @Test
    fun theViewShowsTheWalkOrTheLayoutAlone() = runBlocking {
        fun state(walk: StationJourneyWalk?) =
            StationViewState(
                uic,
                CoroutineScope(Dispatchers.Unconfined + Job(coroutineContext.job)),
                null,
                StationPoint.Platform("1", uic),
                StationRouter.Prefs(),
                journeyWalk = walk,
            )
        suspend fun shown(walk: StationJourneyWalk?): StationViewState {
            val s = state(walk)
            s.loaded = station
            s.computeRoute()
            while (s.routing) kotlinx.coroutines.delay(5)
            return s
        }
        assertNotNull(shown(StationJourneyWalk(listOf(way().walk), boarding = true)).route)
        for (none in listOf(null, StationJourneyWalk(emptyList(), boarding = true))) {
            val s = shown(none)
            assertNull(s.route)
            assertNull(s.routeError)
        }
        coroutineContext.job.children.forEach { it.cancel() }
    }

    @Test
    fun aWalkToATrainIsOfferedWhereTheStationHasALayoutOnly() {
        fun quay(station: String) =
            Quay.newBuilder().setStationId(station).setId("$station-1").setLabel("1").setPos(at(0.0, 0.0)).build()
        fun part(name: String, from: String, to: String, mode: Mode) =
            ride(name, 300, 900) {
                setLine(Line.newBuilder(line).setMode(mode))
                setFrom(this.from.toBuilder().setQuay(quay(from)))
                setTo(this.to.toBuilder().setQuay(quay(to)))
            }
        val index = StationCatalog.Index(mapOf("8507000" to "bern"), setOf("bern"), setOf(uic, "8507000"), "layouts-1")
        val walk = way()
        fun offered(vararg legs: kante.v1.Leg): Triple<String, Boolean, Int>? {
            val parts = trip("trip", *legs).parts()
            val rides = parts.filterIsInstance<app.omniroute.santiago.journeys.Part.Ride>()
            val foot = parts.indexOfFirst { it is app.omniroute.santiago.journeys.Part.Foot }
            val after = rides.firstOrNull { parts.indexOf(it) > foot }
            val before = rides.lastOrNull { parts.indexOf(it) < foot }
            return layoutWalk(index, before, after, listOf(walk.walk))?.let {
                Triple(it.quay.stationId, it.walk.boarding, it.walk.walks.size)
            }
        }
        val rail = Mode.MODE_RAIL
        assertEquals(Triple(uic, true, 1), offered(walk, part("a", uic, "8507000", rail)))
        assertEquals(Triple(uic, false, 1), offered(part("a", "8507000", uic, rail), walk))
        // The train that leaves goes first. A bus does not stop at the tracks, and a model has ways of its own.
        assertEquals(
            Triple(uic, true, 1),
            offered(part("a", "8507000", uic, rail), walk, part("b", uic, "8507000", rail)),
        )
        assertNull(offered(walk, part("a", uic, "8507000", Mode.MODE_BUS)))
        assertNull(offered(walk, part("a", "8507000", uic, rail)))

        val parts = trip("trip", walk, part("a", uic, "8507000", rail)).parts()
        assertEquals(StationJourneyWalk(listOf(walk.walk), true), parts.walkAt(quay(uic)))
        assertNull(parts.walkAt(quay("8507000")))
    }
}
