package app.omniroute.santiago.ui

import androidx.compose.ui.geometry.Rect
import app.omniroute.santiago.ui.glass.sampleAnalyticalSpring
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Where the shared plate and the two contents on it stand between the planner and Search, without any UI. */
class SearchShellGeometryTest {
    private val planner = Rect(12f, 36f, 344f, 179f)
    private val header = Rect(12f, 36f, 400f, 84f)
    private val steps = (0..40).map { it / 40f }

    /** Where the planner's field text starts, and how much further in the header has its own. */
    private val plannerField = 46f
    private val shift = 52f
    private val row = 47f

    @Test
    fun plateRunsStraightFromThePlannerToTheHeader() {
        assertEquals(planner, shellPlate(planner, header, anchored = true, progress = 0f))
        assertEquals(header, shellPlate(planner, header, anchored = true, progress = 1f))
        var before = planner
        for (p in steps.drop(1)) {
            val now = shellPlate(planner, header, anchored = true, progress = p)!!
            assertTrue("The plate must only widen on its way ($before -> $now)", now.right >= before.right)
            assertTrue("The plate must only get lower on its way ($before -> $now)", now.height <= before.height)
            before = now
        }
        // Before Search has been measured the plate waits where it is.
        val waiting = shellPlate(planner, null, anchored = true, progress = 0.3f)!!
        assertEquals(planner.top, waiting.top, 0.01f)
        assertEquals(planner.right, waiting.right, 0.01f)
        assertEquals(planner.height, waiting.height, 0.01f)
        assertNull(shellPlate(null, null, anchored = true, progress = 0.3f))
    }

    @Test
    fun withoutAPlannerThePlateLeavesOverTheTopEdgeInItsOwnSize() {
        val gone = shellPlate(planner, header, anchored = false, progress = 0f)!!
        assertTrue("The plate must be out of the window, with its shadow ($gone)", gone.bottom < -10f)
        assertEquals(header.size, gone.size)
        assertEquals(header.left, gone.left, 0.01f)
        assertEquals(header, shellPlate(planner, header, anchored = false, progress = 1f))
    }

    @Test
    fun bothFieldsRunOnTopOfEachOtherInBothDirectionsAndFromBothRows() {
        for (rowShift in listOf(0f, row)) for (p in steps) {
            val plate = shellPlate(planner, header, anchored = true, progress = p)!!

            val ltrPlanner = shellPlannerOffset(plate, planner, p, shift, rowShift, rtl = false)
            val ltrHeader = shellHeaderOffset(plate, header, p, shift, rowShift, rtl = false)
            assertEquals(
                planner.left + plannerField + ltrPlanner.x,
                header.left + plannerField + shift + ltrHeader.x,
                0.01f,
            )
            // The planner's second row meets the header's only one.
            assertEquals(planner.top + rowShift + ltrPlanner.y, header.top + ltrHeader.y, 0.01f)

            val rtlPlanner = shellPlannerOffset(plate, planner, p, shift, rowShift, rtl = true)
            val rtlHeader = shellHeaderOffset(plate, header, p, shift, rowShift, rtl = true)
            assertEquals(
                planner.right - plannerField + rtlPlanner.x,
                header.right - plannerField - shift + rtlHeader.x,
                0.01f,
            )
            assertEquals(ltrPlanner.y, rtlPlanner.y, 0.01f)
        }
        // At rest each content is exactly in its own place.
        assertEquals(0f, shellPlannerOffset(planner, planner, 0f, shift, row, rtl = false).getDistance(), 0.01f)
        assertEquals(0f, shellHeaderOffset(header, header, 1f, shift, row, rtl = false).getDistance(), 0.01f)
        assertEquals(0f, shellPlannerOffset(planner, planner, 0f, shift, row, rtl = true).getDistance(), 0.01f)
        assertEquals(0f, shellHeaderOffset(header, header, 1f, shift, row, rtl = true).getDistance(), 0.01f)
    }

    @Test
    fun contentsHandOverWithoutEverBeingReadableAtTheSameTime() {
        assertEquals(1f, plannerInk(0f), 0f)
        assertEquals(0f, plannerInk(1f), 0f)
        assertEquals(0f, headerInk(0f), 0f)
        assertEquals(1f, headerInk(1f), 0f)
        assertEquals(0f, paneInk(0f), 0f)
        assertEquals(1f, paneInk(1f), 0f)
        assertEquals(1f, controlsInk(0f), 0f)
        assertEquals("The map's buttons must be gone before the results are there", 0f, controlsInk(0.5f), 0f)
        for (p in steps) {
            assertTrue("Double exposure at $p", min(plannerInk(p), headerInk(p)) < 0.1f)
            assertTrue("The results show through the map's buttons at $p", min(controlsInk(p), paneInk(p)) < 0.25f)
        }
        for ((a, b) in steps.zipWithNext()) {
            assertTrue(plannerInk(b) <= plannerInk(a))
            assertTrue(headerInk(b) >= headerInk(a))
            assertTrue(paneInk(b) >= paneInk(a))
        }
    }

    @Test
    fun theSpringIsQuickAndKeepsItsSpeedWhenTurnedRound() {
        fun at(seconds: Float) = sampleAnalyticalSpring(-1f, 0f, 1f, seconds, SearchShellSpring)
        assertTrue("90 % within 0.2 s, was ${at(0.2f).value}", at(0.2f).value >= 0.9f)
        assertTrue("At rest within 0.42 s", at(0.42f).settled)
        for (ms in 0..420 step 10) assertTrue("No overshoot from rest", at(ms / 1000f).value <= 1f)

        // Back is pressed halfway: the next frame goes on from the same place at the same speed.
        val half = at(0.09f)
        val turned = sampleAnalyticalSpring(half.value, half.velocity, 0f, 0.001f, SearchShellSpring)
        assertEquals(half.value, turned.value, 0.02f)
        assertTrue("Still under way in the old direction for an instant", turned.velocity > 0f)
    }
}
