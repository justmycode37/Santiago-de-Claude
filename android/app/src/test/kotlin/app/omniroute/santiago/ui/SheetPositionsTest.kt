package app.omniroute.santiago.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SheetPositionsTest {
    private val stops = SheetPositions(800f, 116f, .5f, 12f)

    @Test fun keepsTheGripAndTheTopGapOnARegularPhone() {
        assertEquals(116f, stops.height(.12f), 0f)
        assertEquals(400f, stops.height(.57f), 0f)
        assertEquals(788f, stops.height(.97f), 0f)
        assertEquals(400f, stops.height(.61f), 0f)
    }

    @Test fun momentumAdvancesASinglePositionAndSlowDragsTakeTheNearestStop() {
        assertEquals(.12f, stops.settle(.12f, 148f, -500f), 0f)
        assertEquals(.5f, stops.settle(.12f, 148f, -501f), 0f)
        assertEquals(.97f, stops.settle(.5f, 420f, -520f), 0f)
        assertEquals(.5f, stops.settle(.97f, 750f, 530f), 0f)
        assertEquals(.12f, stops.settle(.5f, 360f, 620f), 0f)
        assertEquals(.5f, stops.settle(.97f, 305f, 0f), 0f)
        assertEquals(.97f, stops.settle(.12f, 705f, -1200f), 0f)
    }

    @Test fun overscrollCompressesWithoutChangingRestingHeight() {
        assertEquals(109f, stops.elastic(96f), 0f)
        assertEquals(808f, stops.elastic(888f), 0f)
        assertTrue(stops.elastic(-5000f) >= 48f)
        assertEquals(.97f, stops.settle(.97f, stops.elastic(900f), -670f), 0f)
    }

    @Test fun smallScreensSkipADetentThatWouldClipTheFirstRow() {
        val short = SheetPositions(310f, 116f, .50f, 12f)
        assertEquals(null, short.mid)
        assertEquals(298f, short.height(.5f), 0f)
        assertEquals(.97f, short.settle(.12f, 120f, -800f), 0f)
        assertEquals(.12f, short.settle(.97f, 290f, 510f), 0f)
    }
}
