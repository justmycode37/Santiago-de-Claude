package app.omniroute.santiago

import app.omniroute.santiago.journeys.JourneyData
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProvisionalPickTest {
    private val early = trip("early", ride("a", 0, 1_200))
    private val late = trip("late", ride("b", 300, 1_500))
    private val plan = offer(early, late)
    private val request = PlanRequest.getDefaultInstance()
    private val options = PlanOptions.getDefaultInstance()
    private val on = options to true

    @After fun clear() = JourneyData.setShelters(null)

    @Test
    fun waitsWhileTheTableIsUnread() {
        JourneyData.setShelters(null)
        assertNull(shelteredReplacement(plan, request, late, on, on, onResults = true))
    }

    @Test
    fun keepsThePickWhenLessOutsideWasOffOrChangedOrTheListIsGone() {
        JourneyData.setShelters(emptyMap())
        val off = options to false
        assertNull(shelteredReplacement(plan, request, late, off, off, onResults = true))
        assertNull(shelteredReplacement(plan, request, late, on, off, onResults = true))
        assertNull(shelteredReplacement(plan, request, late, on, on, onResults = false))
        assertNull(shelteredReplacement(plan, request, late, null, on, onResults = true))
    }

    @Test
    fun replacesOnlyAPickThatDiffersFromThePreferredOne() {
        JourneyData.setShelters(emptyMap())
        val preferred = shelteredReplacement(plan, request, late, on, on, onResults = true)
        assertEquals("early", preferred?.id)
        assertNull(shelteredReplacement(plan, request, early, on, on, onResults = true))
    }
}
