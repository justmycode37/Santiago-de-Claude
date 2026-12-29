package app.omniroute.santiago.search

import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import org.junit.Assert.*
import org.junit.Test

class SearchContextTest {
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
        val old = SearchResults(listOf(station, market, thun), offline = true, swisstopo = true)
        val partial = requireNotNull(old.narrowed("kr 8 ber", view))
        assertEquals(listOf(market), partial.items)
        assertFalse(partial.offline)
        assertFalse(partial.swisstopo)
        assertNull(old.narrowed("Thun", view))
        assertNull(old.narrowed("", view))
        assertNull(old.copy(category = Category("Stops", emptyList(), emptyList())).narrowed("Bern", null))
    }
}
