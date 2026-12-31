package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.metres
import kante.v1.BBox
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

class VehicleViewportTest {
    @get:Rule val rules = SharedRules.use()

    private fun box(latitude: Double = 46.95, radius: Double = 250.0) = vehicleWindow(coord(latitude, 7.44), radius)

    @Test
    fun aRunOfOneSecondFixesKeepsOneStreamUntilTheMapOutrunsIt() {
        val state = VehicleViewport()
        val first = requireNotNull(state.cover(box()))
        for (i in 0..20) {
            val view = box(46.95 + i * 0.00004)
            val subscribed = requireNotNull(state.cover(view))
            assertSame(first, subscribed)
            assertTrue(subscribed.contains(view.southWest) && subscribed.contains(view.northEast))
        }
        val far = box(46.953)
        val next = requireNotNull(state.cover(far))
        assertNotEquals(first, next)
        assertTrue(next.contains(far.southWest) && next.contains(far.northEast))
    }

    @Test
    fun zoomInReleasesWideFeedAndNullClearsTheActiveBox() {
        val state = VehicleViewport()
        val region = state.cover(box(radius = 10_000.0))
        val street = state.cover(box())
        assertNotEquals(region, street)
        assertNull(state.cover(null))
        assertNotSame(street, state.cover(box()))
        assertNull(state.cover(BBox.getDefaultInstance()))
    }

    @Test
    fun paddingNeverBreaksAValidRequestAtTheDiagonalLimit() {
        val state = VehicleViewport()
        val nearLimit = box(radius = 41_800.0)
        assertTrue(metres(nearLimit.southWest, nearLimit.northEast) <= VehicleViewport.MAX_M)
        assertEquals(nearLimit, state.cover(nearLimit))
        assertNull(state.cover(box(radius = 44_000.0)))
    }
}
