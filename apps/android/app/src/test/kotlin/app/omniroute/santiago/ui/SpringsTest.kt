package app.omniroute.santiago.ui

import androidx.compose.runtime.MonotonicFrameClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SpringsTest {
    @Test
    fun aSpringStartsWhereItIsArrivesWithoutOvershootAndTakesOnSpeed() {
        val start = sampleSpring(1f, 0f, 0f, elapsedSec = 0f, omega = 24f)
        assertEquals(1f, start.value, 0.0001f)
        assertEquals(0f, start.velocity, 0.0001f)
        assertFalse(start.settled)

        val samples = (0..160).map { sampleSpring(1f, 0f, 0f, it * 0.01f, 24f) }
        assertTrue("Overshot to ${samples.minOf { it.value }}", samples.all { it.value >= 0f })
        assertTrue("Settled after ${samples.indexOfFirst { it.settled }} hundredths", samples[50].settled)

        // A kick on the target does not count as rest, and carries it past.
        assertFalse(sampleSpring(0f, 4f, 1f, 0f, 24f).settled)
        assertTrue(sampleSpring(0f, 4f, 1f, 0.05f, 24f).value > 1.05f)

        val safe = sampleSpring(Float.NaN, 0f, 2f, 0.1f, 24f)
        assertTrue(safe.settled)
        assertEquals(2f, safe.value, 0f)
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun aSpringValueTurnsRoundWhereItIsAndSleepsAtRest() = runTest {
        val clock =
            object : MonotonicFrameClock {
                private var nanos = 0L

                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    nanos += 16_000_000L
                    return onFrame(nanos)
                }
            }
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler) + clock)
        try {
            val spring = SpringValue(0f, omega = 24f)
            spring.retarget(1f, reducedMotion = false, scope = scope)
            assertTrue(spring.running)
            advanceTimeBy(80L)
            runCurrent()
            val mid = spring.value
            assertTrue("Under way, was $mid", mid in 0.1f..0.95f)

            spring.retarget(0f, reducedMotion = false, scope = scope)
            runCurrent()
            assertEquals(mid, spring.value, 0.01f)
            advanceTimeBy(1600L)
            runCurrent()
            assertFalse(spring.running)
            assertEquals(0f, spring.value, 0f)
            assertEquals(0f, spring.velocity, 0f)

            spring.retarget(1f, reducedMotion = true, scope = scope)
            assertFalse(spring.running)
            assertEquals(1f, spring.value, 0f)
        } finally {
            scope.cancel()
        }
    }
}
