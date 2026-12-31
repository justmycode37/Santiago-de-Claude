package app.omniroute.santiago.ui

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.kante.SharedRules
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsPeekTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mountSantiago(rtl: Boolean = false, reducedMotion: Boolean = false) {
        host.get().setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark) {
                    CompositionLocalProvider(
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                        LocalReducedMotion provides reducedMotion,
                    ) {
                        Santiago(model, dark)
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private fun flushPausedFrame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun finishPausedSettle() {
        ui.mainClock.advanceTimeBy(320L)
        repeat(2) { flushPausedFrame() }
    }

    private fun peekSurfacePosition(): Offset =
        ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNode().positionInRoot

    private fun barCursorCenterX(): Float =
        ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center.x

    private fun barHintCenterX(): Float =
        ui.onNodeWithTag(BAR_HINT_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center.x

    private fun finishCursorSettle() {
        ui.mainClock.advanceTimeBy(BAR_CURSOR_SETTLE_MS.toLong() + 40L)
        repeat(2) { flushPausedFrame() }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun pureHorizontalSettingsPeekMathAndSettleControllerMatchWeb() = runTest {
        // LTR vs RTL 3-tab bar drag mapping (0..2)
        assertEquals(0f, barDragPosition(50f, 300f, rtl = false), 0.001f)
        assertEquals(1f, barDragPosition(150f, 300f, rtl = false), 0.001f)
        assertEquals(2f, barDragPosition(250f, 300f, rtl = false), 0.001f)

        assertEquals(2f, barDragPosition(50f, 300f, rtl = true), 0.001f)
        assertEquals(1f, barDragPosition(150f, 300f, rtl = true), 0.001f)
        assertEquals(0f, barDragPosition(250f, 300f, rtl = true), 0.001f)

        // Reveal spans Maps..Settings (1..2 -> 0..1)
        assertEquals(0f, settingsRevealForPosition(0.2f), 0.001f)
        assertEquals(0f, settingsRevealForPosition(1.0f), 0.001f)
        assertEquals(0.4f, settingsRevealForPosition(1.4f), 0.001f)
        assertEquals(1f, settingsRevealForPosition(2.0f), 0.001f)

        // Fast initial fade: min(1, reveal * 8)
        assertEquals(0f, settingsPeekAlpha(0f), 0.001f)
        assertEquals(0.4f, settingsPeekAlpha(0.05f), 0.001f)
        assertEquals(1f, settingsPeekAlpha(0.125f), 0.001f)
        assertEquals(1f, settingsPeekAlpha(0.75f), 0.001f)

        // Horizontal offset mirrors across LTR (+width -> 0) and RTL (-width -> 0)
        assertEquals(400f, settingsHorizontalOffsetPx(0f, 400f, rtl = false), 0.001f)
        assertEquals(160f, settingsHorizontalOffsetPx(0.6f, 400f, rtl = false), 0.001f)
        assertEquals(0f, settingsHorizontalOffsetPx(1f, 400f, rtl = false), 0.001f)
        assertEquals(-400f, settingsHorizontalOffsetPx(0f, 400f, rtl = true), 0.001f)
        assertEquals(-160f, settingsHorizontalOffsetPx(0.6f, 400f, rtl = true), 0.001f)
        assertEquals(0f, settingsHorizontalOffsetPx(1f, 400f, rtl = true), 0.001f)
        // The page's edge stands on whole pixels: between two it would leave a column half page and half map.
        assertEquals(590f, settingsHorizontalOffsetPx(0.4537f, 1080f, rtl = false), 0f)
        assertEquals(-590f, settingsHorizontalOffsetPx(0.4537f, 1080f, rtl = true), 0f)

        val frameClock =
            object : MonotonicFrameClock {
                private var nanos = 0L

                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    nanos += 16_000_000L
                    return onFrame(nanos)
                }
            }
        val dispatcher = StandardTestDispatcher(testScheduler)
        val animScope = CoroutineScope(dispatcher + frameClock)
        try {
            val state = SettingsPeekState()

            // Dragging between Satellite and Maps (0f) while closed does not start preview
            state.preview(0f, settingsOpen = false)
            assertFalse(state.peeking)
            assertFalse(state.active)

            // Crossing past Maps starts preview with fast initial fade; returning to 0f keeps gesture active
            state.preview(0.05f, settingsOpen = false)
            assertTrue(state.peeking)
            assertEquals(0.05f, state.slide, 0.001f)
            assertEquals(0.4f, state.alpha, 0.001f)

            state.preview(0f, settingsOpen = false)
            assertTrue(state.peeking)
            assertEquals(0f, state.slide, 0.001f)
            assertEquals(0f, state.alpha, 0.001f)

            // Settle to 0 from 0.5f animates smoothly and can be interrupted mid-flight toward 1f
            state.preview(0.5f, settingsOpen = false)
            state.settleTo(open = false, reducedMotion = false, scope = animScope)
            assertFalse(state.peeking)
            assertTrue(state.settling)
            runCurrent()
            assertEquals(0.5f, state.slide, 0.001f)

            advanceTimeBy(64L)
            val midAbort = state.slide
            assertTrue(
                "Expected in-flight abort slide in (0, 0.5), got $midAbort",
                midAbort > 0.02f && midAbort < 0.48f,
            )

            // Interrupt mid-abort by retargeting to open (1f) without jumping back to 0f
            state.settleTo(open = true, reducedMotion = false, scope = animScope)
            runCurrent()
            assertEquals(midAbort, state.slide, 0.02f)
            advanceTimeBy(64L)
            assertTrue("Expected slide to reverse upward from $midAbort, got ${state.slide}", state.slide > midAbort)

            advanceTimeBy(300L)
            runCurrent()
            assertFalse(state.settling)
            assertEquals(1f, state.slide, 0.001f)
            assertEquals(1f, state.alpha, 0.001f)

            // Reduced motion snaps immediately without settling frames
            state.preview(0.4f, settingsOpen = true)
            state.settleTo(open = false, reducedMotion = true, scope = animScope)
            assertFalse(state.settling)
            assertEquals(0f, state.slide, 0.001f)
            assertEquals(0f, state.alpha, 0.001f)
        } finally {
            animScope.cancel()
        }
    }

    @Test
    fun horizontalPeekFollowsFingerAndSettlesSmoothlyOnAbortCommitAndOpenPeekBack() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        mountSantiago()

        val mapsNode = ui.onNodeWithContentDescription("Maps")
        val settingsNode = ui.onNodeWithContentDescription("Settings")
        val mapsCenter = mapsNode.fetchSemanticsNode().boundsInRoot.center
        val settingsCenter = settingsNode.fetchSemanticsNode().boundsInRoot.center
        val stepX = settingsCenter.x - mapsCenter.x
        assertTrue(stepX > 50f)

        ui.mainClock.autoAdvance = false

        // 1. Peek from Map (pos = 1.4 -> reveal = 0.4, rounds to Maps): horizontal only, inert to a11y
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.4f, 0f))
        }
        flushPausedFrame()
        assertNull(model.panel)
        val peekNode = ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNode()
        assertTrue(SemanticsProperties.HideFromAccessibility in peekNode.config)
        assertEquals(0f, peekNode.positionInRoot.y, 0.5f)
        assertEquals(412f * 0.6f, peekNode.positionInRoot.x, 8f)

        // Release on Maps half -> smooth horizontal abort settle to +412f (no flash at x=0)
        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        assertNull(model.panel)
        val abortStartX = peekSurfacePosition().x
        assertTrue("Abort release must not flash to full screen: x=$abortStartX", abortStartX > 220f)
        ui.mainClock.advanceTimeBy(48L)
        val abortMidX = peekSurfacePosition().x
        assertTrue(
            "Expected abort settle to move right ($abortStartX -> $abortMidX)",
            abortMidX > abortStartX + 20f && abortMidX < 408f,
        )
        finishPausedSettle()
        ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertDoesNotExist()

        // 2. Peek from Map past midpoint (pos = 1.6 -> reveal = 0.6, rounds to Settings) -> commit & glide to 0f
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.6f, 0f))
        }
        flushPausedFrame()
        val commitDragPos = peekSurfacePosition()
        assertEquals(0f, commitDragPos.y, 0.5f)
        assertEquals(412f * 0.4f, commitDragPos.x, 8f)

        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        assertEquals(Panel.Settings, model.panel)
        val commitReleaseX = peekSurfacePosition().x
        assertTrue(
            "Commit release must settle from finger position without jumping to 0: x=$commitReleaseX",
            commitReleaseX > 120f,
        )
        ui.mainClock.advanceTimeBy(48L)
        val commitMidX = peekSurfacePosition().x
        assertTrue(
            "Expected commit settle toward 0 ($commitReleaseX -> $commitMidX)",
            commitMidX > 4f && commitMidX < commitReleaseX - 20f,
        )
        finishPausedSettle()
        assertEquals(0f, peekSurfacePosition().x, 1f)
        assertFalse(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNode().config,
        )

        // 3. Scroll Settings, peek all the way to Satellite (reveal = 0), and drag back to Settings: preserves scroll
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Reset all settings"))
        ui.onNodeWithText("Reset all settings").assertIsDisplayed()

        ui.mainClock.autoAdvance = false
        val openSettingsTab = ui.onNodeWithContentDescription("Settings")
        openSettingsTab.performTouchInput {
            down(center)
            moveTo(center - Offset(stepX * 1.8f, 0f))
        }
        flushPausedFrame()
        // At Satellite preview (pos ~ 0.2 -> reveal = 0), Settings stays off-screen at +412f instead of snapping back
        assertEquals(412f, peekSurfacePosition().x, 4f)
        assertEquals(Panel.Settings, model.panel)

        // Drag back to Settings and release -> keeps Settings open & preserves scroll position
        openSettingsTab.performTouchInput {
            moveTo(center)
            up()
        }
        finishPausedSettle()
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        assertEquals(Panel.Settings, model.panel)
        assertFalse(model.satellite)
        ui.onNodeWithText("Reset all settings").assertIsDisplayed()
    }

    @Test
    fun rtlMirrorsThreeTabBarDragAndSlidesSettingsFromLeftEdge() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        mountSantiago(rtl = true)

        val satCenter = ui.onNodeWithContentDescription("Satellite").fetchSemanticsNode().boundsInRoot.center
        val mapsCenter = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
        val settingsCenter = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center
        assertTrue(
            "Expected RTL tab order Settings < Maps < Satellite",
            settingsCenter.x < mapsCenter.x && mapsCenter.x < satCenter.x,
        )
        val toSettings = settingsCenter - mapsCenter // negative X in RTL

        ui.mainClock.autoAdvance = false
        val mapsNode = ui.onNodeWithContentDescription("Maps")
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + toSettings * 0.55f)
        }
        flushPausedFrame()
        val rtlPeekPos = peekSurfacePosition()
        assertEquals(0f, rtlPeekPos.y, 0.5f)
        assertEquals(-412f * 0.45f, rtlPeekPos.x, 10f)

        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        assertEquals(Panel.Settings, model.panel)
        val releaseX = peekSurfacePosition().x
        assertTrue("Expected negative RTL offset before settle completes, got $releaseX", releaseX < -100f)
        ui.mainClock.advanceTimeBy(48L)
        val midX = peekSurfacePosition().x
        assertTrue("Expected RTL settle toward 0 ($releaseX -> $midX)", midX > releaseX + 20f && midX < -4f)
        finishPausedSettle()
        assertEquals(0f, peekSurfacePosition().x, 1f)
    }

    @Test
    fun cancelledTouchBackInterruptAndMapLayersPullPreserveState() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        mountSantiago()

        val mapsNode = ui.onNodeWithContentDescription("Maps")
        val settingsCenter = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center
        val mapsCenter = mapsNode.fetchSemanticsNode().boundsInRoot.center
        val stepX = settingsCenter.x - mapsCenter.x

        ui.mainClock.autoAdvance = false

        // Cancelled touch during uncommitted peek aborts cleanly back to Map
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.7f, 0f))
        }
        flushPausedFrame()
        assertTrue(peekSurfacePosition().x < 200f)
        mapsNode.performTouchInput { cancel() }
        flushPausedFrame()
        assertNull(model.panel)
        ui.mainClock.advanceTimeBy(48L)
        assertTrue(peekSurfacePosition().x > 160f)
        finishPausedSettle()
        ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertDoesNotExist()

        // Tap Settings opens horizontally; system Back settles horizontally closed and can be interrupted
        ui.onNodeWithContentDescription("Settings").performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        assertEquals(Panel.Settings, model.panel)
        finishPausedSettle()
        assertEquals(0f, peekSurfacePosition().x, 1f)

        // Cancelled touch while peeking back from open Settings settles back to open Settings
        val settingsTab = ui.onNodeWithContentDescription("Settings")
        settingsTab.performTouchInput {
            down(center)
            moveTo(center - Offset(stepX * 0.65f, 0f))
        }
        flushPausedFrame()
        assertTrue(peekSurfacePosition().x > 200f)
        settingsTab.performTouchInput { cancel() }
        finishPausedSettle()
        assertEquals(Panel.Settings, model.panel)
        assertEquals(0f, peekSurfacePosition().x, 1f)

        // System Back triggers horizontal close; tapping Settings mid-close interrupts and reopens smoothly
        host.get().onBackPressedDispatcher.onBackPressed()
        repeat(2) { flushPausedFrame() }
        assertNull(model.panel)
        ui.mainClock.advanceTimeBy(48L)
        val closingMidX = peekSurfacePosition().x
        assertTrue(
            "Expected horizontal Back close in flight, got x=$closingMidX",
            closingMidX > 40f && closingMidX < 380f,
        )

        ui.onNodeWithContentDescription("Settings").performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        assertEquals(Panel.Settings, model.panel)
        val interruptedX = peekSurfacePosition().x
        assertEquals(closingMidX, interruptedX, 25f)
        finishPausedSettle()
        assertEquals(0f, peekSurfacePosition().x, 1f)

        // Pulling up on Maps while Settings is open reveals Map layers and closes Settings on release
        ui.onNodeWithContentDescription("Maps").performTouchInput {
            down(center)
            moveTo(center - Offset(0f, 52f))
        }
        flushPausedFrame()
        assertTrue(
            "Pulling Maps up while Settings is open should shift Settings horizontally",
            peekSurfacePosition().x > 200f,
        )
        ui.onNodeWithContentDescription("Maps").performTouchInput { up() }
        finishPausedSettle()
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()

        assertNull(model.panel)
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        host.get().onBackPressedDispatcher.onBackPressed()
        ui.waitForIdle()
        ui.onNodeWithText("Map layers").assertDoesNotExist()
    }

    @Test
    fun normalModeAlternativeToggleReducedMotionAndAccessibilitySemanticsWork() {
        // 1. Standard mode (alternativeSettings = false): opens via More -> Settings without horizontal bar offset
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        mountSantiago()

        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Settings").performClick()
        ui.waitForIdle()
        assertEquals(Panel.Settings, model.panel)
        assertEquals(0f, peekSurfacePosition().x, 1f)

        // Toggling Bottom map bar (experimental) ON inside open Settings keeps it steady at x=0 and shows 3-tab bar
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Bottom map bar (experimental)"))
        ui.onNodeWithText("Bottom map bar (experimental)").performScrollTo().performClick()
        ui.waitForIdle()
        assertTrue(model.settings.prefs.alternativeSettings)
        assertEquals(0f, peekSurfacePosition().x, 1f)
        ui.onNodeWithContentDescription("Maps").assertIsDisplayed()

        // Toggling it back OFF hides the 3-tab bar and closes Settings cleanly via Close button
        ui.onNodeWithText("Bottom map bar (experimental)").performScrollTo().performClick()
        ui.waitForIdle()
        assertFalse(model.settings.prefs.alternativeSettings)
        ui.onNodeWithContentDescription("Maps").assertDoesNotExist()
        ui.onNodeWithContentDescription("Close").performClick()
        ui.waitForIdle()
        assertNull(model.panel)

        // 2. Reduced motion + TalkBack semantic activation in alternative mode snap immediately
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        mountSantiago(reducedMotion = true)

        ui.mainClock.autoAdvance = false
        ui.onNodeWithContentDescription("Settings").performSemanticsAction(SemanticsActions.OnClick)
        flushPausedFrame()
        assertEquals(Panel.Settings, model.panel)
        assertEquals(0f, peekSurfacePosition().x, 1f)

        ui.onNodeWithContentDescription("Maps").performSemanticsAction(SemanticsActions.OnClick)
        flushPausedFrame()
        assertNull(model.panel)
        ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertDoesNotExist()
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun barCursorStateContinuesFromReleaseCancelAndMidSettleRegrab() = runTest {
        assertEquals(MapBarTab.Settings, barTabForState(satellite = false, settingsOpen = true))
        assertEquals(MapBarTab.Satellite, barTabForState(satellite = true, settingsOpen = false))
        assertEquals(MapBarTab.Maps, barTabForState(satellite = false, settingsOpen = false))
        assertEquals(28.dp, settingsBottomClearance(alternativeSettings = false))
        assertEquals(98.dp, settingsBottomClearance(alternativeSettings = true))

        val frameClock =
            object : MonotonicFrameClock {
                private var nanos = 0L

                override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                    delay(16L)
                    nanos += 16_000_000L
                    return onFrame(nanos)
                }
            }
        val animScope = CoroutineScope(StandardTestDispatcher(testScheduler) + frameClock)
        try {
            val cursor = BarCursorState(initialPosition = 2f)

            // 1. Partial drag from Settings (2) to Maps half (1.38) then release -> settles from 1.38 toward 1
            cursor.dragTo(1.38f)
            assertTrue(cursor.dragging)
            assertEquals(1.38f, cursor.position, 0.001f)

            cursor.settleTo(1f, reducedMotion = false, scope = animScope)
            assertFalse(cursor.dragging)
            assertTrue(cursor.settling)
            runCurrent()
            assertEquals(1.38f, cursor.position, 0.001f)

            // First frame records start time (playTime = 0), second frame moves strictly toward 1.0
            advanceTimeBy(16L)
            runCurrent()
            assertEquals(1.38f, cursor.position, 0.001f)
            advanceTimeBy(16L)
            runCurrent()
            val afterFirstStep = cursor.position
            assertTrue(
                "Expected step left from 1.38 toward 1.0, got $afterFirstStep",
                afterFirstStep < 1.38f && afterFirstStep >= 0.9f,
            )

            // 2. Re-grab mid-settle and retarget toward Settings (2.0) -> starts from current animated value
            val midFlight = cursor.position
            cursor.settleTo(2f, reducedMotion = false, scope = animScope)
            runCurrent()
            assertEquals(midFlight, cursor.position, 0.001f)
            advanceTimeBy(32L)
            runCurrent()
            assertTrue(
                "Expected reversal right from $midFlight toward 2.0, got ${cursor.position}",
                cursor.position > midFlight,
            )

            // 3. Re-grab mid-settle with a direct drag -> cancels settle and tracks finger, then settles from there
            cursor.dragTo(1.72f)
            assertTrue(cursor.dragging)
            assertFalse(cursor.settling)
            assertEquals(1.72f, cursor.position, 0.001f)
            cursor.settleTo(2f, reducedMotion = false, scope = animScope)
            advanceTimeBy(16L)
            runCurrent()
            assertEquals(1.72f, cursor.position, 0.001f)
            advanceTimeBy(400L)
            runCurrent()
            assertFalse(cursor.settling)
            assertEquals(2f, cursor.position, 0.001f)

            // 4. Cancelled drag from Maps (1) to 1.65 settles back to 1 from 1.65 without jumping
            cursor.snap(1f)
            cursor.dragTo(1.65f)
            cursor.settleTo(1f, reducedMotion = false, scope = animScope)
            advanceTimeBy(16L)
            runCurrent()
            assertEquals(1.65f, cursor.position, 0.001f)
            advanceTimeBy(16L)
            runCurrent()
            assertTrue(
                "Expected cancel settle left from 1.65 toward 1.0, got ${cursor.position}",
                cursor.position < 1.65f,
            )
            advanceTimeBy(400L)
            runCurrent()
            assertEquals(1f, cursor.position, 0.001f)

            // 5. Reduced motion snaps immediately
            cursor.dragTo(1.45f)
            cursor.settleTo(2f, reducedMotion = true, scope = animScope)
            assertFalse(cursor.settling)
            assertEquals(2f, cursor.position, 0.001f)
        } finally {
            animScope.cancel()
        }
    }

    @Test
    fun pillAndTooltipContinueFromReleaseWithoutJumpingBackToOrigin() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.push(Panel.Settings)
        mountSantiago()

        val mapsCenter = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
        val settingsCenter = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center
        val stepX = settingsCenter.x - mapsCenter.x
        assertTrue(stepX > 50f)
        assertEquals(settingsCenter.x, barCursorCenterX(), 2f)

        ui.mainClock.autoAdvance = false

        // 1. Drag from Settings left to pos ~ 1.38 (Maps) and release: first frame stays at release offset, never jumps
        // back to Settings
        val settingsNode = ui.onNodeWithContentDescription("Settings")
        settingsNode.performTouchInput {
            down(center)
            moveTo(center - Offset(stepX * 0.62f, 0f))
        }
        // Let the 120ms hint fade-in cross 0.01f while holding the finger in place
        repeat(4) { flushPausedFrame() }
        val dragPillX = barCursorCenterX()
        val dragHintX = barHintCenterX()
        assertTrue(
            "Pill should follow finger left of Settings: $dragPillX vs ${settingsCenter.x}",
            dragPillX < settingsCenter.x - stepX * 0.4f,
        )
        assertTrue(
            "Hint should follow finger left of Settings: $dragHintX vs ${settingsCenter.x}",
            dragHintX < settingsCenter.x - stepX * 0.4f,
        )

        settingsNode.performTouchInput { up() }
        flushPausedFrame()
        assertNull(model.panel)
        val releasePillX = barCursorCenterX()
        val releaseHintX = barHintCenterX()
        assertEquals("Pill jumped on first frame after release", dragPillX, releasePillX, 2f)
        assertEquals("Tooltip jumped on first frame after release", dragHintX, releaseHintX, 2f)

        // Next frame advances strictly left toward Maps (never back right toward Settings)
        flushPausedFrame()
        val stepPillX = barCursorCenterX()
        assertTrue(
            "Pill moved wrong way after release: $releasePillX -> $stepPillX (maps=${mapsCenter.x})",
            stepPillX < releasePillX - 1f,
        )
        finishCursorSettle()
        assertEquals(mapsCenter.x, barCursorCenterX(), 2f)

        // 2. Cancelled drag from Maps right to pos ~ 1.65: stays at release offset on first frame, then settles back to
        // Maps
        val mapsNode = ui.onNodeWithContentDescription("Maps")
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.65f, 0f))
        }
        flushPausedFrame()
        val cancelDragX = barCursorCenterX()
        assertTrue(cancelDragX > mapsCenter.x + stepX * 0.4f)
        mapsNode.performTouchInput { cancel() }
        flushPausedFrame()
        assertNull(model.panel)
        assertEquals("Pill jumped on first frame after cancel", cancelDragX, barCursorCenterX(), 2f)
        flushPausedFrame()
        assertTrue(
            "Pill should settle left after cancel: $cancelDragX -> ${barCursorCenterX()}",
            barCursorCenterX() < cancelDragX - 1f,
        )
        finishCursorSettle()
        assertEquals(mapsCenter.x, barCursorCenterX(), 2f)

        // 3. Re-grab mid-settle continues from current animated position without jumping
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.62f, 0f))
        }
        flushPausedFrame()
        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        flushPausedFrame()
        val midSettleX = barCursorCenterX()
        assertTrue(
            "Expected pill mid-settle between Maps and Settings, got $midSettleX",
            midSettleX > mapsCenter.x + 10f && midSettleX < settingsCenter.x - 1f,
        )

        // Touch Maps mid-settle while heading right to Settings -> reverses from midSettleX without snapping
        mapsNode.performTouchInput { down(center) }
        flushPausedFrame()
        assertEquals("Pill jumped on mid-settle re-grab", midSettleX, barCursorCenterX(), 2f)
        mapsNode.performTouchInput { up() }
        finishCursorSettle()
        assertEquals(mapsCenter.x, barCursorCenterX(), 2f)

        // 4. Short drag fallback from Maps to pos ~ 1.32 settles back to Maps from 1.32
        mapsNode.performTouchInput {
            down(center)
            moveTo(center + Offset(stepX * 0.32f, 0f))
        }
        flushPausedFrame()
        val shortDragX = barCursorCenterX()
        assertTrue(shortDragX > mapsCenter.x + stepX * 0.15f)
        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        assertNull(model.panel)
        assertEquals("Pill jumped on short drag fallback", shortDragX, barCursorCenterX(), 2f)
        finishCursorSettle()
        assertEquals(mapsCenter.x, barCursorCenterX(), 2f)
    }

    @Test
    fun settingsBottomRowClearsFloatingBarAndSubpagesHideBar() {
        model.settings.chooseTheme("dark")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.push(Panel.Settings)
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        mountSantiago()

        // Simulate a 48dp 3-button bottom navigation bar inset (mdpi: 1dp = 1px)
        val decor = host.get().window.decorView
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                .build()
        ViewCompat.dispatchApplyWindowInsets(decor, insets)
        ui.waitForIdle()

        val list = ui.onNodeWithTag("settings-list")
        list.performScrollToNode(hasText("Map credits"))
        list.performTouchInput { swipeUp() }
        ui.waitForIdle()

        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val lastRowBounds = ui.onNodeWithText("Map credits").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected floating bar bottom (${barBounds.bottom}) to sit above the 48dp nav inset + 10dp margin",
            barBounds.bottom <= 892f - 56f,
        )
        assertTrue(
            "Expected last Settings row bottom (${lastRowBounds.bottom}) to clear bar top (${barBounds.top}) by at least 26px",
            lastRowBounds.bottom <= barBounds.top - 26f,
        )

        System.getProperty("santiago.uiDir")?.let(::File)?.let { dir ->
            dir.mkdirs()
            val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
            File(dir, "settings_bottom_clearance_dark.png").outputStream().use {
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)
            }
        }

        // Reachable subpages hide the floating bar
        ui.runOnIdle { model.push(Panel.Addons) }
        ui.waitForIdle()
        ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
        ui.runOnIdle { model.back() }
        ui.runOnIdle { model.push(Panel.Language) }
        ui.waitForIdle()
        ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
    }
}
