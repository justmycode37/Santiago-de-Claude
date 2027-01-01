package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

private const val UI_LIST = """[{"id":"testhorn","n":"Testhorn/Nebenhorn","b":[6.99,45.99,7.02,46.02]}]"""
private const val UI_AREA =
    """{"n":"Testhorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Testhorn-Express","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "pistes":[{"n":"Blue 1","r":"1","d":"easy","c":[[7.0,46.01],[7.01,46.005],[7.0,46.0002]]},{"n":"Red 2","r":"2","d":"intermediate","c":[[7.0,46.01],[7.0,46.0002]]}],
 "places":[{"n":"Hütte","k":"restaurant","c":[7.0,46.0052]}]}"""

class SportsUiParityTest {
    @get:Rule val rules = SharedRules.use()

    private val files = mapOf("ski/areas.json" to UI_LIST, "ski/testhorn.json" to UI_AREA)
    private val repo = SportsRepository(SportsSource { files[it] })
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val top = Endpoint("Top", LngLat(7.0, 46.01))
    private val bottom = Endpoint("Bottom", LngLat(7.0, 46.0))

    private fun controller() = SportsController(Sport.SKI, repo, SportsStore(null), scope, null)

    private fun until(cond: () -> Boolean) = runBlocking {
        withTimeout(5000) { while (!cond()) delay(5) }
    }

