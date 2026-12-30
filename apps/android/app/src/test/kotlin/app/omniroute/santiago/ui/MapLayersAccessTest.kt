package app.omniroute.santiago.ui

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotFocused
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.test.withKeyDown
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import kante.v1.Line
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The map layers over the real [Santiago] app: what they block for touch is out of reach for TalkBack and the keyboard
 * too, and pin mode and the line explorer, which take the bar away, take them with it.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapLayersAccessTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val barTabs = listOf("Satellite", "Maps", "Settings")

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        // Without a running service Compose answers for any id with a blank node, whether TalkBack gets it or not.
        shadowOf(activity.getSystemService(AccessibilityManager::class.java)).apply {
            setEnabled(true)
            setTouchExplorationEnabled(true)
            setEnabledAccessibilityServiceList(listOf(AccessibilityServiceInfo()))
        }
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.setLiquidGlass(false)
    }

    private fun mount(keyboard: Boolean = false, motion: Boolean = false) {
        host.get().setContent {
            val input = if (keyboard) KeyboardMode else LocalInputModeManager.current
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides !motion,
                        LocalInputModeManager provides input,
                    ) {
                        Santiago(model, false)
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private object KeyboardMode : InputModeManager {
        override val inputMode
            get() = InputMode.Keyboard

        override fun requestInputMode(inputMode: InputMode) = inputMode == InputMode.Keyboard
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun popovers() = ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)

    private fun dismissTargets() = ui.onAllNodesWithContentDescription("Map layers")

    private fun openLayers() {
        ui.onNodeWithContentDescription("Maps").performSemanticsAction(SemanticsActions.OnClick)
        ui.waitForIdle()
        popovers().assertCountEquals(1)
    }

    private fun SemanticsNodeInteraction.id(): Int = fetchSemanticsNode().id

    /** What TalkBack is offered. It asks this provider, which leaves out what is completely covered. */
    private fun provider(): AccessibilityNodeProvider {
        val root = ui.onRoot().fetchSemanticsNode().root as ViewRootForTest
        return ui.runOnIdle { checkNotNull(root.view.accessibilityNodeProvider) }
    }

    private fun offered(id: Int): AccessibilityNodeInfo? {
        val provider = provider()
        return ui.runOnIdle { provider.createAccessibilityNodeInfo(id) }
    }

    private fun click(id: Int): Boolean {
        val provider = provider()
        return ui.runOnIdle { provider.performAction(id, AccessibilityNodeInfo.ACTION_CLICK, null) }
    }

    /** Every control under the bar that TalkBack can use while the layers are closed. */
    private fun controlsUnderTheBar(): Set<Int> {
        val tabs = barTabs.map { ui.onNodeWithContentDescription(it).id() }.toSet()
        return ui.onAllNodes(hasClickAction())
            .fetchSemanticsNodes()
            .map { it.id }
            .filter { it !in tabs && offered(it) != null }
            .toSet()
    }

    private fun focused(): Set<Int> = ui.onAllNodes(isFocused()).fetchSemanticsNodes().map { it.id }.toSet()

    private fun node(id: Int) = ui.onNode(SemanticsMatcher("id $id") { it.id == id })

    private fun press(key: Key) {
        ui.onRoot().performKeyInput { pressKey(key) }
        ui.waitForIdle()
    }

    /** Tabs on from wherever the focus is, both ways round, and returns every stop. None may be in [under]. */
    private fun tabAround(under: Set<Int>): Set<Int> {
        val visited = mutableSetOf<Int>()
        for (backwards in listOf(false, true)) {
            repeat(30) {
                ui.onRoot().performKeyInput {
                    if (backwards) withKeyDown(Key.ShiftLeft) { pressKey(Key.Tab) } else pressKey(Key.Tab)
                }
                ui.waitForIdle()
                val now = focused()
                assertTrue("Tab went underneath: $now", now.none { it in under })
                visited += now
            }
        }
        return visited
    }

    @Test
    fun pinModeClosesTheLayersAndCancellingDoesNotBringThemBack() {
        mount()
        openLayers()

        ui.runOnIdle { model.pinTarget = true }
        ui.waitForIdle()
        ui.onNodeWithText("Choose a starting point").assertIsDisplayed()
        popovers().assertCountEquals(0)
        dismissTargets().assertCountEquals(0)

        ui.runOnIdle { model.back() }
        ui.waitForIdle()
        assertNull(model.pinTarget)
        assertNull(model.panel)
        // A scrim left over here would swallow the next tap on the map.
        popovers().assertCountEquals(0)
        dismissTargets().assertCountEquals(0)
        assertFalse(
            SemanticsProperties.StateDescription in ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().config,
        )
        assertNotNull(offered(ui.onNodeWithText("Search places").id()))

        // And they still open the usual way afterwards.
        openLayers()
    }

    @Test
    fun talkBackGetsTheLayersTheBarAndAWayToCloseButNothingUnderneath() {
        mount()
        // A node for an id that is nowhere means no service is running, and nothing below would prove anything.
        assertNull(offered(Int.MAX_VALUE))
        val search = ui.onNodeWithText("Search places").id()
        val under = controlsUnderTheBar()
        assertTrue("Search must be among $under", search in under)

        openLayers()

        under.forEach { id ->
            assertNull("Control $id is offered under the layers", offered(id))
            assertFalse("Control $id can be activated under the layers", click(id))
        }
        assertNull(model.panel)
        assertNull(model.waitingFor)
        barTabs.forEach { assertNotNull(it, offered(ui.onNodeWithContentDescription(it).id())) }
        // The same click reaches a switch of the layers.
        val vehicles = ui.onNodeWithText("Live vehicles").id()
        assertNotNull(offered(vehicles))
        val shown = model.settings.prefs.liveVehicles
        assertTrue(click(vehicles))
        ui.waitForIdle()
        assertEquals(!shown, model.settings.prefs.liveVehicles)

        val dismiss = ui.onNodeWithContentDescription("Map layers")
        val scrim = dismiss.id()
        val action = dismiss.fetchSemanticsNode().config.getOrNull(SemanticsActions.OnClick)
        assertTrue("The way to close must say what it does", action?.label == "Close")
        assertNotNull(offered(scrim))
        assertTrue(click(scrim))
        ui.waitForIdle()

        popovers().assertCountEquals(0)
        assertNull(model.panel)
        under.forEach { assertNotNull("Control $it must come back", offered(it)) }
        // And what was refused under the layers acts again.
        assertTrue(click(search))
        ui.waitForIdle()
        assertTrue("Search did not open: ${model.panel}", model.panel is Panel.Search)
    }

    @Test
    fun keyboardPassesByWhatTheLayersCoverAndCanCloseThem() {
        mount(keyboard = true)
        val under = controlsUnderTheBar()
        val focusable = under.filter { id ->
            if (SemanticsActions.RequestFocus !in node(id).fetchSemanticsNode().config) return@filter false
            node(id).requestFocus()
            ui.waitForIdle()
            id in focused()
        }
        assertTrue("Nothing under the bar takes the keyboard even without layers", focusable.isNotEmpty())

        // Opening takes the focus off a control it covers.
        node(focusable.first()).requestFocus().assertIsFocused()
        openLayers()
        assertTrue("Focus stayed underneath", focused().none { it in under })
        press(Key.Tab)
        assertTrue(
            "Tab led nowhere or underneath: ${focused()}",
            focused().isNotEmpty() && focused().none { it in under },
        )

        focusable.forEach { node(it).requestFocus().assertIsNotFocused() }

        val scrim = ui.onNodeWithContentDescription("Map layers").id()
        ui.onNodeWithText("Live vehicles").requestFocus().assertIsFocused()
        val visited = tabAround(under)
        assertTrue("Tab never reached the way to close: $visited", scrim in visited)

        ui.onNodeWithContentDescription("Map layers").requestFocus().assertIsFocused()
        press(Key.Enter)

        popovers().assertCountEquals(0)
        node(focusable.first()).requestFocus().assertIsFocused()
    }

    @Test
    fun enterOnMapsOpensTheLayersKeepsTheFocusAndClosesThemAgain() {
        mount(keyboard = true)
        val under = controlsUnderTheBar()
        val maps = ui.onNodeWithContentDescription("Maps")
        maps.requestFocus().assertIsFocused()

        press(Key.Enter)
        popovers().assertCountEquals(1)
        maps.assertIsFocused()
        press(Key.Enter)
        popovers().assertCountEquals(0)
        dismissTargets().assertCountEquals(0)
        maps.assertIsFocused()

        // With the focus left on the bar, Tab still passes by what the layers cover and gets to them.
        press(Key.Enter)
        val scrim = ui.onNodeWithContentDescription("Map layers").id()
        val vehicles = ui.onNodeWithText("Live vehicles").id()
        val visited = tabAround(under)
        assertTrue("Tab from Maps missed the layers: $visited", scrim in visited && vehicles in visited)
    }

    @Test
    fun layersPulledUpOverSettingsTakeTheKeyboardOffTheLeavingPage() {
        mount(keyboard = true, motion = true)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()
        ui.onNodeWithText("New to Switzerland").performScrollTo().requestFocus().assertIsFocused()
        val newcomer = model.settings.prefs.newcomer

        // A short flick opens the layers with the page still mostly there. Stop while it slides out from under them.
        ui.mainClock.autoAdvance = false
        ui.onNodeWithContentDescription("Maps").performTouchInput {
            swipeUp(startY = centerY, endY = centerY - 40f, durationMillis = 60)
        }
        repeat(3) { ui.mainClock.advanceTimeByFrame() }
        assertNull(model.panel)
        popovers().assertCountEquals(1)
        ui.onRoot().performKeyInput { pressKey(Key.Enter) }
        ui.mainClock.advanceTimeByFrame()
        assertEquals("Enter still reached the page", newcomer, model.settings.prefs.newcomer)
    }

    @Test
    fun theLineExplorerClosesTheLayersAndLeavingItDoesNotBringThemBack() {
        mount()
        openLayers()

        ui.runOnIdle { model.explorer.explore(Line.newBuilder().setName("S1").build(), emptyList(), null) }
        ui.waitForIdle()
        assertTrue(model.explorer.active)
        popovers().assertCountEquals(0)
        dismissTargets().assertCountEquals(0)

        ui.runOnIdle { model.back() }
        ui.waitForIdle()
        assertFalse(model.explorer.active)
        popovers().assertCountEquals(0)
        dismissTargets().assertCountEquals(0)
        assertFalse(
            SemanticsProperties.StateDescription in ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().config,
        )
        assertNotNull(offered(ui.onNodeWithText("Search places").id()))

        // And they still open the usual way afterwards.
        openLayers()
    }
}
