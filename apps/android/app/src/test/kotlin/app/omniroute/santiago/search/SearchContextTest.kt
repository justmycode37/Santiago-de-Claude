package app.omniroute.santiago.search

import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import org.junit.Assert.*
import org.junit.Test

class SearchContextTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val center = coord(46.95, 7.44)
    private val view = BBox.newBuilder().setSouthWest(coord(46.93, 7.42)).setNorthEast(coord(46.99, 7.49)).build()
    private val station = coordinatePlace(coord(46.9485, 7.4398), "Bern")
    private val market = coordinatePlace(coord(46.948, 7.449), "Kramgasse 8", "3011 Bern")
    private val thun = coordinatePlace(coord(46.75, 7.63), "Thun")
    private val gps = coord(46.9475, 7.4443)

    @Test
    fun whereToMeasuresFromSelectedStartWhileItIsOnScreen() {
        assertEquals(station.pos, searchOrigin(center, view, gps, station, true))
        assertEquals(gps, searchOrigin(center, view, gps, station, false))
        assertEquals(gps, searchOrigin(center, view, gps, thun, true))
        assertEquals(center, searchOrigin(center, view, thun.pos, null, true))
        assertEquals(center, searchOrigin(center, view, null, null, true))
        assertEquals(gps, searchOrigin(center, null, gps, station, true))
        assertEquals(center, searchOrigin(center, null, thun.pos, null, false))
    }

    @Test
    fun pendingSuggestionMatchesNameAddressAndAreaWithoutReplayingAnOutage() {
        val old = SearchResults(listOf(station, market, thun), offline = true)
        val partial = requireNotNull(old.narrowed("kr 8 ber", view))
        assertEquals(listOf(market), partial.items)
        assertFalse(partial.offline)
        assertNull(old.narrowed("Thun", view))
        assertNull(old.narrowed("", view))
        assertNull(old.copy(category = Category("Stops", emptyList(), emptyList())).narrowed("Bern", null))
    }

    @Test
    fun sameTextCannotReviveAnOldReplyOrRetargetAnAssignment() {
        val scope = listOf("to", "Bern", null)
        val stale = requireNotNull(searchResponse(2, 4, scope, scope))
        assertFalse(stale.getBoolean("accept"))
        assertFalse(stale.getBoolean("owner"))
        val closed = requireNotNull(searchResponse(4, 4, scope, listOf(null, "Bern", null)))
        assertFalse(closed.getBoolean("accept"))
        assertTrue(closed.getBoolean("owner"))
        assertTrue(requireNotNull(searchResponse(4, 4, scope, scope)).getBoolean("accept"))
        fun action(assigning: Boolean, waiting: Boolean = false) =
            requireNotNull(searchChoice(false, assigning, true, true, places = 2, waiting = waiting))
                .getString("action")
        assertEquals("wait", action(false, true))
        assertEquals("map", action(false))
        assertEquals("choose", action(true))
    }
}
