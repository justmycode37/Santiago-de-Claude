package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.NATIVE_GLASS_APPEARANCE_KEY
import app.omniroute.santiago.storage.NATIVE_LIQUID_GLASS_KEY
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private const val PAGE_TAG = "overlay-page"

/**
 * [AppearanceOverlay] under interrupts, on a paused clock: turning round never drops the sheet, only the side the
 * overlay is heading to can be reached, and the editor leaves the composition once it has slid away.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AppearanceOverlayMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var settings: Settings
    private lateinit var overlay: AppearanceOverlay
    private var open by mutableStateOf(false)
    private var closes = 0
    private var pageBacks = 0
    private var pageTaps = 0

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        settings = Settings(NativeStorage(host.get())).apply { load() }
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    /** Buttons take keyboard focus only outside touch mode, which Robolectric does not leave by itself. */
    private object KeyboardMode : InputModeManager {
        override val inputMode
            get() = InputMode.Keyboard

        override fun requestInputMode(inputMode: InputMode) = inputMode == InputMode.Keyboard
    }

    /** A stand-in for Settings under the editor, wired as the app wires it. */
    private fun mount(
        reducedMotion: Boolean = false,
        keyboard: Boolean = false,
        onUnhandledKey: (Key) -> Unit = {},
    ) {
        host.get().setContent {
            SantiagoTheme("en", false) {
                val input = if (keyboard) KeyboardMode else LocalInputModeManager.current
                CompositionLocalProvider(
                    LocalReducedMotion provides reducedMotion,
                    LocalInputModeManager provides input,
                ) {
                    val shown = rememberAppearanceOverlay(open, reducedMotion)
                    SideEffect { overlay = shown }
                    // Older than the editor's handler, so it only gets Back once the editor has let go of it.
                    BackHandler { pageBacks++ }
                    Box(
                        Modifier.fillMaxSize().onKeyEvent {
                            onUnhandledKey(it.key)
                            false
                        },
                    ) {
                        Box(Modifier.fillMaxSize().concealedBy(shown)) {
                            Box(
                                Modifier.align(Alignment.TopCenter)
                                    .fillMaxWidth()
                                    .height(56.dp)
                                    .testTag(PAGE_TAG)
                                    .clickable { pageTaps++ },
                            )
                        }
                        AppearanceEditorHost(
                            shown,
                            settings,
                            onClose = {
                                closes++
                                open = false
                            },
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
    }

    private fun frames(count: Int) = repeat(count) { frame() }

    /** 800 ms, well past either way. */
    private fun settle() = frames(50)

    private fun advanceUntil(what: String, reached: () -> Boolean) {
        repeat(40) {
            if (reached()) return
            frame()
        }
        fail("never reached: $what")
    }

    private fun aim(value: Boolean) {
        open = value
        frames(2)
    }

    private fun pressBack() {
        host.get().onBackPressedDispatcher.onBackPressed()
        frames(2)
    }

    private fun tapDone() {
        // Unmerged: a leaving editor is off accessibility but still on screen.
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG, useUnmergedTree = true).performTouchInput {
            down(center)
            up()
        }
        frame()
    }

    /** Where the stand-in page has its control, whatever the semantics tree says about it. */
    private fun tapPage() {
        ui.onRoot().performTouchInput {
            down(Offset(centerX, 28f))
            up()
        }
        frame()
    }

    /** Sheets on screen, reachable or not. */
    private fun composed() =
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG, useUnmergedTree = true).fetchSemanticsNodes().size

    /** Nodes named [tag] that accessibility can reach. */
    private fun reachable(tag: String) = ui.onAllNodesWithTag(tag).fetchSemanticsNodes().size

    private fun assertOnlyEditorReachable() {
        assertEquals(1, composed())
        assertEquals(1, reachable(GLASS_EDITOR_DONE_TAG))
        assertEquals(0, reachable(PAGE_TAG))
    }

    private fun assertOnlyPageReachable() {
        assertEquals(0, reachable(GLASS_EDITOR_DONE_TAG))
        assertEquals(1, reachable(PAGE_TAG))
    }

    /** Runs the way out frame by frame: the sheet stays until it is all but gone and never jumps there. */
    private fun assertSlidesAway() {
        var last = overlay.progress
        repeat(60) {
            frame()
            val now = overlay.progress
            assertTrue("Jumped from $last to $now", abs(now - last) < 0.3f)
            last = now
            if (!overlay.present) {
                assertTrue("Dropped while still shown at $now", now < 0.1f)
                frame()
                assertEquals(0, composed())
                return
            }
            assertEquals("Sheet gone at $now", 1, composed())
        }
        fail("never left")
    }

    @Test
    fun backDuringTheWayInSlidesOutFromWhereTheSheetStands() {
        mount()
        aim(true)
        advanceUntil("part of the way in") { overlay.progress > 0.4f }
        val before = overlay.progress
        assertTrue("Already arrived at $before", before < 0.97f)
        assertOnlyEditorReachable()

        pressBack()
        assertEquals(1, closes)
        assertFalse(overlay.open)
        assertTrue("Dropped on turning round", overlay.present)
        assertEquals(1, composed())
        assertTrue("Fell from $before to ${overlay.progress}", overlay.progress > before - 0.3f)
        assertOnlyPageReachable()

        // Leaving, the editor has given Back up.
        pressBack()
        assertEquals(1, closes)
        assertEquals(1, pageBacks)
        assertSlidesAway()
    }

    @Test
    fun reopeningAndBackDuringItKeepTheSameSheet() {
        mount()
        aim(true)
        settle()
        // Only leaving the composition drops a preview, so it tells whether this stays one editor.
        val preview = GlassAppearance(frost = 0.9f)
        settings.previewGlassAppearance(preview)

        aim(false)
        advanceUntil("part of the way out") { overlay.progress < 0.6f }
        var before = overlay.progress
        aim(true)
        assertTrue(overlay.open && overlay.present)
        assertTrue("Jumped from $before to ${overlay.progress}", abs(overlay.progress - before) < 0.3f)
        assertOnlyEditorReachable()

        // Back while the reopening is still under way.
        before = overlay.progress
        assertTrue("Already arrived at $before", before < 0.97f)
        pressBack()
        assertEquals(1, closes)
        assertTrue("Dropped on turning round", overlay.present)
        assertEquals(1, composed())
        assertTrue("Jumped from $before to ${overlay.progress}", abs(overlay.progress - before) < 0.3f)
        assertOnlyPageReachable()

        aim(true)
        assertOnlyEditorReachable()
        settle()
        assertEquals(1f, overlay.progress, 0f)
        assertEquals(preview, settings.glassAppearance)
        tapDone()
        assertEquals(2, closes)
        assertEquals(0, pageBacks)
    }

    @Test
    fun touchesCountOnlyOnceTheSheetHasArrived() {
        mount()
        aim(true)
        advanceUntil("most of the way in") { overlay.progress > 0.6f }
        assertTrue("Already arrived at ${overlay.progress}", overlay.progress < 0.97f)
        tapDone()
        tapPage()
        assertEquals("Done answered before the sheet arrived", 0, closes)
        assertEquals(0, pageTaps)

        settle()
        tapPage()
        assertEquals(0, pageTaps)
        tapDone()
        assertEquals(1, closes)

        advanceUntil("leaving") { overlay.progress < 0.85f }
        tapDone()
        assertEquals("A leaving sheet must take no presses", 1, closes)
        // Above the sheet on its way out, the page is live again.
        tapPage()
        assertEquals(1, pageTaps)
    }

    @Test
    fun theWayOutEndsWithTheEditorDisposed() {
        mount()
        assertEquals(0, composed())
        aim(true)
        settle()
        settings.previewGlassAppearance(GlassAppearance(frost = 0.9f))

        aim(false)
        assertOnlyPageReachable()
        assertSlidesAway()
        assertFalse(overlay.open)
        assertFalse(overlay.present)
        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertOnlyPageReachable()

        pressBack()
        tapPage()
        assertEquals(0, closes)
        assertEquals(1, pageBacks)
        assertEquals(1, pageTaps)
    }

    @Test
    fun reducedMotionArrivesAndLeavesWithNothingInBetween() {
        mount(reducedMotion = true)

        fun step(value: Boolean) {
            open = value
            repeat(4) {
                frame()
                val at = overlay.progress
                assertTrue("Passed through $at", at == 0f || at == 1f)
            }
            assertEquals(if (value) 1f else 0f, overlay.progress, 0f)
            assertEquals(value, overlay.present)
            assertEquals(if (value) 1 else 0, composed())
        }

        step(true)
        assertOnlyEditorReachable()
        // Arrived, so touches count at once.
        tapDone()
        assertEquals(1, closes)
        step(false)
        assertOnlyPageReachable()

        step(true)
        host.get().onBackPressedDispatcher.onBackPressed()
        assertEquals(2, closes)
        step(false)
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun confirmKeysDuringDismissalDoNotActivateSwitchPresetOrReset() {
        val raw = host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        fun saved() = GlassAppearance.decode(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null))
        val custom = GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f, tone = GlassTone.Dark, calm = true)
        fun choice(name: String) =
            ui.onNode(hasText(name) and SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected))

        settings.setLiquidGlass(true)
        settings.setGlassAppearance(custom)
        mount(keyboard = true)

        // Sanity check: while open, keyboard confirmation still activates controls normally.
        ui.mainClock.autoAdvance = true
        open = true
        ui.waitForIdle()
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput {
            keyDown(Key.Enter)
            keyUp(Key.Enter)
        }
        ui.waitForIdle()
        assertFalse("Switch should toggle on Enter while open", settings.liquidGlass)
        ui.onRoot().performKeyInput {
            keyDown(Key.Enter)
            keyUp(Key.Enter)
        }
        ui.waitForIdle()
        assertTrue("Switch should toggle back on Enter while open", settings.liquidGlass)

        // 1) Still-focused switch: Enter held before Back, released during dismissal; plus fresh NumPadEnter during
        // dismissal.
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { keyDown(Key.Enter) }
        ui.waitForIdle()
        assertTrue("KeyDown alone must not toggle the switch", settings.liquidGlass)

        ui.mainClock.autoAdvance = false
        pressBack()
        assertFalse(overlay.open)
        assertTrue(overlay.present)
        assertOnlyPageReachable()
        ui.onRoot().performKeyInput { keyUp(Key.Enter) }
        frames(2)
        assertTrue("Releasing Enter during dismissal must not toggle the switch", settings.liquidGlass)
        assertTrue("Editor should still be dismissing", overlay.present && !overlay.open)
        ui.onRoot().performKeyInput {
            keyDown(Key.NumPadEnter)
            keyUp(Key.NumPadEnter)
        }
        frames(2)
        assertTrue("Pressing NumPadEnter during dismissal must not toggle the switch", settings.liquidGlass)
        assertSlidesAway()
        assertTrue(settings.liquidGlass)
        assertEquals("1", raw.getString(NATIVE_LIQUID_GLASS_KEY, null))
        assertEquals(custom, saved())

        // 2) Still-focused preset: Space held before Back, released during dismissal; plus fresh Space during
        // dismissal.
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { settings.setLiquidGlass(false) }
        open = true
        ui.waitForIdle()
        choice("Soft").requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { keyDown(Key.Spacebar) }
        ui.waitForIdle()
        assertFalse(settings.liquidGlass)
        assertEquals(custom, settings.glassAppearance)

        ui.mainClock.autoAdvance = false
        pressBack()
        assertFalse(overlay.open)
        assertTrue(overlay.present)
        ui.onRoot().performKeyInput { keyUp(Key.Spacebar) }
        frames(2)
        assertFalse("Releasing Space during dismissal must not turn on glass via preset", settings.liquidGlass)
        assertEquals("Releasing Space during dismissal must not overwrite tuning", custom, settings.glassAppearance)
        assertTrue("Editor should still be dismissing", overlay.present && !overlay.open)
        ui.onRoot().performKeyInput {
            keyDown(Key.Spacebar)
            keyUp(Key.Spacebar)
        }
        frames(2)
        assertFalse(settings.liquidGlass)
        assertEquals(custom, settings.glassAppearance)
        assertSlidesAway()
        assertFalse(raw.contains(NATIVE_LIQUID_GLASS_KEY))
        assertEquals(custom, saved())

        // 3) Still-focused Reset glass button: DPAD center held before Back, released during dismissal; Back still
        // reaches page.
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { settings.setLiquidGlass(true) }
        open = true
        ui.waitForIdle()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertIsEnabled().requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { keyDown(Key.DirectionCenter) }
        ui.waitForIdle()
        assertEquals(custom, settings.glassAppearance)

        ui.mainClock.autoAdvance = false
        val backsBefore = pageBacks
        pressBack()
        assertFalse(overlay.open)
        assertTrue(overlay.present)
        ui.onRoot().performKeyInput { keyUp(Key.DirectionCenter) }
        frames(2)
        assertEquals("Releasing DPAD center during dismissal must not reset glass", custom, settings.glassAppearance)
        assertEquals(custom, saved())
        assertTrue("Editor should still be dismissing", overlay.present && !overlay.open)
        ui.onRoot().performKeyInput {
            keyDown(Key.Enter)
            keyUp(Key.Enter)
        }
        frames(2)
        assertEquals("Pressing Enter during dismissal must not reset glass", custom, settings.glassAppearance)
        pressBack()
        assertEquals("Back during dismissal must still reach the underlying page", backsBefore + 1, pageBacks)
        assertSlidesAway()
        assertEquals(custom, settings.glassAppearance)
        assertEquals(custom, saved())
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun keyUpAfterCloseDoesNotMutateAndBackKeyPassesThroughDuringDismissal() {
        val raw = host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        fun saved() = GlassAppearance.decode(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null))
        val custom = GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f, tone = GlassTone.Dark, calm = true)
        val unhandledKeys = mutableListOf<Key>()

        settings.setLiquidGlass(true)
        settings.setGlassAppearance(custom)
        mount(keyboard = true, onUnhandledKey = { unhandledKeys += it })

        // While dismissing with Reset focused, hardware Key.Back passes through unconsumed while Enter is gated.
        ui.mainClock.autoAdvance = true
        open = true
        ui.waitForIdle()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertIsEnabled().requestFocus().assertIsFocused()

        ui.mainClock.autoAdvance = false
        pressBack()
        assertFalse(overlay.open)
        assertTrue(overlay.present)
        unhandledKeys.clear()
        ui.onRoot().performKeyInput { pressKey(Key.Back) }
        frames(2)
        assertTrue("Key.Back must pass through unconsumed during dismissal", Key.Back in unhandledKeys)
        unhandledKeys.clear()
        ui.onRoot().performKeyInput { pressKey(Key.Enter) }
        frames(2)
        assertFalse("Key.Enter must be consumed during dismissal", Key.Enter in unhandledKeys)
        assertEquals(custom, settings.glassAppearance)
        assertSlidesAway()

        // Holding Enter before close and releasing it after the editor has fully closed mutates neither editor nor
        // page.
        ui.mainClock.autoAdvance = true
        open = true
        ui.waitForIdle()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertIsEnabled().requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { keyDown(Key.Enter) }
        ui.waitForIdle()

        ui.mainClock.autoAdvance = false
        pressBack()
        assertSlidesAway()
        assertFalse(overlay.present)
        assertEquals(0, composed())

        ui.mainClock.autoAdvance = true
        ui.onRoot().performKeyInput { keyUp(Key.Enter) }
        ui.waitForIdle()
        assertEquals(custom, settings.glassAppearance)
        assertEquals(custom, saved())
        assertEquals("Key-up after close must not activate the underlying page", 0, pageTaps)

        // Keyboard navigation and confirmation on the underlying page work normally after close.
        ui.onNodeWithTag(PAGE_TAG).requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertEquals(1, pageTaps)
    }
}
