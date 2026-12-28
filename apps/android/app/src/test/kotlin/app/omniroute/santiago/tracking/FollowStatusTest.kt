package app.omniroute.santiago.tracking

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowStatusTest {
    @Test
    fun onlyRecentConnectedAnswersArePresentedAsLive() {
        val planned = FollowState(TestTrips.journey(), 0, null, null)
        assertFalse(planned.hasFreshTimes())
        val live = planned.copy(liveAtMs = TestTrips.T)
        assertTrue(live.hasFreshTimes())
        assertFalse(live.copy(offline = true).hasFreshTimes())
        assertFalse(live.copy(liveStale = true).hasFreshTimes())
        assertFalse(live.copy(offline = true, gps = true).hasFreshTimes())
    }
}
