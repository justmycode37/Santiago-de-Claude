package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What this host decides itself: what it asks the engine for, and what it says about it. */
class MapEngineHostTest {
    private val bern = coord(46.948, 7.4474)

    @Test
    fun aPlaceIsGoneToAsSuitsTheWayAndOnlyRevealedIfThatIsAll() {
        val there = MapCamera(1, target = bern, zoom = 16.0)
        assertEquals(MapWay.SUITS, there.way)
        assertEquals(MapEngineLook(7.4474, 46.948, 16.0), there.look)
        assertEquals(MapWay.REVEALS, there.copy(revealOnly = true).way)
        assertEquals(MapWay.AT_ONCE, there.copy(animate = false).way)
        assertEquals(MapWay.GLIDES, MapCamera(2, fit = true).way)
    }

    @Test
    fun aZoomOrATiltAloneLeavesTheRestAsItIs() {
        val nearer = MapCamera(1, zoom = 17.0)
        assertEquals(MapEngineLook(zoom = 17.0), nearer.look)
        assertNull(nearer.tilted)
        val tilted = MapCamera(2, tilt = 80.0)
        assertEquals(60.0, tilted.look.pitch, 0.0)
        assertEquals(true, tilted.tilted)
        assertEquals(false, MapCamera(3, tilt = 0.0).tilted)
    }

    private val said = ArrayList<MapReadiness.Says>()
    private val readiness = MapReadiness(said::add)

    @Test
    fun theMapIsReadyOnceAllOfItIsThere() {
        readiness.engine(MapState.DRAWS)
        assertTrue(said.isEmpty())
        readiness.engine(MapState.WHOLE)
        readiness.engine(MapState.DRAWS)
        readiness.engine(MapState.WHOLE)
        assertEquals(listOf(MapReadiness.Says.READY), said)
    }

    @Test
    fun anEngineThatFailsIsSaid() {
        readiness.engine(MapState.FAILED)
        readiness.engine(MapState.WHOLE)
        assertEquals(listOf(MapReadiness.Says.NO_MAP, MapReadiness.Says.READY), said)
    }

    @Test
    fun missingFilesAreSaidAfterAWhileButNotOnceTheMapWasReady() {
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
        readiness.engine(MapState.WHOLE)
        readiness.engine(MapState.LOST)
        readiness.engine(MapState.DRAWS)
        assertEquals(listOf(MapReadiness.Says.READY), said)
    }
}
