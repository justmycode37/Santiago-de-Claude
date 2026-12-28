package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.tracking.tripKey
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class PlanLiveTest {
    private val now = T * 1000L
    private val train = ride("a", 60, 600)
    private val bus = ride("b", 840, 1100)
    private val transfer = walk(600, 60)
    private val end = walk(1100, 65, WalkKind.WALK_KIND_EGRESS)
    private val first = trip("one", train, transfer, bus, end)
    private val other = trip("two", train, walk(600, 200, WalkKind.WALK_KIND_EGRESS))
    private val plan = offer(first, other)
    private val opts = PlanOptions.newBuilder().setTransferMarginS(45).build()

    private fun answer(ride: Leg, late: Int = 0, platform: String = "7", cancelled: Boolean = false): Trip {
        val r = ride.ride
        return Trip.newBuilder()
            .setTripId(r.tripId)
            .setServiceDate(r.serviceDate)
            .addCalls(
                r.from
                    .toBuilder()
                    .setDep(r.from.dep + late)
                    .setLive(true)
                    .setQuay(r.from.quay.toBuilder().setLabel(platform)),
            )
            .addCalls(r.to.toBuilder().setArr(r.to.arr + late).setLive(true))
            .setCancelled(cancelled)
            .build()
    }

    @Test
    fun tripsAreDeduplicatedAndNoBackgroundOrFarFutureTraffic() {
        assertEquals(2, tripsToRefresh(first, listOf(other), T.toLong()).size)
        assertTrue(tripsToRefresh(first, emptyList(), T - 1800L).isEmpty())
        assertTrue(tripsToRefresh(first, emptyList(), T + 3000L).isEmpty())
        assertEquals(listOf("b"), tripsToRefresh(first, emptyList(), T + 800L).values.map { it.id })
        val extras = (0..100).map { trip("e$it", ride("r$it", 70, 710)) }
        val ids = tripsToRefresh(first, extras, T.toLong()).values.map { it.id }
        assertEquals(16, ids.size)
        assertEquals(listOf("a", "b"), ids.take(2))
    }

    @Test
    fun realTimeCallsUpdateBothRowsAndRecomputeWalkAndMargin() = runBlocking {
        val hits = AtomicInteger()
        val refinements = AtomicInteger()
        val reader =
            PlanLive({
                hits.incrementAndGet()
                if (it.id == "a") answer(train, late = 260) else answer(bus, late = 20, platform = "8")
            }) { j, options ->
                assertEquals(opts, options)
                refinements.incrementAndGet()
                j
            }
        val result = reader.update(plan, first, opts, now, true)
        val fresh = result.selected
        assertEquals(fresh, result.plan!!.journeysList.first())
        assertEquals(T + 320, fresh.dep)
        assertEquals(T + 860, fresh.getLegs(1).walk.dep)
        assertEquals("8", fresh.getLegs(2).ride.from.quay.label)
        assertEquals(-105, fresh.getLegs(1).walk.slackS)
        assertEquals(T + 1185, fresh.arr)
        assertEquals(fresh.arr - fresh.dep, fresh.durationS)
        assertTrue(transfers(fresh.parts()).single().missed)
        assertEquals(T + 1060, result.plan.getJourneys(1).arr)
        assertEquals(2, hits.get())
        assertEquals(2, refinements.get())
        // A quick return from a stop does not issue another fanout.
        reader.update(result.plan, fresh, opts, now + 1_000, true)
        assertEquals(2, hits.get())
        reader.update(result.plan, fresh, opts, now + 30_000, true)
        assertEquals(4, hits.get())
    }

    @Test
    fun theWalkToTheFirstTrainMovesWithItBothWays() = runBlocking {
        var late = 0
        var cancelled = false
        val reader =
            PlanLive({ if (it.id == "a") answer(train, late, cancelled = cancelled) else answer(bus) }) { j, _ -> j }
        val start = trip("one", walk(-60, 60, WalkKind.WALK_KIND_ACCESS), train, transfer, bus, end)
        var shown = start
        suspend fun after(seconds: Int): Journey {
            late = seconds
            shown = reader.update(offer(shown), shown, opts, now, false, force = true).selected
            return shown
        }
        assertEquals(T - 60 + 180, after(180).dep)
        assertEquals(T + 120, shown.getLegs(0).walk.dep)
        assertEquals(shown.arr - shown.dep, shown.durationS)
        assertEquals("a delay can shrink again", T, after(60).dep)
        cancelled = true
        assertEquals("nobody sets out later for a train that does not run", T - 60, after(400).dep)
        cancelled = false
        assertEquals("and it is found again where it was", T - 60 + 400, after(400).dep)
        // Cancelled at the very first look
        cancelled = true
        shown = start
        assertEquals(T - 60, after(600).dep)
        cancelled = false
        assertEquals(T - 60 + 600, after(600).dep)
    }

    @Test
    fun errorKeepsLastValidCallsAndCancelledRideCanBeReinstated() = runBlocking {
        var failing = false
        var cancelled = true
        val reader =
            PlanLive({
                if (failing && it.id == "b") throw IOException("offline")
                if (it.id == "a") answer(train, cancelled = cancelled) else answer(bus, 87)
            }) { j, _ ->
                j
            }
        val result = reader.update(plan, first, opts, now, false)
        assertTrue(result.selected.cancelled)
        cancelled = false
        failing = true
        val next = reader.update(result.plan, result.selected, opts, now + 32_000, false)
        assertFalse(next.selected.cancelled)
        assertEquals(T + 1187, next.selected.getLegs(2).ride.to.arr)
        assertEquals(setOf(tripKey("b", "20270115")), next.failed)
    }

    @Test
    fun wrongTripDateNeverReplacesAStop() = runBlocking {
        val reader = PlanLive({ answer(train).toBuilder().setServiceDate("20270116").build() }) { j, _ -> j }
        val result = reader.update(plan, first, opts, now, true)
        assertSame(first, result.selected)
        assertSame(plan, result.plan)
        assertEquals(2, result.failed.size)
    }
}
