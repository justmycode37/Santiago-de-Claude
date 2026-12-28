package app.omniroute.santiago.ui

import androidx.compose.runtime.MonotonicFrameClock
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

/** Pure recognition and motion rules of the bottom bar, at density 1 on a 300 px bar (100 px tabs). */
class BarGestureTrackerTest {
    private val metrics = BarGestureMetrics(density = 1f)

    private fun touch(x: Float, y: Float = 30f, rtl: Boolean = false) =
        BarGestureTracker(metrics, x, y, barWidth = 300f, rtl = rtl)

    /** Moves in small steps like a real finger, returning every axis seen along the way. */
    private fun BarGestureTracker.glide(
        fromX: Float,
        fromY: Float,
        toX: Float,
        toY: Float,
        steps: Int = 20,
        panelShowing: Boolean = false,
    ): List<BarDragAxis> =
        (1..steps).map { i ->
            val t = i / steps.toFloat()
            moveTo(fromX + (toX - fromX) * t, fromY + (toY - fromY) * t, panelShowing)
        }

    @Test
    fun straightAndDiagonalThumbStartsOnMapsPullFromTheOutset() {
        for (dx in listOf(0f, -40f, 40f, -80f, 80f)) {
            val t = touch(150f)
            val seen = t.glide(150f, 30f, 150f + dx, -30f)
            assertEquals("dx=$dx", BarDragAxis.Up, seen.last())
            assertFalse("dx=$dx must not pass through a drag along the bar", BarDragAxis.Across in seen)
            assertFalse(t.crossed)
        }
    }

    @Test
    fun movementInsideSlopStaysATapAndMostlySidewaysStartsDragAlongTheBar() {
        val jitter = touch(150f)
        jitter.moveTo(154f, 27f, false)
        jitter.moveTo(147f, 34f, false)
        assertEquals(BarDragAxis.Pending, jitter.axis)

        for (toX in listOf(250f, 50f)) {
            val t = touch(150f)
            // A thumb arc rises a little on its way to the next tab.
            t.glide(150f, 30f, toX, 12f)
            assertEquals(BarDragAxis.Across, t.axis)
        }
    }

    @Test
    fun crossingFromEitherSideIntoMapsThenTurningUpBecomesAPullInBothLayoutDirections() {
        for (rtl in listOf(false, true)) for (startX in listOf(50f, 250f)) {
            val t = touch(startX, rtl = rtl)
            t.glide(startX, 30f, 150f, 30f)
            assertEquals(BarDragAxis.Across, t.axis)
            val turn = t.glide(150f, 30f, 150f, -40f)
            assertEquals("start=$startX rtl=$rtl", BarDragAxis.Up, turn.last())
            assertTrue(t.crossed)
            // The pull begins at the corner, not at the first touch or wherever it was recognised.
            assertEquals(30f, t.originY, 3f)
        }
    }

    @Test
    fun slidingTowardSettingsAndBackThenUpStillPulls() {
        val t = touch(150f)
        t.glide(150f, 30f, 235f, 30f)
        assertEquals(BarDragAxis.Across, t.axis)
        t.glide(235f, 30f, 170f, 30f)
        assertEquals(BarDragAxis.Across, t.axis)
        t.glide(170f, 30f, 175f, -20f)
        assertEquals(BarDragAxis.Up, t.axis)
    }

    @Test
    fun coarseSamplesOfAQuickTurnAreStillRecognised() {
        val t = touch(50f)
        t.moveTo(150f, 30f, false)
        assertEquals(BarDragAxis.Across, t.axis)
        t.moveTo(150f, -22f, false)
        assertEquals(BarDragAxis.Up, t.axis)
        val pull = BarPull(0f, t.originY, t.originSlop, metrics)
        assertEquals(52f / 64f, pull.moveTo(-22f), 0.001f)
    }

