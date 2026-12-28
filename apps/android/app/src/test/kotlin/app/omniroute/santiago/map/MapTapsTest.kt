package app.omniroute.santiago.map

import androidx.compose.ui.unit.IntOffset
import app.omniroute.santiago.kante.coord
import kante.v1.Place
import org.junit.Assert.*
import org.junit.Test

class MapTapsTest {
    @Test
    fun samePinStaysOpenAndAnchoredUntilDismissed() {
        val wc = Place.newBuilder().setId("pl:wc").setName("Public toilet").setPos(coord(46.948, 7.439)).build()
        val other = wc.toBuilder().setId("pl:water").build()
        val popup = MapPopup()
        popup.show(wc)
        popup.anchor = IntOffset(220, 320)
        popup.show(wc.toBuilder().build())
        assertSame(wc, popup.pin)
        assertEquals(IntOffset(220, 320), popup.anchor)
        popup.show(other)
        assertSame(other, popup.pin)
        assertNull(popup.anchor)
        popup.dismiss()
        assertNull(popup.point)
    }

    @Test
    fun aConfirmedTapOnlyReusesItsOwnFreshMissOnce() {
        val miss = MapTapMiss()
        fun press(x: Float = 42f, time: Long = 1_300) = miss.consume(x, 24f, time, 8, 300)
        assertFalse(press())
        miss.record(43f, 25f, 1_000)
        assertTrue(press())
        assertFalse(press())
        miss.record(42f, 24f, 1_000)
        assertFalse(press(x = 57f))
        miss.record(42f, 24f, 1_000)
        assertFalse(press(time = 2_000))
        miss.record(42f, 24f, 1_000)
        miss.clear()
        assertFalse(press())
    }

    @Test
    fun nearTiesZoomButTileDuplicatesOrClearlyDifferentDistancesDoNot() {
        fun candidate(x: Float) = MapTapTarget("platform", x, 0f, 0f, 0f)
        val a = candidate(-14f)
        assertTrue(a.ambiguousWith(candidate(24f), 2f))
        assertFalse(a.ambiguousWith(candidate(31f), 2f))
        assertFalse(a.ambiguousWith(candidate(-12f), 2f))
        assertFalse(a.ambiguousWith(a, 2f))
    }

    @Test
    fun stationNumbersFromVectorTilesMustBePositiveWholeNumbers() {
        for (id in listOf("8507000", "8507000.0", "8.507e6")) {
            assertEquals("8507000", mapStationNumber(id))
        }
        for (other in listOf(null, "null", "0", "-1", "NaN", "1e20", "8507000.1", "Bern")) {
            assertNull(mapStationNumber(other))
        }
    }
}
