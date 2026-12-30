package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import java.time.ZoneId
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test

class SportsRowsTest {
    @get:Rule val rules = SharedRules.use()

    private val ride = SportsTrips.Part(walk = false)
    private val walk = { s: Double -> SportsTrips.Part(walk = true, seconds = s) }

    private fun conn(
        i: Int,
        dep: Long,
        arr: Long,
        stop: SportsRows.Stop? = null,
        sound: Boolean = true,
        end: Long = arr,
        parts: List<SportsTrips.Part> = listOf(ride),
    ) = SportsRows.Conn(i, dep, arr, end, sound, parts, stop)

    private fun swiss(y: Int, m: Int) =
        ZonedDateTime.of(y, m, 16, 12, 0, 0, 0, ZoneId.of("Europe/Zurich")).toInstant().toEpochMilli()

    @Test
    fun bothAddOnsOnGiveSkiInSeasonAndBikeOutsideIt() {
        assertEquals(Sport.SKI, SportsRows.sportFor(ski = true, bike = true, askedMs = swiss(2026, 12)))
        assertEquals(Sport.BIKE, SportsRows.sportFor(ski = true, bike = true, askedMs = swiss(2026, 7)))
        assertEquals(Sport.SKI, SportsRows.sportFor(ski = true, bike = false, askedMs = swiss(2026, 7)))
        assertEquals(Sport.BIKE, SportsRows.sportFor(ski = false, bike = true, askedMs = swiss(2026, 12)))
        assertNull(SportsRows.sportFor(ski = false, bike = false, askedMs = 0))
    }

    @Test
    fun theFirstSoundJourneyLeavingInTimeArrivesFirst() {
        val list =
            listOf(
                conn(0, 0, 500_000),
                conn(1, 120_000, 400_000, sound = false),
                conn(2, 120_000, 450_000),
                conn(3, 200_000, 600_000),
            )
        assertEquals(2, SportsRows.firstIn(list, 60_000)!!.first.index)
        assertEquals(3, SportsRows.firstIn(list, 150_000)!!.first.index)
        assertNull(SportsRows.firstIn(list, 300_000))
        // on foot all the way: leaving whenever you are there
        val foot = SportsRows.Conn(-1, 0, 100_000, 100_000, true, listOf(walk(100.0)), null, walkOnly = true)
        assertEquals(400_000L, SportsRows.firstIn(list + foot, 300_000)!!.second)
    }

    @Test
    fun aShortLastWalkMeansThereAlready() {
        val direct = listOf(conn(0, 60_000, 600_000, parts = listOf(ride, walk(240.0))))
        assertEquals(240.0, SportsRows.lastWalkS(direct, null, 0)!!, 0.0)
        assertNull(SportsRows.lastWalkS(emptyList(), null, 0))
    }

    @Test
    fun skiThereWinsFromItsOwnStopOnlyAMinuteBeforeTheDirectJourneys() {
        val info = AreaInfo("a", "A", 7.0, 46.0, 7.1, 46.1)
        val top = SportsTrips.Top(info, LngLat(7.0, 46.0), 300.0, 420.0)
        val near = SportsRows.Stop("Top", LngLat(7.0005, 46.0), "near")
        val far = SportsRows.Stop("Elsewhere", LngLat(7.05, 46.05), "far")
        val on = listOf(conn(0, 60_000, 1_000_000, near, end = 990_000), conn(1, 60_000, 800_000, far))
        assertEquals(listOf("near"), SportsRows.stopsNear(top, on).map { it.key })
        val plan = SportsRows.TopPlan(top, on, mapOf("near" to (480.0 to 400.0)))
        val b = SportsRows.bestThere(listOf(plan), listOf(conn(0, 60_000, 2_000_000)), null, 0)!!
        assertEquals(990_000 + 480_000L, b.arriveMs)
        assertEquals(400.0, b.moving, 0.0)
        assertNull(SportsRows.bestThere(listOf(plan), listOf(conn(0, 60_000, 1_500_000)), null, 0))
        assertEquals(1_500_000L, SportsRows.upMin(1_470_001))
        assertEquals(480.0, SportsRows.thereS(359.0, bike = false), 0.0)
    }
}
