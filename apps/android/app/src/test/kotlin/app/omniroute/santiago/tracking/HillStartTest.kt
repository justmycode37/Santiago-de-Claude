package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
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

    /** Land that rises to the east, so many metres a degree, and the street they are on. */
    private fun hill(slope: Double, streets: Boolean = true) = HillMap { points, _ ->
        val heights = List(points.length()) { (points.getJSONArray(it).getDouble(0) - start.lon) * slope }
        val (a, b) = start.copy(lon = start.lon - 0.001) to TestTrips.stopA
        val street = """{"a":[${a.lon},${a.lat}],"b":[${b.lon},${b.lat}],"separated":false}"""
        JSONObject().put("heights", JSONArray(heights)).put("streets", JSONArray(if (streets) "[$street]" else "[]"))
    }

    @Test
    fun theSheetKeepsTheNextDirectionAndItsDistance() = runBlocking {
        val model = TestTrips.model()
        val tracker = Tracker()
        val fix = TestTrips.fix(start, TestTrips.T)
        tracker.update(model, fix, fix.t)
        val state = describe(model, tracker, fix, fix.t, Extras())
        assertTrue(state.walk!!.atHillStart)
        assertFalse(describe(model, tracker, fix, fix.t + 21000, Extras()).walk!!.atHillStart)
        val cue = hillStart(state.journey.getLegs(0).walk, hill(7600.0))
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
    fun onlyWithTheLandAndTheStreets() = runBlocking {
        val walk = TestTrips.access()
        assertNull(hillStart(walk) { _, _ -> null })
        assertNull(hillStart(walk, hill(7600.0, streets = false)))
        assertNull(hillStart(walk.toBuilder().setLifts(1).build(), hill(7600.0)))
        assertEquals("Walk downhill", hillStart(walk, hill(-7600.0)))
    }
}
