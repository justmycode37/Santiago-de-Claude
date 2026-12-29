package app.omniroute.santiago.now

import app.omniroute.santiago.kante.LocalEngine.State
import app.omniroute.santiago.kante.coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class NowRefreshTest {
    @Test
    fun simultaneousCardsWaitForOneLocalWakeWithoutSendingPlaces() = runBlocking {
        val state = MutableStateFlow(State.Asleep)
        var wakes = 0
        val timetable = NowTimetable(state) { bytes, wake ->
            assertTrue(wake)
            assertTrue(bytes.isEmpty())
            wakes++
        }
        val first = async(start = CoroutineStart.UNDISPATCHED) { timetable.ready() }
        val second = async(start = CoroutineStart.UNDISPATCHED) { timetable.ready() }
        assertEquals(1, wakes)
        assertFalse(first.isCompleted)
        assertFalse(second.isCompleted)
        state.value = State.Open
        assertTrue(first.await())
        assertTrue(second.await())
        assertTrue(timetable.ready())
        state.value = State.Closed
        assertFalse(timetable.ready())
        assertEquals(1, wakes)
    }

    @Test
    fun failedRefreshKeepsOnlyTheSameRequestUntilASuccessfulEmptyAnswer() {
        val from = Place.newBuilder().setPos(coord(46.95, 7.44)).build()
        val to = Place.newBuilder().setPos(coord(47.05, 8.31)).build()
        val query = NowQuery(from, to, PlanOptions.getDefaultInstance(), lessOutside = false)
        val plan = PlanResponse.newBuilder().addJourneys(Journey.newBuilder().setId("IC")).build()
        val answer = NowAnswer(query, plan, true, 0)
        assertNull(query.refreshed(null, null, 10))
        val fresh = requireNotNull(query.refreshed(null, answer, 100))
        val failed = query.refreshed(fresh, null, 190)
        val stale = requireNotNull(query.refreshed(failed, null, 280))
        assertSame(answer, stale.answer)
        assertEquals(100, stale.at)
        assertTrue(stale.stale)
        assertNull(query.copy(to = from).refreshed(stale, null, 370))
        assertNull(query.copy(from = to).refreshed(stale, null, 370))
        assertNull(query.copy(lessOutside = true).refreshed(stale, null, 370))
        val empty = NowAnswer(query, PlanResponse.getDefaultInstance(), false, 0)
        val current = requireNotNull(query.refreshed(stale, empty, 370))
        assertSame(empty, current.answer)
        assertEquals(370, current.at)
        assertFalse(current.stale)
    }
}
