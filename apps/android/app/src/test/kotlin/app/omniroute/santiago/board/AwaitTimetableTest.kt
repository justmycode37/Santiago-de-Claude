package app.omniroute.santiago.board

import kante.v1.*
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A board of the app's own timetable while that is not there yet. */
@OptIn(ExperimentalCoroutinesApi::class)
class AwaitTimetableTest {
    private class Source(override val opened: MutableStateFlow<Int>?) : BoardDataSource {
        var reopened = 0

        override fun reopen() {
            reopened++
        }

        override suspend fun departures(request: DeparturesRequest): DeparturesResponse = error("not asked")

        override suspend fun getTrip(request: TripRequest): Trip = error("not asked")

        override suspend fun getFormation(request: FormationRequest): Formation = error("not asked")
    }

    @Test
    fun triesForAMinuteAndThenOnlyWhenTheEngineOpens() = runTest {
        val opened = MutableStateFlow(0)
        val source = Source(opened)
        var isWaiting = true
        val loads = mutableListOf<Long>()
        val job = launch { awaitTimetable(source, { isWaiting }) { loads += testScheduler.currentTime } }
        advanceTimeBy(24 * 3_600_000L)
        assertEquals(listOf(2_000L, 6_000L, 14_000L, 30_000L, 46_000L, 62_000L), loads)
        assertEquals(loads.size, source.reopened)
        assertTrue(job.isActive)
        // It opened, but was not ready after all: once, and no more.
        opened.value = 1
        advanceTimeBy(3_600_000L)
        assertEquals(7, loads.size)
        isWaiting = false
        opened.value = 2
        runCurrent()
        assertEquals(8, loads.size)
        assertTrue(job.isCompleted)
    }

    @Test
    fun openingEndsThePauseAndABoardThatIsThereEndsItAll() = runTest {
        val opened = MutableStateFlow(3)
        var loads = 0
        val job = launch { awaitTimetable(Source(opened), { loads == 0 }) { loads++ } }
        advanceTimeBy(500)
        opened.value = 4
        runCurrent()
        assertEquals(1, loads)
        assertTrue(job.isCompleted)
    }

    @Test
    fun withoutAnEngineItEnds() = runTest {
        var loads = 0
        awaitTimetable(Source(null), { true }) { loads++ }
        assertEquals(6, loads)
    }
}
