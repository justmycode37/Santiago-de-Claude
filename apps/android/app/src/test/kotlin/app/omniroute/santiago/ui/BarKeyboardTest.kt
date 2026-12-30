package app.omniroute.santiago.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotFocused
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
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

/** The bottom bar's three tabs under a keyboard or D-pad. */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class BarKeyboardTest {
    @get:org.junit.Rule val applicationRules = app.omniroute.santiago.kante.SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    /** Every tap the bar acted on reports here exactly once. */
    private var presses = 0

    /** Key-down events on their way to the bar, repeats of a held key included. */
    private var downs = 0

    private val input =
        object : InputModeManager {
            var mode by mutableStateOf(InputMode.Keyboard)
            override val inputMode
                get() = mode

            override fun requestInputMode(inputMode: InputMode): Boolean {
                mode = inputMode
                return true
            }
        }

    private val tabs = listOf("Satellite", "Maps", "Settings")
    private val pressKeys = listOf(Key.Enter, Key.NumPadEnter, Key.Spacebar, Key.DirectionCenter)

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
        model.settings.setLiquidGlass(false)
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount(direction: LayoutDirection = LayoutDirection.Ltr, blocked: Boolean = false) {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides true,
                        LocalInputModeManager provides input,
                        LocalLayoutDirection provides direction,
                    ) {
                        val watch = Modifier.onPreviewKeyEvent {
                            if (it.type == KeyEventType.KeyDown) downs++
                            false
                        }
                        Box(Modifier.fillMaxSize().then(watch), contentAlignment = Alignment.BottomCenter) {
                            MapBottomBar(
                                model = model,
                                modifier = Modifier.keyboardOutOfReach(blocked),
                                onSettingsSettle = { presses++ },
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private fun tab(label: String) = ui.onNodeWithContentDescription(label)

    private fun popovers() = ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)

    private fun press(key: Key) {
        ui.onRoot().performKeyInput { pressKey(key) }
        ui.waitForIdle()
    }

    private fun down(key: Key) {
        ui.onRoot().performKeyInput { keyDown(key) }
        ui.waitForIdle()
    }

    private fun up(key: Key) {
        ui.onRoot().performKeyInput { keyUp(key) }
        ui.waitForIdle()
    }

    private fun walk(direction: LayoutDirection, forward: Key, backward: Key) {
        mount(direction)
        tab("Satellite").requestFocus().assertIsFocused()
        press(Key.Tab)
        tab("Maps").assertIsFocused()
        press(Key.Tab)
        tab("Settings").assertIsFocused()
        ui.onRoot().performKeyInput { withKeyDown(Key.ShiftLeft) { pressKey(Key.Tab) } }
        ui.waitForIdle()
        tab("Maps").assertIsFocused()
        press(backward)
        tab("Satellite").assertIsFocused()
        press(forward)
        tab("Maps").assertIsFocused()
        press(forward)
        tab("Settings").assertIsFocused()
        assertEquals("Moving the focus presses nothing", 0, presses)
    }

    @Test
    fun tabAndArrowsWalkTheBar() = walk(LayoutDirection.Ltr, forward = Key.DirectionRight, backward = Key.DirectionLeft)

    @Test
    fun inRightToLeftTheArrowsStayPhysical() {
        walk(LayoutDirection.Rtl, forward = Key.DirectionLeft, backward = Key.DirectionRight)
        fun x(label: String) = tab(label).fetchSemanticsNode().boundsInRoot.center.x
        assertTrue(x("Satellite") > x("Maps") && x("Maps") > x("Settings"))
    }

    @Test
    fun aHeldKeyPressesOnceWhenItIsLetGo() {
        mount()
        for (label in tabs) {
            for (key in pressKeys) {
                tab(label).requestFocus().assertIsFocused()
                val before = presses
                downs = 0
                down(key)
                ui.onRoot().performKeyInput { advanceEventTime(2_000L) }
                ui.waitForIdle()
                assertTrue("The held key must repeat, got $downs", downs > 1)
                assertEquals("$label pressed while held", before, presses)
                up(key)
                assertEquals("$label after one press", before + 1, presses)
            }
        }
    }

    @Test
    fun onlyTheKeyThatWentDownOnATabPressesIt() {
        mount()
        // Let go on another tab than it went down on.
        tab("Satellite").requestFocus()
        down(Key.Enter)
        tab("Maps").requestFocus().assertIsFocused()
        up(Key.Enter)
        assertEquals(0, presses)

        // Two keys down at once are one press.
        down(Key.Enter)
        down(Key.Spacebar)
        up(Key.Spacebar)
        assertEquals(0, presses)
        up(Key.Enter)
        assertEquals(1, presses)
    }

    @Test
    fun theActiveMapsAndSettingsCanBePressedAgain() {
        mount()
        for (label in tabs) {
            tab(label)
                .assertHasClickAction()
                .assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button))
        }

        tab("Maps").assertIsSelected().requestFocus()
        press(Key.Enter)
        popovers().assertCountEquals(1)
        tab("Maps").assertIsFocused()
        press(Key.Enter)
        popovers().assertCountEquals(0)

        tab("Settings").requestFocus()
        press(Key.DirectionCenter)
        assertEquals(Panel.Settings, model.panel)
        tab("Settings").assertIsSelected().assertIsFocused()
        press(Key.DirectionCenter)
        assertEquals(Panel.Settings, model.panel)
        assertEquals(4, presses)
    }

    @Test
    fun aBlockedBarTakesNeitherFocusNorKeys() {
        mount(blocked = true)
        for (label in tabs) {
            tab(label).requestFocus().assertIsNotFocused()
        }
        press(Key.Enter)
        assertEquals(0, presses)
    }

    @Test
    fun aTouchTapStillPressesOnceAndTakesNoFocus() {
        input.mode = InputMode.Touch
        mount()
        tab("Satellite").performTouchInput {
            down(center)
            up()
        }
        ui.waitForIdle()
        assertEquals(1, presses)
        assertTrue(model.satellite)
        tab("Satellite").assertIsNotFocused()

        // TalkBack's click takes the same way as before.
        tab("Satellite").performSemanticsAction(SemanticsActions.OnClick)
        ui.waitForIdle()
        assertEquals(2, presses)
    }

    @Test
    fun theRingShowsOnlyToAKeyboard() {
        mount()
        val bounds = tab("Settings").fetchSemanticsNode().boundsInRoot
        val view = (ui.onRoot().fetchSemanticsNode().root as ViewRootForTest).view

        // One pixel on the ring's top edge: 4dp of margin, then 2dp of line, at one pixel per dp.
        fun pixel(): Int = ui.runOnIdle {
            val image = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(image))
            image.getPixel(bounds.center.x.toInt(), bounds.top.toInt() + 5)
        }

        val bare = pixel()
        tab("Settings").requestFocus().assertIsFocused()
        ui.waitForIdle()
        val ring = pixel()
        assertNotEquals("No ring for the keyboard", bare, ring)
        assertTrue("The ring must stand out on the light bar", android.graphics.Color.red(ring) < 0x60)

        ui.runOnIdle { input.mode = InputMode.Touch }
        ui.waitForIdle()
        assertEquals("A ring under touch", bare, pixel())

        ui.runOnIdle { input.mode = InputMode.Keyboard }
        tab("Maps").requestFocus()
        ui.waitForIdle()
        assertEquals("The ring stayed behind", bare, pixel())
    }
}