    @Test
    fun outerTabsAloneNeverStartAPull() {
        for (startX in listOf(50f, 250f)) {
            val straight = touch(startX)
            assertFalse(BarDragAxis.Up in straight.glide(startX, 30f, startX, -120f))

            // Dragging within the outer tab and then turning up is not a pull either.
            val within = touch(startX)
            within.glide(startX, 30f, startX + 25f, 30f)
            assertEquals(BarDragAxis.Across, within.axis)
            assertFalse(BarDragAxis.Up in within.glide(startX + 25f, 30f, startX + 25f, -120f))
        }
        // Climbing over the outer tab does not count as a pull the moment the finger grazes Maps.
        val graze = touch(80f)
        graze.glide(80f, 30f, 95f, 30f)
        graze.glide(95f, 30f, 97f, -40f)
        graze.moveTo(101f, -42f, false)
        assertEquals(BarDragAxis.Across, graze.axis)
    }

    @Test
    fun aDragAcrossTheWholeBarWithAThumbArcNeverPulls() {
        val t = touch(50f)
        val seen =
            (1..40).map { i ->
                val x = 50f + 5f * i
                val arc = 30f - 28f * (1f - ((x - 150f) / 100f) * ((x - 150f) / 100f))
                t.moveTo(x, arc, false)
            }
        assertFalse(BarDragAxis.Up in seen)
        assertEquals(BarDragAxis.Across, seen.last())
    }

    @Test
    fun aShortPullCanTurnSidewaysAndAnUndecidedStartRecovers() {
        val t = touch(150f)
        t.glide(150f, 30f, 150f, 16f)
        assertEquals(BarDragAxis.Up, t.axis)
        t.glide(150f, 16f, 220f, 16f)
        assertEquals(BarDragAxis.Across, t.axis)

        // A long pull keeps the panel even when the finger wanders sideways over it.
        val far = touch(150f)
        far.glide(150f, 30f, 150f, -40f)
        far.glide(150f, -40f, 280f, -40f)
        assertEquals(BarDragAxis.Up, far.axis)

        // Dipping down first does not kill the pull.
        val dip = touch(150f)
        dip.glide(150f, 30f, 150f, 42f)
        assertEquals(BarDragAxis.Ignore, dip.axis)
        dip.glide(150f, 42f, 150f, -20f)
        assertEquals(BarDragAxis.Up, dip.axis)

        // A steep start on an outer tab may still become a drag along the bar.
        val steep = touch(50f)
        steep.glide(50f, 30f, 53f, 20f)
        assertEquals(BarDragAxis.Ignore, steep.axis)
        steep.glide(53f, 20f, 120f, 20f)
        assertEquals(BarDragAxis.Across, steep.axis)
    }

    @Test
    fun anOpenPanelCanBePushedDownFromMapsButAClosedOneCannot() {
        val open = touch(150f)
        open.glide(150f, 30f, 150f, 50f, panelShowing = true)
        assertEquals(BarDragAxis.Up, open.axis)
        val closed = touch(150f)
        closed.glide(150f, 30f, 150f, 50f, panelShowing = false)
        assertEquals(BarDragAxis.Ignore, closed.axis)
    }

    @Test
    fun holdKeepsItsAimingGuardsAndOnlyAnIntentionalPullOpens() {
        val t = touch(150f)
        t.hold()
        t.moveTo(180f, 40f, true)
        assertEquals("Resting thumb wobble stays a hold", BarDragAxis.Pending, t.axis)
        t.moveTo(182f, 14f, true)
        assertEquals(BarDragAxis.Up, t.axis)
        assertFalse(t.heldPullOpens(14f))
        t.moveTo(240f, -20f, true)
        assertEquals("Reaching a switch sideways must keep aiming", BarDragAxis.Up, t.axis)
        assertTrue(t.heldPullOpens(-20f))
        assertFalse(t.heldPullOpens(28f))

        val away = touch(150f)
        away.hold()
        away.moveTo(195f, 26f, true)
        assertEquals(BarDragAxis.Across, away.axis)
    }

