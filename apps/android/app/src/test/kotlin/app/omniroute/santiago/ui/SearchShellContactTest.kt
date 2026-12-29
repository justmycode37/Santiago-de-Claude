package app.omniroute.santiago.ui

import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What a finger does to the shared plate, frame by frame and without any UI. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SearchShellContactTest {
    private val left = Offset(0.2f, 0.5f)
    private val right = Offset(0.8f, 0.5f)

    private fun contactTest(block: TestScope.(ShellContact) -> Unit) = runTest {
        val clock =
            object : MonotonicFrameClock {
                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    return onFrame(testScheduler.currentTime * 1_000_000L)
                }
            }
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler) + clock)
        try {
            block(ShellContact(scope).apply { enable(true) })
        } finally {
            scope.cancel()
        }
    }

    private fun TestScope.pass(ms: Long) {
        advanceTimeBy(ms)
        runCurrent()
    }

    @Test
    fun aHeldFingerSettlesAndAReleasedOneSwingsOnceThenSleeps() = contactTest { contact ->
        assertEquals(0f, contact.strength, 0f)
        assertFalse(contact.running)
        assertTrue(contact.press(this, left))
        assertEquals("No flash: it starts from nothing", 0f, contact.strength, 0f)
        pass(1000L)
        assertEquals(CONTACT_PEAK, contact.strength, 0.001f)
        assertFalse("Nothing runs under a finger held still", contact.running)
        contact.move(this, right)
        assertEquals(right, contact.focus)
        assertFalse("A finger that moves needs no animation", contact.running)

        contact.release(this)
        var lowest = 1f
        repeat(70) {
            pass(16L)
            assertTrue(contact.strength in 0f..1f)
            lowest = minOf(lowest, contact.swell)
        }
        assertTrue("A small swing, was $lowest", lowest in -0.2f..-0.05f)
        assertFalse(contact.running)
        assertEquals(0f, contact.swell, 0f)
    }

    @Test
    fun aTapWithinOneFrameStillShows() = contactTest { contact ->
        contact.press(this, left)
        contact.release(this)
        var strongest = 0f
        repeat(70) {
            pass(16L)
            strongest = maxOf(strongest, contact.strength)
        }
        assertTrue("was $strongest", strongest in 0.1f..0.6f)
        assertEquals(0f, contact.strength, 0f)
        assertFalse(contact.running)
    }

    @Test
    fun caughtAgainElsewhereTheBulgeRunsOverWithoutAJump() = contactTest { contact ->
        contact.press(this, left)
        pass(500L)
        contact.release(this)
        pass(48L)
        val strength = contact.strength
        assertTrue("Still giving, was $strength", strength > 0.1f)

        contact.press(this, right)
        assertEquals("The same strength", strength, contact.strength, 0f)
        assertEquals("The same place", left.x, contact.focus.x, 0.001f)
        var last = contact.focus.x
        repeat(40) {
            pass(16L)
            assertTrue("Jumped from $last to ${contact.focus.x}", abs(contact.focus.x - last) < 0.2f)
            last = contact.focus.x
        }
        assertEquals(right, contact.focus)
        pass(600L)
        assertEquals(CONTACT_PEAK, contact.strength, 0.001f)
        assertFalse(contact.running)
    }

    @Test
    fun theFirstFingerKeepsThePlateUntilItLeaves() = contactTest { contact ->
        val other = Any()
        assertTrue(contact.press(this, left))
        assertFalse(contact.press(other, right))
        contact.move(other, right)
        contact.release(other)
        pass(1000L)
        assertEquals(left, contact.focus)
        assertEquals(CONTACT_PEAK, contact.strength, 0.001f)
        contact.release(this)
        assertTrue(contact.press(other, right))
    }

    @Test
    fun switchedOffItLetsGoAtOnceAndHearsNothing() = contactTest { contact ->
        contact.press(this, left)
        pass(200L)
        contact.enable(false)
        assertEquals(0f, contact.strength, 0f)
        assertFalse(contact.running)
        assertFalse(contact.press(this, right))
        contact.release(this)
        pass(200L)
        assertEquals(0f, contact.swell, 0f)
    }

    @Test
    fun aKeyPressIsToldFromAFingerAndItsRelease() = contactTest { contact ->
        assertFalse("Nothing touched it: not a pointer", contact.byPointer)
        contact.press(this, left)
        assertTrue(contact.byPointer)
        contact.key()
        assertTrue("A finger on the plate answers alone", contact.byPointer)
        contact.release(this)
        assertTrue("The field lets go after the finger: still no shade", contact.byPointer)
        contact.key()
        assertFalse(contact.byPointer)
    }

    @Test
    fun theStillShadeAnswersKeysAndReducedMotionButNotAFingerOnMovingGlass() {
        assertTrue("Key on moving glass", shellShaded(pressed = true, animated = true, byPointer = false))
        assertFalse("Finger on moving glass", shellShaded(pressed = true, animated = true, byPointer = true))
        assertTrue("Finger without motion or glass", shellShaded(pressed = true, animated = false, byPointer = true))
        assertTrue("Key without motion or glass", shellShaded(pressed = true, animated = false, byPointer = false))
        assertFalse(shellShaded(pressed = false, animated = false, byPointer = false))
    }

    @Test
    fun theNightShadeOnlyDeepensTheGlass() {
        val glass = Color(0xFF585856)
        assertTrue(SHELL_PRESS_SHADE_NIGHT.compositeOver(glass).luminance() < glass.luminance())
    }

    @Test
    fun theSwellMovesEveryEdgeByTheSameSmallAmount() {
        assertEquals(1f, shellSwell(0f, 380f, 1.25f), 0f)
        assertEquals(382.5f, 380f * shellSwell(1f, 380f, 1.25f), 0.01f)
        assertEquals(48.5f, 46f * shellSwell(1f, 46f, 1.25f), 0.01f)
        assertEquals("Nothing to scale", 1f, shellSwell(1f, 0f, 1.25f), 0f)
    }
}
