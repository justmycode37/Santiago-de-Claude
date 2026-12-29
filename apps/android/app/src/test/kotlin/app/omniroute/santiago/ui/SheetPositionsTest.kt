package app.omniroute.santiago.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SheetPositionsTest {
    private val stops = SheetPositions(800f, 116f, .5f, 12f)

    @Test
    fun wrappedPlannerAndShortPhoneStillLeaveBothPinsAndTheStartRowVisible() {
        fun middle(available: Float, peek: Float, top: Float): Float {
            val fraction = journeyMiddleFraction(available, peek, top)
            return SheetPositions(available, peek, fraction, 12f).height(.5f)
        }
        assertEquals(400f, middle(800f, 116f, 160f), .1f)
        val normal = middle(592f, 116f, 160f)
        assertEquals(276f, normal, .1f)
        val large = middle(592f, 146f, 204f)
        assertTrue(large >= 240f && 592f - large - 204f >= 144f)
        assertEquals(240f, middle(514f, 146f, 204f), .1f)
    }

    @Test
    fun keepsTheGripAndTheTopGapOnARegularPhone() {
        assertEquals(116f, stops.height(.12f), 0f)
        assertEquals(400f, stops.height(.57f), 0f)
        assertEquals(788f, stops.height(.97f), 0f)
        assertEquals(400f, stops.height(.61f), 0f)
    }

    @Test
    fun momentumAdvancesASinglePositionAndSlowDragsTakeTheNearestStop() {
        assertEquals(.12f, stops.settle(.12f, 148f, -500f), 0f)
        assertEquals(.5f, stops.settle(.12f, 148f, -501f), 0f)
        assertEquals(.97f, stops.settle(.5f, 420f, -520f), 0f)
        assertEquals(.5f, stops.settle(.97f, 750f, 530f), 0f)
        assertEquals(.12f, stops.settle(.5f, 360f, 620f), 0f)
        assertEquals(.5f, stops.settle(.97f, 305f, 0f), 0f)
        assertEquals(.97f, stops.settle(.12f, 705f, -1200f), 0f)
    }

    @Test
    fun overscrollCompressesWithoutChangingRestingHeight() {
        assertEquals(109f, stops.elastic(96f), 0f)
        assertEquals(808f, stops.elastic(888f), 0f)
        assertTrue(stops.elastic(-5000f) >= 48f)
        assertEquals(.97f, stops.settle(.97f, stops.elastic(900f), -670f), 0f)
    }

    @Test
    fun smallScreensSkipADetentThatWouldClipTheFirstRow() {
        val short = SheetPositions(310f, 116f, .50f, 12f)
        assertEquals(null, short.mid)
        assertEquals(298f, short.height(.5f), 0f)
        assertEquals(.97f, short.settle(.12f, 120f, -800f), 0f)
        assertEquals(.12f, short.settle(.97f, 290f, 510f), 0f)
    }

    @Test
    fun inverseElasticAndOverFullClampPreventReversalDeadZone() {
        assertEquals(798f, stops.elastic(stops.inverseElastic(798f)), 0.01f)
        assertEquals(400f, stops.elastic(stops.inverseElastic(400f)), 0.01f)
        assertEquals(84f, stops.elastic(stops.inverseElastic(84f)), 0.01f)
        assertEquals(48f, stops.elastic(stops.inverseElastic(48f)), 0.01f)

        val clampedMax = stops.clampRawDrag(2000f)
        assertEquals(800f, stops.elastic(clampedMax), 0.01f)
        assertTrue(stops.elastic(clampedMax - 1f) < 800f)

        val follow = SheetPositions(800f, 116f, .5f, 74f)
        val clampedFollowMax = follow.clampRawDrag(2000f)
        assertEquals(follow.full + 20f, follow.elastic(clampedFollowMax), 0.01f)
        assertTrue(follow.elastic(clampedFollowMax - 1f) < follow.full + 20f)
    }

    @Test
    fun compactInteractiveWindowKeepsStandardHandleHeightWhileSingleStopTrims() {
        val compactInteractive = SheetPositions(available = 175f, peek = 116f, middle = .5f, inset = 12f)
        assertTrue(compactInteractive.hasMultipleStops)
        assertEquals(26f, sheetHandleHeightDp(compactInteractive), 0f)

        val singleStop = SheetPositions(available = 110f, peek = 116f, middle = .5f, inset = 12f)
        assertFalse(singleStop.hasMultipleStops)
        assertEquals(20f, sheetHandleHeightDp(singleStop), 0f)
    }
}
