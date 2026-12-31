package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.Place
import org.junit.Assert.assertEquals
import org.junit.Test

/** Whether they have to be fitted at all is the engine's to say (`misses` in now.rs). */
class SearchFrameTest {
    @Test
    fun keepsOnlyTheFirstEightUsableResults() {
        val places = (0 until 12).map { Place.newBuilder().setPos(coord(46.94, 7.43 + it * .001)).build() }
        assertEquals(places.take(8).map { it.pos }, searchFrame(listOf(Place.getDefaultInstance()) + places))
    }
}
