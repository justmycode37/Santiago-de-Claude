package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class HillStartTest {
    @get:Rule val rules = SharedRules.use()

    private val start = TestTrips.walkStart
    private val hill =
        HillMap(
            height = { (it.lon - start.lon) * 7600 },
            streets = { listOf(HillMap.Street(start.copy(lon = start.lon - 0.001), TestTrips.stopA, false)) },
        )

    @Test
    fun theSheetKeepsTheNextDirectionAndItsDistance() {
        val model = TestTrips.model()
        val tracker = Tracker()
        val fix = TestTrips.fix(start, TestTrips.T)
        tracker.update(model, fix, fix.t)
        val state = describe(model, tracker, fix, fix.t, Extras())
        assertTrue(state.walk!!.atHillStart)
        assertFalse(describe(model, tracker, fix, fix.t + 21000, Extras()).walk!!.atHillStart)
        val cue = hillStart(state.journey.getLegs(0).walk, hill)
        assertEquals("Walk uphill", cue)
        val usual = buildGuidanceHeadline(state, fix.t, "en") { it } as GuidanceHeadline.Walking
        val shown = usual.withHill(cue) as GuidanceHeadline.Walking
        assertEquals(usual.instruction, shown.instruction)
        assertEquals(usual.stepDistance, shown.stepDistance)
        assertTrue(shown.title.contains(usual.title))
        assertTrue(shown.title.contains("Walk uphill"))
        assertSame(usual, usual.withHill(null))
    }

    @Test
    fun onlyLoadedLandAndCompleteStreets() {
        val walk = TestTrips.access()
        assertNull(hillStart(walk, HillMap({ null }, { error("no land") })))
        assertNull(hillStart(walk, HillMap(hill.height, { null })))
        assertNull(hillStart(walk.toBuilder().setLifts(1).build(), hill))
        assertEquals("Walk downhill", hillStart(walk, HillMap({ -hill.height(it)!! }, hill.streets)))
    }
}
