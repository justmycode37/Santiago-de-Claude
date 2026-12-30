package app.omniroute.santiago.ui

import android.content.Context
import android.content.res.Configuration
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.NATIVE_GLASS_APPEARANCE_KEY
import app.omniroute.santiago.storage.NATIVE_LIQUID_GLASS_KEY
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

private const val CHOOSE = "Choose a look to turn on Liquid Glass."
private const val PAUSED = "Paused while Android high contrast is on. Your choice stays saved."
private const val TURN_ON = "Turn on Liquid Glass with this look"

/** Run with `-PsantiagoScreens` to save `build/reports/screens/glass_editor_*.png`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassAppearanceEditorTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var settings: Settings
    private var open by mutableStateOf(true)
    private var contrast by mutableStateOf(false)
    private var closed = 0
    private var mapTaps = 0

    /** What the map would be drawn with. */
    private var glassShown = false

    private val raw
        get() = host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    private val saved
        get() = GlassAppearance.decode(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null))

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        raw.edit().clear().commit()
        settings = Settings(NativeStorage(host.get())).apply { load() }
        settings.setLiquidGlass(true)
    }

    @After
    fun tearDown() {
        host.pause().stop().destroy()
    }

    /** The editor over a stand-in for the map with its search bar in the usual place. */
    private fun show(
        dark: Boolean = false,
        language: String = "en",
        fontScale: Float = 1f,
        highContrast: Boolean = false,
        reducedMotion: Boolean = false,
        keyboard: Boolean = false,
    ) {
        contrast = highContrast
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        host.get().setContent {
            SantiagoTheme(language, dark) {
                val config = Configuration(LocalConfiguration.current).apply { this.fontScale = fontScale }
                val input = if (keyboard) KeyboardMode else LocalInputModeManager.current
                CompositionLocalProvider(
                    LocalDensity provides Density(LocalDensity.current.density, fontScale),
                    LocalConfiguration provides config,
                    LocalReducedMotion provides reducedMotion,
                    LocalInputModeManager provides input,
                ) {
                    ProvideLiquidGlassPreference(settings, LiquidGlassPolicy(highContrastActive = contrast)) {
                        val glass = LocalLiquidGlassEnabled.current
                        SideEffect { glassShown = glass }
                        Box(Modifier.fillMaxSize().background(if (dark) Color(0xFF20242B) else Color(0xFFE9EEE4))) {
                            Canvas(Modifier.fillMaxSize().clickable { mapTaps++ }.focusable()) {
                                drawLine(
                                    Color(0xFFFFD34B),
                                    Offset(0f, 40f),
                                    Offset(size.width, 40f + size.width * 0.4f),
                                    9f,
                                )
                                drawLine(Color(0xFFFF7241), Offset(0f, 210f), Offset(size.width, 20f), 9f)
                                drawLine(Color(0xFF0A84FF), Offset(0f, 120f), Offset(size.width, 120f), 9f)
                            }
                            Box(
                                Modifier.safeDrawingPadding()
                                    .padding(12.dp)
                                    .widthIn(max = 420.dp)
                                    .fillMaxWidth()
                                    .height(56.dp)
                                    .testTag("search-bar")
                                    .liquidGlassSurface(GlassKind.BAR, 28.dp),
                            )
                            if (open) GlassAppearanceEditor(settings, onClose = { closed++ })
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        // "Done" and others come with the full dictionary, which would change widths half way through a test.
        if (language != "en") awaitExperienceDictionary(ui, host.get(), language)
    }

    /** Leaves the editor and comes back, as from Settings. */
    private fun reopen() {
        open = false
        ui.waitForIdle()
        open = true
        ui.waitForIdle()
    }

    /** A cutout or status bar and the navigation bar, in dp (mdpi: 1dp = 1px). */
    private fun systemBars(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) {
        val bars =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.systemBars(), Insets.of(left, top, right, bottom))
                .build()
        ViewCompat.dispatchApplyWindowInsets(host.get().window.decorView, bars)
        ui.waitForIdle()
    }

    /** Buttons take keyboard focus only outside touch mode, which Robolectric does not leave by itself. */
    private object KeyboardMode : InputModeManager {
        override val inputMode
            get() = InputMode.Keyboard

        override fun requestInputMode(inputMode: InputMode) = inputMode == InputMode.Keyboard
    }

    private val isSlider = SemanticsMatcher.keyIsDefined(SemanticsProperties.ProgressBarRangeInfo)

    private fun slider(name: String) = ui.onNode(hasContentDescription(name) and isSlider)

    private fun choice(name: String) =
        ui.onNode(hasText(name) and SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected))

    private fun bounds(tag: String): Rect = ui.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot

    private fun SemanticsNodeInteraction.percent() = fetchSemanticsNode().config[SemanticsProperties.StateDescription]

    private fun SemanticsNodeInteraction.clickLabel() = fetchSemanticsNode().config[SemanticsActions.OnClick].label

    private fun lines(text: String): Int {
        val layouts = mutableListOf<TextLayoutResult>()
        ui.onNodeWithText(text, useUnmergedTree = true).performSemanticsAction(SemanticsActions.GetTextLayoutResult) {
            it(layouts)
        }
        return layouts.single().lineCount
    }

    /** The glass is off: the switch and the looks, none of them marked, and nothing that would do nothing. */
    private fun assertOnlyLooksOffered() {
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOff()
        ui.onNodeWithText(CHOOSE).assertExists()
        for (preset in GlassPreset.entries) assertEquals(TURN_ON, choice(preset.name).clickLabel())
        ui.onAllNodes(isSelected()).assertCountEquals(0)
        ui.onAllNodes(isSlider).assertCountEquals(0)
        ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG).assertDoesNotExist()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertDoesNotExist()
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).assertDoesNotExist()
    }

    /** The glass is on in the small sheet: the row at its foot leads to the rest. */
    private fun assertLooksAndTheWayToTheRest() {
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOn()
        ui.onNodeWithText(CHOOSE).assertDoesNotExist()
        for (preset in GlassPreset.entries) assertEquals(null, choice(preset.name).clickLabel())
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).assertIsDisplayed().assert(hasText("Adjust glass"))
        assertEquals("Collapsed", ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).percent())
        ui.onAllNodes(isSlider, useUnmergedTree = true).assertCountEquals(0)
    }

    private fun adjust() {
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).performClick()
        ui.waitForIdle()
    }

    private fun assertAllControls() {
        assertEquals("Expanded", ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).percent())
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOn()
        ui.onNodeWithText(CHOOSE).assertDoesNotExist()
        for (preset in GlassPreset.entries) assertEquals(null, choice(preset.name).clickLabel())
        ui.onAllNodes(isSlider).assertCountEquals(3)
        ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG).assertExists()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertExists()
    }

    private fun frames(count: Int) =
        repeat(count) {
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeByFrame()
        }

    private fun tap(at: Offset) =
        ui.onRoot().performTouchInput {
            down(at)
            up()
        }

    /**
     * Taps the middle of the row at the foot and returns the sheet's height before that and after each of 40 frames.
     */
    private fun heightsAfterAdjust(): List<Float> {
        ui.mainClock.autoAdvance = false
        val row = bounds(GLASS_EDITOR_ADJUST_TAG)
        val heights = mutableListOf(bounds(GLASS_EDITOR_SHEET_TAG).height)
        tap(row.center)
        repeat(40) {
            frames(1)
            val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
            assertEquals("The sheet left the bottom edge", 892f, sheet.bottom, 0.5f)
            assertEquals("The row went away from the finger in frame $it", row, bounds(GLASS_EDITOR_ADJUST_TAG))
            heights += sheet.height
        }
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        return heights
    }

    private val isChoice =
        hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG)) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)

    /** Everything someone aims at while comparing looks, in any language. The looks come before the glass colors. */
    private fun targets(): Map<String, Rect> = buildMap {
        for (tag in listOf(GLASS_EDITOR_SHEET_TAG, GLASS_EDITOR_SWITCH_TAG, GLASS_EDITOR_DONE_TAG)) put(
            tag,
            bounds(tag),
        )
        for (preset in GlassPreset.entries) put(
            preset.name,
            ui.onAllNodes(isChoice)[preset.ordinal].fetchSemanticsNode().boundsInRoot,
        )
    }

    /**
     * Goes through the looks and the switch at [every] frames a tap and checks in each frame that nothing has moved.
     */
    private fun assertNothingMovesWhileComparing(what: String, every: Int = 5) {
        val still = targets()
        fun tapAndWatch(name: String, count: Int = every) {
            tap(still.getValue(name).center)
            repeat(count) {
                frames(1)
                assertEquals("$what: frame $it after $name", still, targets())
            }
        }
        ui.mainClock.autoAdvance = false
        for (preset in GlassPreset.entries + GlassPreset.entries.reversed()) {
            tapAndWatch(preset.name)
            assertTrue("$what: ${preset.name}", settings.liquidGlass)
            assertEquals("$what: a tap was lost", preset, GlassPreset.of(settings.glassAppearance))
        }
        repeat(4) { tapAndWatch(GLASS_EDITOR_SWITCH_TAG) }
        assertTrue(settings.liquidGlass)
        tapAndWatch(GLASS_EDITOR_SWITCH_TAG, count = 40)
        assertFalse(settings.liquidGlass)
        tapAndWatch(GlassPreset.Soft.name, count = 40)
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        assertEquals("$what: at rest", still, targets())
        assertEquals(GlassPreset.Soft, GlassPreset.of(saved))
        assertEquals("$what: the editor stayed open", 0, closed)
    }

    private fun assertInFullView(node: SemanticsNodeInteraction) {
        val at = node.assertIsDisplayed().fetchSemanticsNode()
        assertEquals("${at.config} is cut off", at.size.height.toFloat(), at.boundsInRoot.height, 1f)
    }

    // ---------- preview, commit, cancel ----------

    @Test
    fun draggingOnlyPreviewsAndLiftingSavesWholePercentages() {
        show()
        slider("Frost").performTouchInput {
            down(center)
            moveBy(Offset(60f, 0f))
            moveBy(Offset(31f, 0f))
        }
        ui.waitForIdle()
        val shown = settings.glassAppearance.frost
        assertTrue("Dragging right should raise the preview, was $shown", shown > 0.6f)
        assertFalse("A drag must not write", raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        ui.onNodeWithText("Custom", useUnmergedTree = true).assertExists()

        slider("Frost").performTouchInput { up() }
        ui.waitForIdle()
        assertEquals(tuningPercent(shown) / 100f, saved.frost, 0f)
        assertEquals("No preview may outlive the drag", saved, settings.glassAppearance)
        assertEquals(GlassAppearance(frost = saved.frost), saved)
        assertEquals("${tuningPercent(shown)}%", slider("Frost").percent())
    }

    @Test
    fun aDragTheSystemTakesAwayGoesBackToTheSavedLook() {
        settings.setGlassAppearance(GlassAppearance(tint = 0.3f))
        show()
        slider("Tint").performTouchInput {
            down(centerRight - Offset(20f, 0f))
            moveBy(Offset(-40f, 0f))
            moveBy(Offset(-10f, 0f))
        }
        ui.waitForIdle()
        assertTrue(settings.glassAppearance.tint > 0.6f)

        slider("Tint").performTouchInput { cancel() }
        ui.waitForIdle()
        assertEquals(0.3f, settings.glassAppearance.tint, 0f)
        assertEquals(0.3f, saved.tint, 0f)
    }

    @Test
    fun leavingInTheMiddleOfADragDropsThePreview() {
        show()
        slider("Edge depth").performTouchInput {
            down(center)
            moveBy(Offset(-80f, 0f))
            moveBy(Offset(-10f, 0f))
        }
        ui.waitForIdle()
        assertTrue(settings.glassAppearance.depth < 0.4f)
        open = false
        ui.waitForIdle()
        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun aTapJumpsAndScrollingAcrossASliderDoesNotChangeIt() {
        show()
        slider("Frost").performTouchInput { click(Offset(width * 0.8f, centerY)) }
        ui.waitForIdle()
        assertTrue(saved.frost in 0.75f..0.87f)

        val before = settings.glassAppearance
        slider("Tint").performTouchInput { swipeUp() }
        ui.waitForIdle()
        assertEquals(before, settings.glassAppearance)
    }

    @Test
    fun aFingerRestingOnTheThumbMovesNothing() {
        show()
        for (press in listOf(0L, 900L)) for (off in listOf(-18f, 9f, 18f)) {
            slider("Frost").performTouchInput {
                down(center + Offset(off, 6f))
                advanceEventTime(press)
                up()
            }
            ui.waitForIdle()
            assertEquals("$press ms at $off", GlassAppearance(), settings.glassAppearance)
        }
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun accessibilityActionsSaveAtOnce() {
        show()
        slider("Tint").performSemanticsAction(SemanticsActions.SetProgress) { assertTrue(it(0.55f)) }
        ui.waitForIdle()
        assertEquals(0.55f, saved.tint, 0f)
        assertEquals("55%", slider("Tint").percent())
        slider("Tint").performSemanticsAction(SemanticsActions.SetProgress) { assertFalse(it(Float.NaN)) }
        assertEquals(0.55f, settings.glassAppearance.tint, 0f)
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun arrowKeysPreviewWhileHeldAndSaveOnRelease() {
        show()
        slider("Frost").requestFocus()
        slider("Frost").performKeyInput { keyDown(Key.DirectionRight) }
        ui.waitForIdle()
        assertEquals(0.51f, settings.glassAppearance.frost, 0.0001f)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        slider("Frost").performKeyInput { keyUp(Key.DirectionRight) }
        ui.waitForIdle()
        assertEquals(0.51f, saved.frost, 0f)
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun keyboardFocusStaysInTheSheet() {
        show()
        for (back in listOf(true, false)) {
            slider("Frost").requestFocus()
            repeat(6) {
                ui.onRoot().performKeyInput {
                    if (back) withKeyDown(Key.ShiftLeft) { pressKey(Key.Tab) } else pressKey(Key.Tab)
                }
                ui.waitForIdle()
                ui.onNode(isFocused() and hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG))).assertExists()
            }
        }
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    // ---------- choices ----------

    @Test
    fun presetsSetTheSlidersAndKeepColorAndMotion() {
        settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Dark, calm = true))
        show()
        choice("Balanced").assertIsSelected()
        for (preset in listOf(GlassPreset.Clear, GlassPreset.Soft)) {
            choice(preset.name).performClick()
            ui.waitForIdle()
            assertEquals(GlassAppearance(preset.frost, preset.tint, preset.depth, GlassTone.Dark, calm = true), saved)
            choice(preset.name).assertIsSelected()
        }
        slider("Frost").performSemanticsAction(SemanticsActions.SetProgress) { it(0.4f) }
        ui.waitForIdle()
        for (preset in GlassPreset.entries) assertTrue(
            ui.onAllNodes(hasText(preset.name) and isSelected()).fetchSemanticsNodes().isEmpty(),
        )
        ui.onNodeWithText("Custom", useUnmergedTree = true).assertExists()
    }

    @Test
    fun glassColorIsSeparateFromTheAppThemeAndResetOnlyTouchesTuning() {
        settings.chooseTheme("dark")
        show(dark = true)
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assert(hasText("Reset glass")).assertIsNotEnabled()
        ui.onNodeWithText("Follows app theme").performScrollTo().assertIsDisplayed()
        choice("Light").performScrollTo().performClick()
        ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG).performScrollTo().performClick()
        ui.waitForIdle()
        assertEquals(GlassAppearance(tone = GlassTone.Light, calm = true), saved)
        assertEquals("dark", settings.theme)
        ui.onNodeWithText("Follows app theme").assertDoesNotExist()

        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).performScrollTo().assertIsEnabled().performClick()
        ui.waitForIdle()
        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        assertTrue("Reset must not switch the glass off", settings.liquidGlass)
        assertEquals("dark", settings.theme)
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).assertIsNotEnabled()
    }

    // ---------- off and on ----------

    @Test
    fun openingWhileOffShowsOnlyTheLooksAndChangesNothing() {
        settings.setLiquidGlass(false)
        show()
        repeat(2) {
            assertOnlyLooksOffered()
            ui.onNodeWithText(CHOOSE).assertIsDisplayed()
            ui.onNodeWithText("Off", useUnmergedTree = true).assertExists()
            val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
            assertEquals(892f, sheet.bottom, 0.5f)
            assertTrue("Sheet height ${sheet.height}", sheet.height < 892f * 0.33f)
            assertEverythingReachable(5)
            reopen()
        }
        assertFalse(settings.liquidGlass)
        assertFalse(glassShown)
        assertFalse(raw.contains(NATIVE_LIQUID_GLASS_KEY) || raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        saveExperienceScreenshot(ui, "glass_editor_off")
    }

    @Test
    fun openingWhileOnShowsEveryControlAndChangesNothing() {
        show()
        repeat(2) {
            assertAllControls()
            for (name in listOf("Frost", "Tint", "Edge depth")) assertInFullView(slider(name))
            assertEverythingReachable()
            reopen()
        }
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun aLookTurnsTheGlassOnAndKeepsColorAndMotion() {
        val before = GlassAppearance(frost = 0.31f, tint = 0.9f, depth = 0.12f, tone = GlassTone.Dark, calm = true)
        settings.setLiquidGlass(false)
        show()
        for (preset in GlassPreset.entries) {
            ui.runOnIdle {
                settings.setGlassAppearance(before)
                settings.setLiquidGlass(false)
            }
            ui.waitForIdle()
            assertOnlyLooksOffered()

            choice(preset.name).performClick()
            ui.waitForIdle()
            val expected = GlassAppearance(preset.frost, preset.tint, preset.depth, GlassTone.Dark, calm = true)
            assertTrue(settings.liquidGlass && glassShown)
            assertEquals(expected, settings.glassAppearance)
            assertLooksAndTheWayToTheRest()
            choice(preset.name).assertIsSelected()
            adjust()
            assertAllControls()
            assertEquals("${tuningPercent(preset.frost)}%", slider("Frost").percent())
            adjust()
            assertLooksAndTheWayToTheRest()

            assertEquals("1", raw.getString(NATIVE_LIQUID_GLASS_KEY, null))
            val restarted = Settings(NativeStorage(host.get())).apply { load() }
            assertTrue(restarted.liquidGlass)
            assertEquals(expected, restarted.glassAppearance)
        }
    }

    @Test
    fun switchingOffKeepsTheTuningForTheNextTime() {
        val mine = GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f, tone = GlassTone.Light)
        settings.setGlassAppearance(mine)
        show()
        assertAllControls()
        val sheet = bounds(GLASS_EDITOR_SHEET_TAG)

        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).performClick()
        ui.waitForIdle()
        assertOnlyLooksOffered()
        assertEquals(sheet, bounds(GLASS_EDITOR_SHEET_TAG))
        ui.onNodeWithText("Off · Custom look saved", useUnmergedTree = true).assertIsDisplayed()
        saveExperienceScreenshot(ui, "glass_editor_switched_off")
        assertFalse(glassShown)
        assertFalse(raw.contains(NATIVE_LIQUID_GLASS_KEY))
        assertEquals(mine, saved)

        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).performClick()
        ui.waitForIdle()
        assertAllControls()
        ui.onNodeWithText("Custom", useUnmergedTree = true).assertExists()
        assertTrue(glassShown)
        assertEquals(mine, settings.glassAppearance)
        assertEquals("72%", slider("Frost").percent())
    }

    @Test
    fun switchingOffInTheMiddleOfADragDropsThePreview() {
        show()
        slider("Frost").performTouchInput {
            down(center)
            moveBy(Offset(80f, 0f))
            moveBy(Offset(10f, 0f))
        }
        ui.waitForIdle()
        assertTrue(settings.glassAppearance.frost > 0.6f)
        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun switchedOffTheControlsStayInPlaceButTakeNoTouch() {
        val mine = GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f, calm = true)
        settings.setGlassAppearance(mine)
        show()
        val spots =
            listOf(
                    slider("Frost"),
                    slider("Tint"),
                    ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG),
                    ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG),
                    choice("Dark"),
                )
                .map { it.fetchSemanticsNode().boundsInRoot }
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).performClick()
        ui.waitForIdle()
        for (spot in spots) {
            tap(spot.center)
            ui.waitForIdle()
            ui.onRoot().performTouchInput {
                down(spot.center)
                moveBy(Offset(-40f, 0f))
                moveBy(Offset(-40f, 0f))
                up()
            }
            ui.waitForIdle()
        }
        assertEquals(mine, settings.glassAppearance)
        assertEquals(mine, saved)
        assertFalse("Only the switch and the looks turn it on", settings.liquidGlass)
        assertEquals(0, closed)

        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).performClick()
        ui.waitForIdle()
        assertAllControls()
        tap(spots[2].center)
        ui.waitForIdle()
        assertEquals("On again, they work again", mine.copy(calm = false), saved)
    }

    @Test
    fun nothingMovesWhileComparingLooksInTheSmallSheet() {
        // French and German names are long, and large text puts the looks below each other.
        for ((language, fontScale) in
            listOf("en" to 1f, "de" to 1f, "fr" to 1f, "ar" to 1.2f, "de" to 1.4f, "fr" to 2f)) {
            settings.setGlassAppearance(GlassAppearance(frost = 0.31f, tone = GlassTone.Dark))
            settings.setLiquidGlass(false)
            show(language = language, fontScale = fontScale)
            reopen()
            assertNothingMovesWhileComparing("$language at $fontScale")
        }
    }

    @Test
    fun nothingMovesWhileComparingLooksWithEveryControlOut() {
        for ((language, fontScale) in listOf("en" to 1f, "fr" to 1f, "de" to 1.4f)) {
            settings.setGlassAppearance(GlassAppearance(frost = 0.31f))
            settings.setLiquidGlass(true)
            show(language = language, fontScale = fontScale)
            reopen()
            ui.onAllNodes(isSlider).assertCountEquals(3)
            assertNothingMovesWhileComparing("$language at $fontScale, all out")
            ui.onAllNodes(isSlider).assertCountEquals(3)
        }
    }

    @Test
    fun nothingMovesWhileThePauseComesAndGoes() {
        settings.setLiquidGlass(false)
        show(language = "de", highContrast = true)
        assertNothingMovesWhileComparing("de under high contrast")
        settings.setLiquidGlass(false)
        show(language = "de", fontScale = 1.4f, highContrast = true)
        reopen()
        assertNothingMovesWhileComparing("de at 1.4 under high contrast")
    }

    @Test
    fun adjustingGrowsAndShrinksTheSheetWithoutAJump() {
        settings.setLiquidGlass(false)
        show()
        choice("Soft").performClick()
        ui.waitForIdle()
        saveExperienceScreenshot(ui, "glass_editor_compact")

        fun assertSmooth(heights: List<Float>, up: Boolean) {
            val way = if (up) heights.last() - heights.first() else heights.first() - heights.last()
            assertTrue("Only $way px between small and full", way > 200f)
            heights.zipWithNext { from, to ->
                val step = if (up) to - from else from - to
                assertTrue("From $from to $to on a way of $way", step in -0.5f..way * 0.3f)
            }
        }
        val out = heightsAfterAdjust()
        assertSmooth(out, up = true)
        assertAllControls()
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).performScrollTo()
        val back = heightsAfterAdjust()
        assertSmooth(back, up = false)
        assertEquals(out.first(), back.last(), 0f)
        assertLooksAndTheWayToTheRest()
        assertInFullView(choice("Soft"))
        assertEquals("The same editor all along", 0, closed)
        assertEquals(GlassPreset.Soft.applyTo(GlassAppearance()), saved)
    }

    @Test
    fun reducedAndCalmMotionAdjustAtOnce() {
        fun assertAtOnce(heights: List<Float>) {
            val low = minOf(heights.first(), heights.last())
            val high = maxOf(heights.first(), heights.last())
            assertTrue("$low to $high", high - low > 200f)
            assertTrue("Passed through $heights", heights.none { it in low + 80f..high - 80f })
            assertEquals(heights.last(), heights[6], 0.5f)
        }
        for (calm in listOf(false, true)) {
            settings.setGlassAppearance(GlassAppearance(calm = calm))
            show(reducedMotion = !calm)
            reopen()
            assertAllControls()
            assertAtOnce(heightsAfterAdjust())
            assertLooksAndTheWayToTheRest()
            assertAtOnce(heightsAfterAdjust())
            assertAllControls()
        }
    }

    @Test
    fun aSecondTapOnTheRowTurnsTheSheetRoundAndTouchesNothingElse() {
        settings.setGlassAppearance(GlassPreset.Clear.applyTo(GlassAppearance()))
        show()
        adjust()
        val small = bounds(GLASS_EDITOR_SHEET_TAG)
        val row = bounds(GLASS_EDITOR_ADJUST_TAG).center
        ui.mainClock.autoAdvance = false
        for (gap in listOf(1, 5, 12, 30)) {
            tap(row)
            frames(gap)
            tap(row)
            frames(45)
            assertEquals("Back after $gap frames", small, bounds(GLASS_EDITOR_SHEET_TAG))
        }

        // Someone chasing the looks or the controls while the sheet moves changes none of them.
        tap(row)
        frames(8)
        for (y in 400..780 step 40) tap(Offset(206f, y.toFloat()))
        frames(45)
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        assertAllControls()
        assertEquals("A control took a stray tap", GlassTone.Auto, saved.tone)
        assertFalse(saved.calm)
        assertTrue("$saved", GlassPreset.of(saved) != null)
        assertTrue(settings.liquidGlass)
        assertEquals(0, closed)
    }

    @Test
    fun aTapWhereTheSheetJustWasDoesNotClose() {
        show()
        val done = bounds(GLASS_EDITOR_DONE_TAG).center - Offset(150f, 0f)
        ui.mainClock.autoAdvance = false
        tap(bounds(GLASS_EDITOR_ADJUST_TAG).center)
        frames(16)
        assertTrue(done.y < bounds(GLASS_EDITOR_SHEET_TAG).top)
        tap(done)
        frames(40)
        assertEquals("The sheet was still on its way", 0, closed)
        tap(done)
        frames(2)
        assertEquals("At rest the map area closes it again", 1, closed)
        ui.mainClock.autoAdvance = true
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun aKeyboardStaysInTheSmallSheetAndTurnsTheGlassOn() {
        settings.setLiquidGlass(false)
        show(keyboard = true)
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).requestFocus().assertIsFocused()
        for (back in listOf(false, true)) repeat(7) {
            ui.onRoot().performKeyInput {
                if (back) withKeyDown(Key.ShiftLeft) { pressKey(Key.Tab) } else pressKey(Key.Tab)
            }
            ui.waitForIdle()
            ui.onNode(isFocused() and hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG))).assertExists()
        }
        assertFalse("Moving the focus must not choose", settings.liquidGlass)

        choice("Soft").requestFocus()
        choice("Soft").performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertTrue(settings.liquidGlass)
        assertLooksAndTheWayToTheRest()
        choice("Soft").assertIsSelected().assertIsFocused()

        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).requestFocus().performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertAllControls()
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).assertIsFocused()

        // Switched off with every control out, the keyboard passes them by.
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).requestFocus().performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertOnlyLooksOffered()
        repeat(9) {
            ui.onRoot().performKeyInput { pressKey(Key.Tab) }
            ui.waitForIdle()
            val on = ui.onNode(isFocused()).fetchSemanticsNode().config
            assertTrue(
                "$on",
                SemanticsProperties.Selected in on ||
                    on[SemanticsProperties.TestTag] in setOf(GLASS_EDITOR_SWITCH_TAG, GLASS_EDITOR_DONE_TAG),
            )
        }
        assertEquals(GlassPreset.Soft, GlassPreset.of(saved))
    }

    @Test
    fun highContrastExplainsThePauseInsteadOfOfferingWhatCannotBeSeen() {
        val mine = GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f)
        settings.setGlassAppearance(mine)
        show(highContrast = true)
        ui.onNodeWithText(PAUSED).assertIsDisplayed()
        ui.onNodeWithText("Paused", useUnmergedTree = true).assertExists()
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOn()
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).assertDoesNotExist()
        ui.onAllNodes(isSlider, useUnmergedTree = true).assertCountEquals(0)
        assertEverythingReachable(5)
        assertFalse(glassShown)
        assertEquals(mine, saved)
        saveExperienceScreenshot(ui, "glass_editor_high_contrast")

        // The pause ends: now there is something to see.
        contrast = false
        ui.waitForIdle()
        ui.onNodeWithText(PAUSED).assertDoesNotExist()
        assertLooksAndTheWayToTheRest()
        adjust()
        assertAllControls()

        // It comes back over the open controls: they keep their place but go out of reach.
        val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
        slider("Tint").performTouchInput {
            down(centerLeft + Offset(80f, 0f))
            moveBy(Offset(60f, 0f))
            moveBy(Offset(60f, 0f))
        }
        ui.waitForIdle()
        assertTrue(settings.glassAppearance.tint > 0.3f)
        contrast = true
        ui.waitForIdle()
        assertEquals("The drag under way is dropped", mine, settings.glassAppearance)
        ui.onRoot().performTouchInput {
            moveBy(Offset(30f, 0f))
            up()
        }
        ui.waitForIdle()
        assertEquals(mine, settings.glassAppearance)
        assertEquals(sheet, bounds(GLASS_EDITOR_SHEET_TAG))
        ui.onNodeWithText(PAUSED).assertIsDisplayed()
        ui.onAllNodes(isSlider).assertCountEquals(0)
        assertEquals(mine, saved)
        assertTrue(settings.liquidGlass)
    }

    @Test
    fun aLookChosenUnderHighContrastIsSavedButStaysPaused() {
        settings.setLiquidGlass(false)
        show(highContrast = true)
        assertOnlyLooksOffered()
        ui.onNodeWithText(PAUSED).assertDoesNotExist()

        choice("Soft").performClick()
        ui.waitForIdle()
        choice("Soft").assertIsSelected()
        ui.onNodeWithText(PAUSED).assertIsDisplayed()
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).assertDoesNotExist()
        assertEquals("1", raw.getString(NATIVE_LIQUID_GLASS_KEY, null))
        assertEquals(GlassPreset.Soft, GlassPreset.of(saved))
        assertFalse("High contrast must win over the choice", glassShown)
    }

    // ---------- closing ----------

    @Test
    fun outsideTapsCloseWithoutReachingTheMapAndPanningDoesNothing() {
        show()
        ui.onNodeWithTag(GLASS_EDITOR_OUTSIDE_TAG).performTouchInput {
            down(Offset(200f, 60f))
            moveBy(Offset(0f, 90f))
            up()
        }
        ui.waitForIdle()
        assertEquals("Trying to pan the map should not close", 0, closed)

        ui.onNodeWithTag(GLASS_EDITOR_SHEET_TAG).performTouchInput { click(Offset(4f, 60f)) }
        ui.waitForIdle()
        assertEquals("An empty spot of the sheet is not outside", 0, closed)

        ui.onNodeWithTag(GLASS_EDITOR_OUTSIDE_TAG).performTouchInput { click(Offset(200f, 60f)) }
        ui.waitForIdle()
        assertEquals(1, closed)
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).performClick()
        ui.waitForIdle()
        assertEquals(2, closed)
        assertEquals("The map underneath must not get any touch", 0, mapTaps)
    }

    @Test
    fun pullingTheHandleDownClosesAndAShortPullSpringsBack() {
        show()
        val top = bounds(GLASS_EDITOR_SHEET_TAG).top
        ui.onNodeWithTag(GLASS_EDITOR_HANDLE_TAG).performTouchInput {
            down(topCenter + Offset(0f, 8f))
            repeat(5) { moveBy(Offset(0f, 12f), delayMillis = 60) }
            advanceEventTime(300)
            up()
        }
        ui.waitForIdle()
        assertEquals(0, closed)
        assertEquals(top, bounds(GLASS_EDITOR_SHEET_TAG).top, 1f)

        ui.onNodeWithTag(GLASS_EDITOR_HANDLE_TAG).performTouchInput {
            down(topCenter + Offset(0f, 8f))
            repeat(8) { moveBy(Offset(0f, 25f)) }
            up()
        }
        ui.waitForIdle()
        assertEquals(1, closed)
    }

    // ---------- layout ----------

    @Test
    fun portraitSheetLeavesTheMapAndSearchBarInView() {
        show()
        val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
        assertEquals(892f, sheet.bottom, 0.5f)
        assertTrue("Sheet height ${sheet.height}", sheet.height in 892f * 0.54f..892f * 0.66f + 0.5f)
        assertTrue(bounds("search-bar").bottom < sheet.top)
        for (name in listOf("Frost", "Tint", "Edge depth")) assertInFullView(slider(name))
        assertInFullView(ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG))
        assertInFullView(ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG))
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).assert(hasText("Done"))
        saveExperienceScreenshot(ui, "glass_editor_light")
    }

    @Test
    fun lastRowScrollsClearOfTheNavigationBar() {
        settings.setGlassAppearance(GlassAppearance(calm = true))
        show()
        systemBars(top = 24, bottom = 48)
        ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG).performScrollTo()
        ui.onNodeWithTag(GLASS_EDITOR_SCROLL_TAG).performTouchInput { swipeUp() }
        ui.waitForIdle()
        assertInFullView(ui.onNodeWithTag(GLASS_EDITOR_RESET_TAG))
        assertTrue(bounds(GLASS_EDITOR_RESET_TAG).bottom <= bounds(GLASS_EDITOR_ADJUST_TAG).top)
        assertTrue(bounds(GLASS_EDITOR_ADJUST_TAG).bottom <= 892f - 48f)
        assertTrue(bounds("search-bar").bottom < bounds(GLASS_EDITOR_SHEET_TAG).top)
    }

    @Test
    fun darkCustomLook() {
        settings.setGlassAppearance(GlassAppearance(frost = 0.72f, tint = 0.18f, depth = 0.9f, tone = GlassTone.Light))
        show(dark = true)
        ui.onNodeWithText("Custom", useUnmergedTree = true).assertExists()
        saveExperienceScreenshot(ui, "glass_editor_dark_custom")
    }

    @Test
    @Config(qualifiers = "w892dp-h412dp-land-mdpi")
    fun landscapeSheetStandsBesideTheSearchBar() {
        show()
        systemBars(left = 48, right = 24)
        val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
        assertTrue("Sheet $sheet reaches into the navigation bar", sheet.right <= 892f - 24f)
        assertTrue("Sheet $sheet covers the search bar", sheet.left >= bounds("search-bar").right)
        assertEverythingReachable()
        saveExperienceScreenshot(ui, "glass_editor_landscape")
    }

    @Test
    @Config(qualifiers = "w892dp-h412dp-land-mdpi")
    fun landscapeRightToLeftSwapsSides() {
        show(language = "ar")
        assertTrue(bounds(GLASS_EDITOR_SHEET_TAG).right <= bounds("search-bar").left)
        saveExperienceScreenshot(ui, "glass_editor_landscape_rtl")
    }

    @Test
    @Config(qualifiers = "w800dp-h1280dp-mdpi")
    fun tabletSheetKeepsAReadableWidth() {
        show()
        val sheet = bounds(GLASS_EDITOR_SHEET_TAG)
        assertEquals(560f, sheet.width, 1f)
        assertEquals(400f, sheet.center.x, 1f)
        saveExperienceScreenshot(ui, "glass_editor_tablet")
    }

    @Test
    fun rightToLeftSlidersGrowToTheLeft() {
        show(language = "ar")
        slider("Frost").performTouchInput {
            down(center)
            moveBy(Offset(-60f, 0f))
            moveBy(Offset(-20f, 0f))
            up()
        }
        ui.waitForIdle()
        assertTrue("Was ${saved.frost}", saved.frost > 0.6f)
        saveExperienceScreenshot(ui, "glass_editor_rtl")
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun aTightHeaderKeepsItsTitleOnOneLineAndDoneItsName() {
        for ((language, fontScale) in listOf("en" to 1.2f, "ar" to 1.2f, "de" to 1.4f, "fr" to 2f)) {
            show(language = language, fontScale = fontScale)
            assertEquals("$language at $fontScale", 1, lines("Liquid Glass"))
            val done = ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG)
            done.assert(
                if (language == "en") hasContentDescription("Done")
                else SemanticsMatcher.keyIsDefined(SemanticsProperties.ContentDescription),
            )
            val target = done.fetchSemanticsNode().touchBoundsInRoot
            assertTrue("Done is $target", target.width >= 47.5f && target.height >= 47.5f)
            val switch = bounds(GLASS_EDITOR_SWITCH_TAG)
            if (language == "ar") assertTrue(target.right <= switch.left) else assertTrue(switch.right <= target.left)
            saveExperienceScreenshot(ui, "glass_editor_tight_$language")
        }
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).performClick()
        ui.waitForIdle()
        assertEquals(1, closed)
    }

    @Test
    @Config(qualifiers = "w892dp-h412dp-land-mdpi")
    fun landscapeSheetMovesOnlyToAdjustAndKeepsItsRowInPlace() {
        settings.setLiquidGlass(false)
        show()
        systemBars(left = 48, right = 24)
        assertEverythingReachable(5)
        saveExperienceScreenshot(ui, "glass_editor_landscape_off")
        assertNothingMovesWhileComparing("Landscape")
        val small = bounds(GLASS_EDITOR_SHEET_TAG)
        assertTrue(
            "$small beside ${bounds("search-bar")}",
            small.left >= bounds("search-bar").right && small.right <= 892f - 24f,
        )

        val row = bounds(GLASS_EDITOR_ADJUST_TAG)
        adjust()
        assertAllControls()
        assertEquals(row, bounds(GLASS_EDITOR_ADJUST_TAG))
        assertTrue(bounds(GLASS_EDITOR_SHEET_TAG).height > small.height + 80f)
        for (name in listOf("Frost", "Tint", "Edge depth")) assertInFullView(slider(name))
        assertNothingMovesWhileComparing("Landscape, all out")
        saveExperienceScreenshot(ui, "glass_editor_landscape_adjusted")
    }

    @Test
    @Config(qualifiers = "w640dp-h360dp-land-mdpi")
    fun shortLandscapeBringsEverySliderIntoView() {
        settings.setLiquidGlass(false)
        show()
        choice("Clear").performClick()
        ui.waitForIdle()
        adjust()
        for (name in listOf("Frost", "Tint", "Edge depth")) assertInFullView(slider(name))
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).assertIsDisplayed()
        saveExperienceScreenshot(ui, "glass_editor_landscape_short")
        assertEverythingReachable()
        adjust()
        assertLooksAndTheWayToTheRest()
        assertInFullView(choice("Clear"))
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun smallPhoneWithLargeGermanTextReachesEveryLookWhileOff() {
        settings.setLiquidGlass(false)
        show(language = "de", fontScale = 2f)
        saveExperienceScreenshot(ui, "glass_editor_large_de_off")
        assertTrue(bounds(GLASS_EDITOR_SHEET_TAG).height <= 568f * 0.66f + 0.5f)
        assertEverythingReachable(5)
        assertFalse(settings.liquidGlass)
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun smallPhoneWithLargeTextComesStraightToTheSliders() {
        settings.setLiquidGlass(false)
        // At once, so that a slider is under the finger well within a double tap.
        show(fontScale = 2f, reducedMotion = true)
        choice("Clear").performScrollTo().performClick()
        ui.waitForIdle()
        saveExperienceScreenshot(ui, "glass_editor_large_en_compact")
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).performScrollTo()
        ui.waitForIdle()

        ui.mainClock.autoAdvance = false
        tap(bounds(GLASS_EDITOR_ADJUST_TAG).center)
        frames(8)
        val frost = slider("Frost").fetchSemanticsNode().boundsInRoot
        assertEquals(48f, frost.height, 1f)
        val spot = frost.centerRight - Offset(30f, 0f)
        tap(spot)
        frames(3)
        assertEquals("The second half of a double tap", GlassPreset.Clear.applyTo(GlassAppearance()), saved)
        frames(20)
        tap(spot)
        frames(3)
        assertTrue("A tap of its own: $saved", saved.frost > 0.8f)
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()
        saveExperienceScreenshot(ui, "glass_editor_large_en_adjusted")
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun smallPhoneWithLargeGermanTextReachesEverything() {
        show(language = "de", fontScale = 2f)
        saveExperienceScreenshot(ui, "glass_editor_large_de")
        assertTrue(bounds(GLASS_EDITOR_SHEET_TAG).height <= 568f * 0.66f + 0.5f)
        assertEverythingReachable()
        saveExperienceScreenshot(ui, "glass_editor_large_de_end")
    }

    /**
     * Every control can be scrolled fully into the sheet and is at least 48dp high. On: switch, Done, three looks,
     * three sliders, three colors, calm motion, reset and the row at the foot. Off: only the first five.
     */
    private fun assertEverythingReachable(count: Int = 14) {
        val controls =
            ui.onAllNodes(
                hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG)) and
                    (hasClickAction() or SemanticsMatcher.keyIsDefined(SemanticsActions.SetProgress)),
            )
        controls.assertCountEquals(count)
        for (index in 0 until count) {
            val node = controls[index]
            // The switch, Done and the row at the foot are not in the scrolling part.
            runCatching { node.performScrollTo() }
            ui.waitForIdle()
            node.assertIsDisplayed()
            val at = node.fetchSemanticsNode()
            assertTrue("${at.config} is ${at.touchBoundsInRoot.height}px high", at.touchBoundsInRoot.height >= 47.5f)
            assertEquals("${at.config} is cut off", at.size.height.toFloat(), at.boundsInRoot.height, 1f)
        }
    }
}
