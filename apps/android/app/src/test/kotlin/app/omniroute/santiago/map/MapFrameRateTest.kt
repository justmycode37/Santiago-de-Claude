package app.omniroute.santiago.map

import org.junit.Assert.assertEquals
import org.junit.Test

/** The display is told of the vehicles' pace only while they, and nothing else, really move at it. */
class MapFrameRateTest {
    private var now = 50_000L
    private val hints = ArrayList<Float>()
    private val posted = ArrayList<Pair<Long, Runnable>>()
    private val rate = MapFrameRate({ now }, { r, ms -> posted += now + ms to r }) { hints += it }

    private fun pass(ms: Long) {
        val end = now + ms
        while (true) {
            val next = posted.filter { it.first <= end }.minByOrNull { it.first } ?: break
            posted.remove(next)
            now = maxOf(now, next.first)
            next.second.run()
        }
        now = end
    }

    private fun drive(steps: Int, every: Long = 33) =
        repeat(steps) {
            pass(every)
            rate.stepped()
        }

    @Test
    fun steadyStepsGiveTheHintOnce() {
        drive(10)
        assertEquals(emptyList<Float>(), hints)
        drive(200)
        assertEquals(listOf(60f), hints)
    }

    @Test
    fun aMapNothingMovesOnGivesItBack() {
        drive(60)
        pass(2_500)
        assertEquals(listOf(60f, 0f), hints)
        assertEquals("nothing left running", 0, posted.size)
        drive(60)
        assertEquals(listOf(60f, 0f, 60f), hints)
    }

    @Test
    fun slowStepsNeedNoRate() {
        drive(60, every = 500)
        assertEquals(emptyList<Float>(), hints)
    }

    @Test
    fun aFingerEndsItAtOnceAndForAWhile() {
        drive(60)
        rate.busy()
        assertEquals(listOf(60f, 0f), hints)
        // Vehicles drive on while the finger moves the glass, and for a moment after.
        repeat(50) {
            pass(16)
            rate.busy()
            rate.stepped()
        }
        assertEquals(listOf(60f, 0f), hints)
        drive(25)
        assertEquals(listOf(60f, 0f), hints)
        drive(20)
        assertEquals(listOf(60f, 0f, 60f), hints)
    }

    @Test
    fun aNewSurfaceIsToldAgain() {
        drive(60)
        rate.surfaceCreated()
        drive(60)
        assertEquals(listOf(60f, 60f), hints)
    }
}
