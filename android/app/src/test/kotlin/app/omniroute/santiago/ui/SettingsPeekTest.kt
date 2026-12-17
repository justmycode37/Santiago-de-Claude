package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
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
    @get:Rule
    val ui = createEmptyComposeRule()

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

        val frameClock = object : MonotonicFrameClock {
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
            assertTrue("Expected in-flight abort slide in (0, 0.5), got $midAbort", midAbort > 0.02f && midAbort < 0.48f)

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
        assertTrue("Expected abort settle to move right ($abortStartX -> $abortMidX)", abortMidX > abortStartX + 20f && abortMidX < 408f)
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
        assertTrue("Commit release must settle from finger position without jumping to 0: x=$commitReleaseX", commitReleaseX > 120f)
        ui.mainClock.advanceTimeBy(48L)
        val commitMidX = peekSurfacePosition().x
        assertTrue("Expected commit settle toward 0 ($commitReleaseX -> $commitMidX)", commitMidX > 4f && commitMidX < commitReleaseX - 20f)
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
        assertTrue("Expected RTL tab order Settings < Maps < Satellite", settingsCenter.x < mapsCenter.x && mapsCenter.x < satCenter.x)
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
        assertTrue("Expected horizontal Back close in flight, got x=$closingMidX", closingMidX > 40f && closingMidX < 380f)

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
        assertTrue("Pulling Maps up while Settings is open should shift Settings horizontally", peekSurfacePosition().x > 200f)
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

        // Toggling Experimental alternative settings ON inside open Settings keeps it steady at x=0 and shows 3-tab bar
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Experimental alternative settings"))
        ui.onNodeWithText("Experimental alternative settings").performScrollTo().performClick()
        ui.waitForIdle()
        assertTrue(model.settings.prefs.alternativeSettings)
        assertEquals(0f, peekSurfacePosition().x, 1f)
        ui.onNodeWithContentDescription("Maps").assertIsDisplayed()

        // Toggling it back OFF hides the 3-tab bar and closes Settings cleanly via Close button
        ui.onNodeWithText("Experimental alternative settings").performScrollTo().performClick()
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
}
