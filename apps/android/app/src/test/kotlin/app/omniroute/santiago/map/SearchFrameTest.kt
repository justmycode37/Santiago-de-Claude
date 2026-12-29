package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.Place
import org.junit.Assert.*
import org.junit.Test

class SearchFrameTest {
    private val places =
        (0 until 12).map { i ->
            Place.newBuilder().setPos(coord(46.94, 7.43 + i * .001)).build()
        }
    private val points = searchFrame(places)
    private val padding = intArrayOf(32, 48, 84, 420)

    @Test
    fun keepsOnlyTheFirstEightUsableResults() {
        assertEquals(places.take(8).map { it.pos }, searchFrame(listOf(Place.getDefaultInstance()) + places))
        assertFalse(searchNeedsFit(emptyList(), 400, 800, padding) { _, _ -> fail() })
    }

    @Test
    fun aSingleVisibleTopFiveResultKeepsYourView() {
        val fit =
            searchNeedsFit(points, 400, 800, padding) { input, output ->
                assertEquals(10, input.size)
                assertEquals(46.94, input[0], 0.00001)
                assertEquals(7.434, input[9], 0.00001)
                output[0] = -600.0
                output[1] = -200.0
                output[8] = 200.0
                output[9] = 320.0
            }
        assertFalse(fit)
    }

    @Test
    fun firstPinObscuredByTheSheetIsRevealedEvenIfTheSecondIsVisible() {
        assertTrue(
            searchNeedsFit(points, 400, 800, padding) { _, output ->
                doubleArrayOf(236.0, 460.0, 230.0, 190.0).copyInto(output)
            },
        )
    }

    @Test
    fun pointsBehindTheSheetOrControlsDoNotCountAsVisible() {
        assertTrue(
            searchNeedsFit(points, 400, 800, padding) { _, output ->
                doubleArrayOf(200.0, 450.0, 328.0, 100.0, 140.0, 24.0, 16.0, 258.0, Double.NaN, 260.0).copyInto(output)
            },
        )
    }
}
