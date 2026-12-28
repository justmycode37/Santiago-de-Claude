package app.omniroute.santiago.journeys

import java.io.IOException
import kante.v1.WalkKind
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class JourneyDataTest {
    private val table = parseShelters("1000 0:1i")
    private var now = 0L

    @After fun clear() = JourneyData.resetForTest(null) { System.nanoTime() / 1_000_000 }

    @Test
    fun failedReadIsAskedAgainOnlyAfterTheCooldown() = runBlocking {
        var reads = 0
        JourneyData.resetForTest({ if (++reads == 1) throw IOException("busy") else table }) { now }
        JourneyData.ensureShelters()!!.join()
        assertTrue(JourneyData.shelterLoad.value is ShelterLoad.Failed)
        assertNull(JourneyData.knownShelters)
        now = JourneyData.RETRY_MS - 1
        assertNull(JourneyData.ensureShelters())
        now = JourneyData.RETRY_MS
        JourneyData.ensureShelters()!!.join()
        assertEquals(2, reads)
        assertEquals(table, JourneyData.knownShelters)
        assertNull(JourneyData.ensureShelters())
    }

    @Test
    fun aBuildWithoutTheTableIsNotAskedAgain() = runBlocking {
        var reads = 0
        JourneyData.resetForTest({
            reads++
            null
        }) {
            now
        }
        JourneyData.ensureShelters()!!.join()
        now += 10 * JourneyData.RETRY_MS
        assertNull(JourneyData.ensureShelters())
        assertEquals(1, reads)
        assertEquals(ShelterLoad.Missing, JourneyData.shelterLoad.value)
        assertTrue(JourneyData.shelters.isEmpty())
    }

    @Test
    fun awaitStartsTheReadForAColdRestoredJourney() = runBlocking {
        JourneyData.resetForTest({ table }) { now }
        JourneyData.await()
        assertEquals(table, JourneyData.knownShelters)
    }

    @Test
    fun unknownRoofsGiveNoMinutesOutsideAndNoOutsideRanking() {
        JourneyData.resetForTest(null) { now }
        val fast = trip("fast", walk(0, 120, WalkKind.WALK_KIND_ACCESS), ride("A", 900, 1500, "1000:0:1"))
        val slow = trip("slow", walk(0, 120, WalkKind.WALK_KIND_ACCESS), ride("B", 300, 1800, "2000:0:1"))
        assertNull(journeyExposure(fast, true, JourneyData.knownShelters))
        assertNull(outsideOf(listOf(fast, slow)))
        assertEquals(preferredJourney(offer(fast, slow)), preferredJourney(offer(fast, slow), lessOutside = true))

        JourneyData.setShelters(table)
        val known = journeyExposure(fast, true, JourneyData.knownShelters)!!
        assertEquals(Cover.INDOOR, known.beforeLeg[1]?.cover)
        assertEquals(exposure(fast, table), outsideOf(listOf(fast, slow))!![fast])
        assertNull(journeyExposure(fast, false, table))
    }
}
