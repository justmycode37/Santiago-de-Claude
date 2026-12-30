package app.omniroute.santiago.hiking

import app.omniroute.santiago.kante.SharedRules
import java.time.Instant
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test

class HikeProgressTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun gpxKeepsTheDistanceOfEachHeightRatherThanItsSampleNumber() {
        val points =
            listOf(
                HikePoint(7.0, 46.0, 500.0),
                HikePoint(7.0, 46.001, 520.0),
                HikePoint(7.0, 46.01, 560.0),
            )
        val index = TrailDistanceIndex(points)
        val profile = hikeProfile(index, ownHeights(points))
        assertEquals(index.totalKm / 10, profile.getJSONArray(1).getDouble(0), 0.00001)
        assertEquals(index.totalKm, profile.getJSONArray(2).getDouble(0), 0.00001)
        val remote = hikeProfile(index, listOf(490.0, 530.0, 570.0))
        assertEquals(index.totalKm / 2, remote.getJSONArray(1).getDouble(0), 0.00001)
    }

    @Test
    fun reverseArrivalRoundsUpAndNeverShowsTomorrowAsToday() {
        val answer =
            JSONObject(
                """{"off":false,"progress":{"reverse":true,"fraction":0.2,"gone":8,"left":2,
                "arrived":false,"climb":{"up":10,"down":80,"minutes":31}}}""",
            )
        val day = Instant.parse("2026-01-10T10:00:00Z").toEpochMilli()
        val late = Instant.parse("2026-01-10T22:50:00Z").toEpochMilli()
        assertEquals("11:35", readProgress(answer, day)?.arrival)
        assertEquals("–", readProgress(answer, late)?.arrival)
        answer.getJSONObject("progress").put("arrived", true)
        assertEquals("You have reached the start.", readProgress(answer, late)?.message)
    }

    @Test
    fun noMatchShowsTotalsAndUncertainLocationDoesNotClaimDistance() {
        assertNull(readProgress(JSONObject(), 0))
        assertEquals("Off the trail", readProgress(JSONObject().put("off", true), 0)?.message)
        assertNull(readProgress(JSONObject().put("waiting", true), 0)?.left)
    }
}