    @Test
    fun mapTapPicksAlternativeRouteWithoutJumpingCameraOrBreakingSharedStretches() {
        val c = controller()
        until { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until { c.area != null }
        c.beginRoute(to = bottom, from = top)
        until { !c.computing && c.options.size == 2 }
        assertEquals(0, c.chosen)
        val fitBefore = c.fit!!.id

        // Tapping the shared top vertex keeps the currently chosen route (margin tie-breaker).
        c.mapTap(LngLat(7.0, 46.01))
        assertEquals(0, c.chosen)

        // Tapping directly on the Red 2 straight line switches from Blue 1 (0) to Red 2 (1) without refitting camera.
        c.mapTap(LngLat(7.0, 46.005))
        assertEquals(1, c.chosen)
        assertEquals(fitBefore, c.fit!!.id)

        // Tapping directly on the Blue 1 bend switches back to Blue 1 (0).
        c.mapTap(LngLat(7.01, 46.005))
        assertEquals(0, c.chosen)

        // Tapping far from all routes leaves chosen unchanged.
        c.mapTap(LngLat(7.5, 46.5))
        assertEquals(0, c.chosen)
    }

    @Test
    fun mapTapStillSetsEndpointWhenPickingModeIsActive() {
        val c = controller()
        until { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until { c.area != null }
        c.beginRoute(to = bottom, from = top)
        until { !c.computing && c.options.size == 2 }
        c.beginPicking(Side.END)
        c.mapTap(LngLat(7.0, 46.0052))
        assertNull(c.picking)
        assertEquals("Hütte", c.end!!.title)
    }

    @Test
    fun speedChangeKeepsChosenDifficultyWhileSwapResetsToFirst() = runBlocking {
        withTimeout(5000) {
            val readingMaps = kotlinx.coroutines.CompletableDeferred<Unit>()
            val finishMaps = kotlinx.coroutines.CompletableDeferred<Unit>()
            val source = SportsSource { path ->
                if (path == "ski/maps.json") {
                    readingMaps.complete(Unit)
                    finishMaps.await()
                }
                files[path]
            }
            val c = SportsController(Sport.SKI, SportsRepository(source), SportsStore(null), this, null)
            val jobs = coroutineContext.job
            jobs.children.toList().joinAll()
            assertEquals(Load.READY, c.indexState)
            c.openArea(c.areas[0])
            readingMaps.await()
            assertNotNull(c.area)
            val areaLoad = jobs.children.single()
            suspend fun awaitRoute() {
                jobs.children.filter { it !== areaLoad }.toList().joinAll()
                assertFalse(c.computing)
            }

            c.beginRoute(to = bottom, from = top)
            awaitRoute()
            assertEquals(2, c.options.size)
            c.choose(1)
            val pickedHardest = c.options[1].hardest
            val fitIdBeforeSpeed = c.fit!!.id
            val priorTime = c.options[1].s

            c.setSkiSpeed(30.0)
            awaitRoute()
            assertEquals(2, c.options.size)
            assertTrue(c.options[1].s in 0.0..<priorTime)
            assertEquals(pickedHardest, c.options[c.chosen].hardest)
            assertEquals(fitIdBeforeSpeed, c.fit!!.id)

            // Loading the list of piste maps must not replace the route the skier chose.
            finishMaps.complete(Unit)
            areaLoad.join()
            awaitRoute()
            assertEquals(fitIdBeforeSpeed, c.fit!!.id)
            assertEquals(pickedHardest, c.options[c.chosen].hardest)

            c.swap()
            awaitRoute()
            assertEquals("Bottom", c.start?.title)
            assertEquals(0, c.chosen)
        }
    }

    @Test
    fun lateLiftClosureKeepsTheChosenRunButBlocksTheReturnTrip() = runBlocking {
        withTimeout(5000) {
            val requested = kotlinx.coroutines.CompletableDeferred<Unit>()
            val release = kotlinx.coroutines.CompletableDeferred<Unit>()
            val radar =
                LiftRadar(
                    JsonFetcher { url ->
                        when {
                            url.endsWith("/index.json") -> {
                                requested.complete(Unit)
                                release.await()
                                MiniJson.parse(
                                    """{"resorts":[{"id":"t","country":"ch","name":"Testhorn","linked_area":"testhorn","location":{"lat":46.005,"lon":7.005}}]}""",
                                )
                            }
                            url.endsWith("/ch/t.json") -> MiniJson.parse("""{"details":"d/t.json"}""")
                            else ->
                                MiniJson.parse(
                                    """{"updated_at":"${java.time.Instant.now()}","lifts":[{"name":"Testhorn-Express","type":"drag_lift","status":"closed"}]}""",
                                )
                        }
                    },
                )
            val store = SportsStore(null).apply { setLiftStatus(true) }
            // This lift only goes uphill. Both downhill runs are offered regardless of the time of day.
            val area = UI_AREA.replace("gondola", "drag_lift")
            val local = SportsRepository(SportsSource { if (it == "ski/testhorn.json") area else files[it] })
            val c = SportsController(Sport.SKI, local, store, this, radar)
            val jobs = coroutineContext.job
            jobs.children.toList().joinAll()
            c.openArea(c.areas.single())
            requested.await()
            val statusJob = jobs.children.single()
            c.beginRoute(to = bottom, from = top)
            jobs.children.filter { it !== statusJob }.toList().joinAll()
            assertEquals(2, c.options.size)
            c.choose(1)
            val fit = c.fit!!.id
            val chosen = c.options[1].points

            release.complete(Unit)
            statusJob.join()
            jobs.children.toList().joinAll()
            assertEquals(listOf(false), c.status?.open)
            assertEquals(chosen, c.options[c.chosen].points)
            assertEquals(fit, c.fit!!.id)

            c.swap()
            jobs.children.toList().joinAll()
            assertTrue(c.options.isEmpty())
        }
    }

    @Test
    fun aTapDuringRecalculationUsesTheLatestSelection() = runBlocking {
        withTimeout(5000) {
            val area = UI_AREA.replace("gondola", "drag_lift")
            val local = SportsRepository(SportsSource { if (it == "ski/testhorn.json") area else files[it] })
            val store = SportsStore(null).apply { setLiftStatus(true) }
            val c = SportsController(Sport.SKI, local, store, this, null)
            val jobs = coroutineContext.job
            jobs.children.toList().joinAll()
            c.openArea(c.areas.single())
            jobs.children.toList().joinAll()
            c.beginRoute(to = bottom, from = top)
            jobs.children.toList().joinAll()
            assertEquals(2, c.options.size)
            assertEquals(0, c.chosen)
            c.setLiftStatus(false)
            assertTrue(c.computing)
            c.choose(1)
            val red = c.options[c.chosen].points
            jobs.children.toList().joinAll()
            assertEquals(1, c.chosen)
            assertEquals(red, c.options[c.chosen].points)
        }
    }

    @Test
    fun slowerSpeedFallsBackToTheRemainingRouteIfTheChosenRedRunIsNoLongerOffered() {
        val c = controller()
        until { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until { c.area != null }
        c.beginRoute(to = bottom, from = top)
        until { !c.computing }
        assertEquals(2, c.options.size)
        c.choose(1)
        // At this speed the red run saves less than a minute over the gondola.
        // The router intentionally omits a harder alternative for such a small gain.
        c.setSkiSpeed(15.0)
        until { !c.computing }
        assertEquals(1, c.options.size)
        assertEquals(0, c.chosen)
        assertEquals(LegKind.LIFT, c.options.single().legs.first().kind)
    }

    @Test
    fun stepsDisclosureStateSurvivesSnapshotAndRestore() {
        val c = controller()
        until { c.indexState == Load.READY }
        c.openArea(c.areas[0])
        until { c.area != null }
        c.beginRoute(to = bottom, from = top)
        until { !c.computing && c.options.size == 2 }
        c.choose(1)
        c.stepsOpen = true

        val memory = SportsSheetMemory()
        memory.saved = c.snapshot()
        c.closeArea()
        assertFalse(c.stepsOpen)

        val restored = controller()
        restored.restore(memory.take(Sport.SKI)!!)
        assertTrue(restored.stepsOpen)
        assertEquals(1, restored.chosen)
    }

    @Test
    fun dotStylesKindsAndVisibleLegsMatchWebRules() {
        assertEquals(SportsDotStyle.CIRCLE, dotStyleForTrack(Sport.SKI, 3))
        assertEquals(SportsDotStyle.CIRCLE, dotStyleForTrack(Sport.BIKE, 3))
        assertEquals(SportsDotStyle.DIAMOND, dotStyleForTrack(Sport.BIKE, 4))
        assertEquals(SportsDotStyle.DIAMOND, dotStyleForTrack(Sport.BIKE, 5))

        val s4Leg =
            Leg(
                LegKind.TRACK,
                "Steep",
                "4",
                4,
                500.0,
                120.0,
                0.0,
                120.0,
                mutableListOf(LngLat(7.0, 46.01), LngLat(7.0, 46.0)),
            )
        val shortWalk =
            Leg(
                LegKind.WALK,
                "",
                null,
                -1,
                35.0,
                35.0,
                0.0,
                0.0,
                mutableListOf(LngLat(7.0, 46.0), LngLat(7.0002, 46.0)),
            )
        val liftLeg =
            Leg(
                LegKind.LIFT,
                "Gondola",
                "gondola",
                -1,
                800.0,
                200.0,
                0.0,
                0.0,
                mutableListOf(LngLat(7.0, 46.0), LngLat(7.0, 46.01)),
            )

        val s4Route = Route(155.0, 535.0, 0.0, 120.0, listOf(shortWalk, s4Leg), 4)
        assertEquals("#c99bf5" to SportsDotStyle.DIAMOND, routeDotSpec(Sport.BIKE, s4Route, dark = true))
        assertEquals("#6b21a8" to SportsDotStyle.DIAMOND, routeDotSpec(Sport.BIKE, s4Route, dark = false))
        assertEquals(listOf(s4Leg), routeVisibleLegs(s4Route))

        val liftOnlyRoute = Route(200.0, 800.0, 0.0, 0.0, listOf(liftLeg), -1)
        assertEquals(
            SportsColors.lift(false) to SportsDotStyle.LIFT,
            routeDotSpec(Sport.SKI, liftOnlyRoute, dark = false),
        )
        assertEquals("By lift", routeKindKey(Sport.SKI, liftOnlyRoute))

        val walkOnlyRoute = Route(35.0, 35.0, 0.0, 0.0, listOf(shortWalk), -1)
        assertEquals(SportsColors.other() to SportsDotStyle.WALK, routeDotSpec(Sport.SKI, walkOnlyRoute, dark = false))
        assertEquals("On foot", routeKindKey(Sport.SKI, walkOnlyRoute))
        assertEquals(listOf(shortWalk), routeVisibleLegs(walkOnlyRoute))
    }

    @Test
    fun viewTransitionsAreDirectionalAndDisabledUnderReducedMotion() {
        assertEquals(SportsViewTransition.FORWARD, sportsViewTransition(SportsView.AREAS, SportsView.AREA, false))
        assertEquals(SportsViewTransition.FORWARD, sportsViewTransition(SportsView.AREA, SportsView.ROUTE, false))
        assertEquals(SportsViewTransition.BACK, sportsViewTransition(SportsView.ROUTE, SportsView.AREA, false))
        assertEquals(SportsViewTransition.BACK, sportsViewTransition(SportsView.AREA, SportsView.AREAS, false))
        assertEquals(SportsViewTransition.NONE, sportsViewTransition(SportsView.ROUTE, SportsView.ROUTE, false))
        assertEquals(SportsViewTransition.NONE, sportsViewTransition(SportsView.AREAS, SportsView.ROUTE, true))
        assertEquals(SportsViewTransition.NONE, sportsViewTransition(SportsView.ROUTE, SportsView.AREAS, true))
    }

    @Test
    fun routeLinesUseWebDarkUnselectedColorAndPreserveLightParity() {
        val area = parseArea(Sport.SKI, UI_AREA)!!
        val options = SkiRouter.options(area, LngLat(7.0, 46.01), LngLat(7.0, 46.0), 25.0)
        assertEquals(2, options.size)
        val light = routeLines(Sport.SKI, options, 1, dark = false)
        val dark = routeLines(Sport.SKI, options, 1, dark = true)
        assertEquals(SportsColors.ROUTE_OTHER, light.first().color)
        assertEquals("#8e8e93", dark.first().color)
        assertNotNull(routeOptionAtTap(options, chosen = 1, lon = 7.01, lat = 46.005))
        assertEquals(0, routeOptionAtTap(options, chosen = 1, lon = 7.01, lat = 46.005))
    }
}
