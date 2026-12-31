package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What this host decides itself: what it asks the engine for, and what it says about it. */
class MapEngineHostTest {
    private val insets = intArrayOf(96, 420, 252, 1080)
    private val bern = coord(46.948, 7.4474)
    private val fitted = MapEngineLook(7.5, 47.0, 12.0, 0.0, 0.0)
    private val asked = ArrayList<Pair<Double, Double>>()

    private fun plan(command: MapCamera, vararg area: Coord): CameraPlan? =
        cameraPlan(command, Bounds().apply { area.forEach(::add) }, insets) { _, nearest, bearing ->
            asked.add(nearest to bearing)
            fitted
        }

    @Test
    fun aPlaceIsGoneToAsSuitsTheWayAndOnlyRevealedIfThatIsAll() {
        val there = checkNotNull(plan(MapCamera(1, target = bern, zoom = 16.0)))
        assertEquals(MapWay.SUITS, there.way)
        assertEquals(MapEngineLook(7.4474, 46.948, 16.0), there.to)
        assertArrayEquals(insets, there.covered)
        assertEquals(MapWay.REVEALS, plan(MapCamera(2, target = bern, revealOnly = true))?.way)
        assertEquals(MapWay.AT_ONCE, plan(MapCamera(3, target = bern, animate = false))?.way)
    }

    @Test
    fun aZoomOrATurnAloneLeavesTheRestAndTheInsetsAsTheyAre() {
        val nearer = checkNotNull(plan(MapCamera(1, zoom = 17.0)))
        assertEquals(MapEngineLook(zoom = 17.0), nearer.to)
        assertNull(nearer.covered)
        assertNull(nearer.tilted)
        val tilted = checkNotNull(plan(MapCamera(2, tilt = 80.0)))
        assertEquals(60.0, tilted.to.pitch, 0.0)
        assertEquals(true, tilted.tilted)
        assertEquals(false, plan(MapCamera(3, tilt = 0.0))?.tilted)
    }

    @Test
    fun aFitIsTheEnginesAndASinglePlaceIsNoFit() {
        val route = checkNotNull(plan(MapCamera(1, fit = true), bern, coord(47.1, 7.6)))
        assertEquals(fitted, route.to)
        assertNull(route.covered)
        assertEquals(MapWay.GLIDES, route.way)
        assertEquals(FIT_SECONDS, route.seconds, 0.0)
        plan(MapCamera(2, fit = true, searchPoints = listOf(bern)), bern, coord(47.1, 7.6))
        assertEquals(listOf(18.0 to 0.0, 16.0 to 0.0), asked)

        val single = checkNotNull(plan(MapCamera(3, fit = true), bern))
        assertEquals(16.2, single.to.zoom, 0.0)
        assertArrayEquals(insets, single.covered)
        assertEquals(2, asked.size)
        assertNull(plan(MapCamera(4, fit = true)))
    }

    private val said = ArrayList<MapReadiness.Says>()
    private val readiness = MapReadiness(said::add)

    @Test
    fun theMapIsReadyOnlyWithItsGroundAndItsOverlay() {
        readiness.overlay(true)
        readiness.engine(MapState.DRAWS)
        assertTrue(said.isEmpty())
        readiness.engine(MapState.WHOLE)
        readiness.engine(MapState.DRAWS)
        readiness.engine(MapState.WHOLE)
        assertEquals(listOf(MapReadiness.Says.READY), said)
    }

    @Test
    fun anEngineThatFailsIsSaidThoughTheOverlayIsThere() {
        readiness.overlay(true)
        readiness.engine(MapState.FAILED)
        readiness.engine(MapState.WHOLE)
        assertEquals(listOf(MapReadiness.Says.NO_MAP, MapReadiness.Says.READY), said)
    }

    @Test
    fun missingFilesAreSaidAfterAWhileButNotOnceTheMapWasReady() {
        readiness.overlay(true)
        readiness.engine(MapState.HELD_UP)
        readiness.late()
        readiness.late()
        assertEquals(listOf(MapReadiness.Says.NO_FILES), said)
        readiness.engine(MapState.WHOLE)
        readiness.engine(MapState.HELD_UP)
        readiness.late()
        assertEquals(listOf(MapReadiness.Says.NO_FILES, MapReadiness.Says.READY), said)
    }

    @Test
    fun aLostChipIsNoFailureAsTheEngineBeginsAgain() {
        readiness.overlay(true)
        readiness.engine(MapState.WHOLE)
        readiness.engine(MapState.LOST)
        readiness.engine(MapState.DRAWS)
        assertEquals(listOf(MapReadiness.Says.READY), said)
    }
}