    @Test
    fun slopIsAbsorbedWithoutAStepAndGivenBackInFull() {
        assertEquals(0f, absorbDragSlop(8f, 8f, 24f), 0.001f)
        assertEquals(32f, absorbDragSlop(32f, 8f, 24f), 0.001f)
        assertEquals(-50f, absorbDragSlop(-50f, 8f, 24f), 0.001f)
        var last = 0f
        for (i in 0..200) {
            val now = absorbDragSlop(i * 0.25f, 8f, 24f)
            assertTrue(now >= last && now - last <= 0.25f * 32f / 24f + 0.001f)
            last = now
        }
    }

    @Test
    fun pullContinuesFromInFlightProgressAndReversesWithoutRetracingALongOverrun() {
        val regrab = BarPull(baseProgress = 0.4f, originY = 30f, slop = 8f, metrics = metrics)
        assertEquals(0.4f, regrab.moveTo(22f), 0.001f)
        assertEquals(0.9f, regrab.moveTo(-2f), 0.001f)
        assertEquals(0.4f, regrab.moveTo(30f), 0.001f)

        val long = BarPull(baseProgress = 0f, originY = 30f, slop = 8f, metrics = metrics)
        assertEquals(1f, long.moveTo(-220f), 0.001f)
        assertEquals("A relaxing thumb does not close it", 1f, long.moveTo(-185f), 0.001f)
        assertEquals(0.5f, long.moveTo(-148f), 0.001f)
        assertEquals(0f, long.moveTo(20f), 0.001f)
        assertEquals("Answers at once after bottoming out", 0.25f, long.moveTo(4f), 0.001f)
    }

    @Test
    fun releaseGoesToTheNearerEndUnlessItIsARealFlick() {
        val flick = metrics.flickVelocity
        assertTrue(barPullOpens(0.5f, 0f, flick))
        assertFalse(barPullOpens(0.49f, 0f, flick))
        assertTrue("Short fast pull", barPullOpens(0.2f, 900f, flick))
        assertFalse("Too short to mean it", barPullOpens(0.1f, 900f, flick))
        assertFalse("Thrown back down", barPullOpens(0.7f, -900f, flick))
        assertTrue("A quick jiggle keeps an open panel", barPullOpens(0.9f, -900f, flick))
    }

    @Test
    fun settingsLeavesInStepWithThePanelFromWhereverItWas() {
        assertEquals(0.6f, settingsRevealDuringPull(0.6f, 0f, 0f), 0.001f)
        assertEquals(0.3f, settingsRevealDuringPull(0.6f, 0f, 0.5f), 0.001f)
        assertEquals(0f, settingsRevealDuringPull(0.6f, 0f, 1f), 0.001f)
        assertEquals(0.6f, settingsRevealDuringPull(0.6f, 0.5f, 0.5f), 0.001f)
        assertEquals(0.6f, settingsRevealDuringPull(0.6f, 0.5f, 0.2f), 0.001f)
        assertEquals(0.6f, settingsRevealDuringPull(0.6f, 1f, 1f), 0.001f)
    }

    @Test
    fun rubberBandOnlyCountsTravelPastWhereTheFingerLanded() {
        assertEquals(-12f, barOutwardOvershoot(-42f, -30f), 0.001f)
        assertEquals(0f, barOutwardOvershoot(-10f, -30f), 0.001f)
        assertEquals(12f, barOutwardOvershoot(42f, 30f), 0.001f)
        assertEquals(-20f, barOutwardOvershoot(-20f, 0f), 0.001f)
    }

    // ------------------------------------------------------------------ motion

    private class TestFrameClock(private val periodMs: Long) : MonotonicFrameClock {
        private var nanos = 0L

        override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
            delay(periodMs)
            nanos += periodMs * 1_000_000L
            return onFrame(nanos)
        }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    private fun motionTest(periodMs: Long = 16L, body: suspend TestScope.(CoroutineScope) -> Unit) = runTest {
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler) + TestFrameClock(periodMs))
        try {
            body(scope)
        } finally {
            scope.cancel()
        }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    private fun TestScope.step(ms: Long) {
        advanceTimeBy(ms)
        runCurrent()
    }

    @Test
    fun panelReleaseIsMonotonicWithoutOvershootAndRepeatedTargetsDoNotRestartIt() = motionTest { scope ->
        val panel = LayersPanelState()
        panel.dragTo(0.55f)
        panel.settleTo(open = true, reducedMotion = false, scope = scope, releaseVelocity = 60f)
        assertEquals("Release keeps the finger's place", 0.55f, panel.progress, 0.0001f)
        var last = panel.progress
        repeat(60) {
            step(16L)
            // The recomposition after a release asks for the same end again.
            panel.settleTo(open = true, reducedMotion = false, scope = scope)
            assertTrue("$last -> ${panel.progress}", panel.progress >= last && panel.progress <= 1f)
            last = panel.progress
        }
        assertEquals(1f, panel.progress, 0f)
        assertFalse(panel.settling)
        assertTrue(panel.visible)
    }

    @Test
    fun aThumbRollingOffDownwardDoesNotDipAnOpeningPanel() = motionTest { scope ->
        val panel = LayersPanelState()
        panel.dragTo(0.7f)
        panel.settleTo(open = true, reducedMotion = false, scope = scope, releaseVelocity = -4f)
        repeat(30) {
            step(16L)
            assertTrue("${panel.progress}", panel.progress >= 0.7f)
        }
        assertEquals(1f, panel.progress, 0f)
    }

    @Test
    fun panelReversesFromHalfSettleAndRegrabKeepsItsPlace() = motionTest { scope ->
        val panel = LayersPanelState()
        panel.settleTo(open = true, reducedMotion = false, scope = scope)
        step(64L)
        val rising = panel.progress
        assertTrue("$rising", rising in 0.1f..0.9f)

        panel.settleTo(open = false, reducedMotion = false, scope = scope)
        assertEquals(rising, panel.progress, 0.0001f)
        var last = rising
        repeat(4) {
            step(16L)
            assertTrue("No jump while turning around: $last -> ${panel.progress}", abs(panel.progress - last) < 0.25f)
            last = panel.progress
        }
        assertTrue(panel.progress < 1f)

        val caught = panel.progress
        val pull = BarPull(caught, originY = 100f, slop = 8f, metrics = metrics)
        panel.dragTo(pull.moveTo(92f))
        assertEquals(caught, panel.progress, 0.0001f)
        step(100L)
        assertEquals("A caught panel rests under the finger", caught, panel.progress, 0.0001f)
        panel.settleTo(open = false, reducedMotion = false, scope = scope)
        step(800L)
        assertEquals(0f, panel.progress, 0f)
        assertFalse(panel.visible)
    }

    @Test
    fun panelMotionIsTheSameAt60And120Hz() {
        val samples =
            listOf(16L, 8L).map { period ->
                var value = 0f
                motionTest(period) { scope ->
                    val panel = LayersPanelState()
                    panel.settleTo(open = true, reducedMotion = false, scope = scope)
                    // One frame starts the clock; compare 64 ms of motion after it.
                    step(period + 64L)
                    value = panel.progress
                }
                value
            }
        assertEquals(samples[0], samples[1], 0.001f)
    }

    @Test
    fun reducedMotionSnapsThePanelAndReportsAHeldOpen() = motionTest { scope ->
        val panel = LayersPanelState()
        var reported = -1f
        panel.holdOpen(reducedMotion = true, scope = scope) { reported = it }
        assertEquals(1f, panel.progress, 0f)
        assertEquals(1f, reported, 0f)
        assertTrue(panel.tracking)
        panel.settleTo(open = false, reducedMotion = true, scope = scope)
        assertEquals(0f, panel.progress, 0f)
        assertFalse(panel.visible)
    }

    @Test
    fun settingsAndCursorGlideToAFingerThatLandsElsewhere() = motionTest { scope ->
        // Settings is open and the finger takes hold over Maps.
        val peek = SettingsPeekState(initialOpen = true)
        peek.grab(0f, reducedMotion = false, scope = scope)
        peek.preview(0f, settingsOpen = true)
        assertEquals(1f, peek.reveal, 0.0001f)
        var last = 1f
        repeat(20) {
            step(16L)
            assertTrue(peek.reveal <= last && last - peek.reveal < 0.25f)
            assertEquals("Opacity always belongs to the place", settingsPeekAlpha(peek.reveal), peek.alpha, 0f)
            last = peek.reveal
        }
        assertEquals(0f, peek.reveal, 0.02f)
        // From then on the page is exactly under the finger.
        step(400L)
        peek.preview(0.35f, settingsOpen = true)
        assertEquals(0.35f, peek.reveal, 0.0001f)

        val cursor = BarCursorState(initialPosition = 2f)
        cursor.grab(1f, reducedMotion = false, scope = scope)
        cursor.dragTo(1.1f, 0L)
        assertEquals("Finger travel counts at once, the gap does not", 2f, cursor.position, 0.11f)
        step(500L)
        assertEquals(1.1f, cursor.position, 0.001f)
        cursor.dragTo(1.4f, 0L)
        assertEquals(1.4f, cursor.position, 0.001f)
    }

    @Test
    fun settingsCaughtMidCloseKeepsPlaceAndOpacityAndCanReopen() = motionTest { scope ->
        val peek = SettingsPeekState(initialOpen = true)
        peek.settleTo(open = false, reducedMotion = false, scope = scope)
        step(64L)
        val caught = peek.reveal
        val alpha = peek.alpha
        assertTrue(caught in 0.05f..0.95f)
        peek.grab(0.9f, reducedMotion = false, scope = scope)
        peek.preview(0.9f, settingsOpen = false)
        assertEquals(caught, peek.reveal, 0.0001f)
        assertEquals(alpha, peek.alpha, 0.0001f)
        assertFalse(peek.settling)
        step(32L)
        val gliding = peek.reveal
        peek.settleTo(open = true, reducedMotion = false, scope = scope)
        assertEquals(gliding, peek.reveal, 0.0001f)
        step(400L)
        assertEquals(1f, peek.reveal, 0f)
        assertFalse(peek.active && peek.settling)
    }

    @Test
    fun cursorFlingArrivesWithoutLeavingTheBarAndKeepsFreshSpeed() = motionTest { scope ->
        val cursor = BarCursorState(initialPosition = 1f)
        cursor.dragTo(1.6f, 100_000_000L)
        cursor.dragTo(1.9f, 116_000_000L)
        cursor.settleTo(2f, reducedMotion = false, scope = scope, useSpring = true, releaseTimeNanos = 118_000_000L)
        repeat(60) {
            step(16L)
            assertTrue("${cursor.position}", cursor.position in 1.89f..2f)
        }
        assertEquals(2f, cursor.position, 0f)

        // Speed away from the target still carries before turning around.
        cursor.snap(0f)
        cursor.dragTo(0.8f, 200_000_000L)
        cursor.dragTo(1.2f, 232_000_000L)
        cursor.settleTo(1f, reducedMotion = false, scope = scope, useSpring = true, releaseTimeNanos = 240_000_000L)
        step(48L)
        assertTrue("${cursor.position}", cursor.position > 1.2f)
        step(1600L)
        assertEquals(1f, cursor.position, 0f)
    }

    @Test
    fun opaqueRevealIsContinuousForTheBarMaterial() {
        val peek = SettingsPeekState()
        assertEquals(0f, barOpaqueReveal(overSheet = false, settingsOpen = false, peekState = peek), 0f)
        peek.preview(0.03f, settingsOpen = false)
        assertEquals(0.03f, barOpaqueReveal(overSheet = false, settingsOpen = false, peekState = peek), 0.0001f)
        // Committing Settings does not step ahead of the page that is still sliding in.
        assertEquals(0.03f, barOpaqueReveal(overSheet = false, settingsOpen = true, peekState = peek), 0.0001f)
        assertEquals(1f, barOpaqueReveal(overSheet = true, settingsOpen = false, peekState = peek), 0f)
        assertEquals(1f, barOpaqueReveal(overSheet = false, settingsOpen = true, peekState = null), 0f)
    }
}
