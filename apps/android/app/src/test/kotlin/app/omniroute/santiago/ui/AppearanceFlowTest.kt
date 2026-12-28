package app.omniroute.santiago.ui

import android.content.Context
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.tracking.Follow
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Full-app acceptance coverage for Settings -> [GlassAppearanceEditor] wiring over the live map pill. Add
 * `-PsantiagoScreens` to emit PNGs under `apps/android/app/build/reports/screens/appearance_*.png`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AppearanceFlowTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private val raw
        get() = host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    private fun label(english: String): String = AppLocalization.engine(host.get()).translate(english)

    private val editorSlider =
        hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG)) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.ProgressBarRangeInfo)

    private fun presetChoice(name: String) =
        hasText(name) and SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)

    private fun assertCardStatus(status: String) {
        ui.onNode(hasText(status) and hasAnyAncestor(hasTestTag(SETTINGS_APPEARANCE_CARD_TAG)), useUnmergedTree = true)
            .assertIsDisplayed()
    }

    private fun openEditor() {
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).performClick()
        ui.waitForIdle()
    }

    private fun pressBack() {
        host.get().onBackPressedDispatcher.onBackPressed()
        ui.waitForIdle()
    }

    private fun openSettings(alternativeBar: Boolean) {
        if (alternativeBar) ui.onNodeWithContentDescription(label("Settings")).performClick()
        else {
            ui.onNodeWithContentDescription(label("More")).performClick()
            ui.waitForIdle()
            val entry = ui.onNodeWithText(label("Settings"))
            runCatching { entry.performScrollTo() }
            entry.performClick()
        }
        ui.waitForIdle()
    }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        for (name in listOf("santiago.shared", PrefsValues.FILE, "santiago.i18n")) {
            activity.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
        }
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        AppLocalization.setLanguage(activity, "en")
        model =
            Planner(activity.application, PhoneExperienceFixtures.offlineClient()).apply {
                ready = true
                settings.completeIntro()
            }
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            runCatching { SystemSettings.Secure.putInt(host.get().contentResolver, "high_text_contrast_enabled", 0) }
            Follow.stop(host.get().application)
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    @OptIn(ExperimentalTestApi::class)
    @Test
    fun standardEnglishWiringPersistenceFocusAndBackStack() {
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        assertFalse(model.settings.liquidGlass)
        assertEquals(GlassAppearance(), model.settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_LIQUID_GLASS_KEY) || raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        val classicBefore = raw.all.filterKeys { it in standardKeys || it.startsWith("changed:") }
        val prefsBefore = model.settings.prefs

        mountPhoneExperience(host.get(), ui, model)
        openSettings(alternativeBar = true)
        assertEquals(Panel.Settings, model.panel)
        val stackBefore = model.stack.toList()

        val cardBounds =
            ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertReachableWithinRoot(ui, "EN Appearance card")
        val langBounds = ui.onNodeWithText(label("Language")).assertReachableWithinRoot(ui, "EN Language row")
        assertTrue("Appearance card must sit above Language", cardBounds.bottom <= langBounds.top)
        assertCardStatus("Liquid Glass · Off")
        val themeBounds =
            ui.onNodeWithText(label("App theme"), useUnmergedTree = true)
                .assertReachableWithinRoot(ui, "EN App theme control")
        assertTrue("App theme must sit below the Appearance card", cardBounds.bottom <= themeBounds.top)
        assertTrue("App theme must sit above Language", themeBounds.bottom <= langBounds.top)
        val settingsCloseBounds = ui.onNodeWithContentDescription(label("Close")).fetchSemanticsNode().boundsInRoot
        val satelliteBounds = ui.onNodeWithContentDescription(label("Satellite")).fetchSemanticsNode().boundsInRoot
        saveExperienceScreenshot(ui, "appearance_en_card")

        openEditor()
        val pillBounds = assertEditorActiveAndIsolated("EN", alternativeBar = true)
        assertTrue(ui.onAllNodes(isFocused()).fetchSemanticsNodes().all { it.inEditorSheet() })

        // Opening it changes nothing: still off, with only the looks to choose from and none of them marked.
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOff()
        ui.onNodeWithText(label("Choose a look to turn on Liquid Glass.")).assertIsDisplayed()
        ui.onAllNodes(editorSlider).assertCountEquals(0)
        ui.onAllNodes(hasAnyAncestor(hasTestTag(GLASS_EDITOR_SHEET_TAG)) and isSelected()).assertCountEquals(0)
        assertFalse(model.settings.liquidGlass)
        assertFalse(raw.contains(NATIVE_LIQUID_GLASS_KEY) || raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        val offSheet = ui.onNodeWithTag(GLASS_EDITOR_SHEET_TAG).fetchSemanticsNode().boundsInRoot
        saveExperienceScreenshot(ui, "appearance_en_editor_off")

        // Picking a look is the opt-in; the switch is not needed.
        ui.onNode(presetChoice("Soft")).performClick()
        ui.waitForIdle()
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOn()
        ui.onNode(presetChoice("Soft")).assertIsSelected()
        ui.onAllNodes(editorSlider).assertCountEquals(0)
        assertEquals(
            "Turning it on must not move the sheet",
            offSheet,
            ui.onNodeWithTag(GLASS_EDITOR_SHEET_TAG).fetchSemanticsNode().boundsInRoot,
        )
        saveExperienceScreenshot(ui, "appearance_en_editor_compact")

        // The other controls are one tap away.
        ui.onNodeWithTag(GLASS_EDITOR_ADJUST_TAG).performClick()
        ui.mainClock.advanceTimeBy(400)
        ui.waitForIdle() // Reduced motion opens at once; a second tap this soon is a double tap.
        ui.onAllNodes(editorSlider).assertCountEquals(3)
        saveExperienceScreenshot(ui, "appearance_en_editor")

        val firstSlider = ui.onAllNodes(editorSlider).onFirst()
        firstSlider.requestFocus().assertIsFocused()
        firstSlider.performKeyInput {
            keyDown(Key.Tab)
            keyUp(Key.Tab)
        }
        ui.waitForIdle()
        val focused = ui.onAllNodes(isFocused()).fetchSemanticsNodes()
        assertTrue("Focus must remain trapped in editor", focused.isNotEmpty() && focused.all { it.inEditorSheet() })

        ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG).performScrollTo().performClick()
        ui.waitForIdle()

        val expectedLook = GlassPreset.Soft.applyTo(GlassAppearance(calm = true))
        assertEquals("1", raw.getString(NATIVE_LIQUID_GLASS_KEY, null))
        assertEquals(expectedLook, GlassAppearance.decode(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null)))
        assertFalse(
            raw.contains("changed:$NATIVE_LIQUID_GLASS_KEY") || raw.contains("changed:$NATIVE_GLASS_APPEARANCE_KEY"),
        )
        assertEquals(classicBefore, raw.all.filterKeys { it in standardKeys || it.startsWith("changed:") })
        assertEquals(prefsBefore, model.settings.prefs)
        assertFalse(model.satellite)

        // Done returns only to Settings, and native tuning persists across leaving + reloading.
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).performClick()
        ui.waitForIdle()
        assertReturnedOnlyToSettings(stackBefore)
        assertCardStatus("Liquid Glass · Soft")

        pressBack()
        assertNull(model.panel)
        val reloaded = Settings(WebStorage(host.get())).apply { load() }
        assertTrue(reloaded.liquidGlass)
        assertEquals(expectedLook, reloaded.glassAppearance)
        ui.runOnIdle { model.settings.load() }

        openSettings(alternativeBar = true)
        assertCardStatus("Liquid Glass · Soft")
        openEditor()
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertIsOn()
        ui.onNode(presetChoice("Soft")).assertIsSelected()
        // With the glass on, every control is there from the start.
        ui.onAllNodes(editorSlider).assertCountEquals(3)
        ui.onNodeWithTag(GLASS_EDITOR_CALM_TAG).performScrollTo().assertIsOn()

        // Panning the preview pill, tapping underlay bar/Settings buttons, pill tap, and Back never mutate underlay.
        ui.onRoot().performTouchInput {
            down(pillBounds.center)
            moveBy(Offset(0f, 60f))
            up()
        }
        ui.waitForIdle()
        assertEquals(Panel.Settings, model.panel)
        assertNull(model.pinTarget)
        ui.onNodeWithTag(GLASS_EDITOR_SHEET_TAG).assertIsDisplayed()

        ui.onRoot().performTouchInput { click(satelliteBounds.center) }
        ui.waitForIdle()
        assertFalse("Underlying Satellite bar action must not fire", model.satellite)
        assertEquals(Panel.Settings, model.panel)

        pressBack()
        assertReturnedOnlyToSettings(stackBefore)
        for (outsidePoint in listOf(settingsCloseBounds.center, pillBounds.center)) {
            openEditor()
            ui.onRoot().performTouchInput { click(outsidePoint) }
            ui.waitForIdle()
            assertNull(model.pinTarget)
            assertReturnedOnlyToSettings(stackBefore)
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compactGermanLargeFontStandardBarModeFlow() =
        runRepresentativeFlow(
            "DE compact",
            "appearance_compact_de",
            "de",
            dark = false,
            fontScale = 1.4f,
            alternativeBar = false,
            closeWithBack = true,
        )

    @Test
    @Config(qualifiers = "w840dp-h640dp-land-mdpi")
    fun wideLandscapeDarkFlowLeavesTopMapPillVisible() =
        runRepresentativeFlow(
            "Wide landscape",
            "appearance_wide_land",
            "en",
            dark = true,
            fontScale = 1f,
            alternativeBar = true,
            enableGlass = true,
            closeWithBack = false,
        )

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun rtlFlowHidesUnderlyingChromeAndReturnsToSettings() =
        runRepresentativeFlow(
            "RTL",
            "appearance_rtl",
            "ar",
            dark = false,
            fontScale = 1.2f,
            alternativeBar = true,
            enableGlass = true,
            expectRtl = true,
            closeWithBack = true,
        )

    private fun runRepresentativeFlow(
        tag: String,
        screenPrefix: String,
        language: String,
        dark: Boolean,
        fontScale: Float,
        alternativeBar: Boolean,
        enableGlass: Boolean = false,
        expectRtl: Boolean = false,
        closeWithBack: Boolean,
    ) {
        model.settings.chooseLanguage(language)
        model.settings.chooseTheme(if (dark) "dark" else "light")
        model.settings.setLiquidGlass(enableGlass)
        model.settings.update(model.settings.prefs.copy(alternativeSettings = alternativeBar))
        var observedDir: LayoutDirection? = null
        mountPhoneExperience(
            host.get(),
            ui,
            model,
            fontScale = fontScale,
            onEnvironment = { dir, _ -> observedDir = dir },
        )
        if (language != "en") awaitExperienceDictionary(ui, host.get(), language)
        if (expectRtl) assertEquals(LayoutDirection.Rtl, observedDir)

        openSettings(alternativeBar)
        val stackBefore = model.stack.toList()
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertReachableHorizontally(ui, "$tag Appearance card")
        saveExperienceScreenshot(ui, "${screenPrefix}_card")

        openEditor()
        assertEditorActiveAndIsolated(tag, alternativeBar)
        ui.onAllNodes(editorSlider).assertCountEquals(if (enableGlass) 3 else 0)
        saveExperienceScreenshot(ui, "${screenPrefix}_editor")

        if (closeWithBack) pressBack()
        else {
            ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).performClick()
            ui.waitForIdle()
        }
        assertReturnedOnlyToSettings(stackBefore)
        assertEquals("$tag: looking must not switch anything", enableGlass, model.settings.liquidGlass)
    }

    private fun assertEditorActiveAndIsolated(tag: String, alternativeBar: Boolean): Rect {
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG).assertCountEquals(1)
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG, useUnmergedTree = true).assertCountEquals(1)
        ui.onAllNodesWithTag(GLASS_EDITOR_DONE_TAG).assertCountEquals(1)
        val sheetBounds = ui.onNodeWithTag(GLASS_EDITOR_SHEET_TAG).assertReachableWithinRoot(ui, "$tag editor sheet")
        ui.onNodeWithTag(GLASS_EDITOR_DONE_TAG).assertReachableWithinRoot(ui, "$tag Done button")
        ui.onNodeWithTag(GLASS_EDITOR_SWITCH_TAG).assertReachableWithinRoot(ui, "$tag Liquid Glass switch")

        val pillText = label("Search places")
        val pillNode = ui.onNodeWithText(pillText, useUnmergedTree = true)
        val pillBounds = pillNode.assertReachableWithinRoot(ui, "$tag preview map pill")
        assertRectsDoNotOverlap("$tag preview map pill", pillBounds, "$tag editor sheet", sheetBounds)
        ui.onAllNodesWithText(pillText).assertCountEquals(0)
        assertTrue(
            "$tag preview map pill must be hidden from accessibility",
            pillNode.fetchSemanticsNode().hasAncestor { SemanticsProperties.HideFromAccessibility in it.config },
        )

        ui.onAllNodesWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertCountEquals(0)
        ui.onAllNodesWithTag("settings-list").assertCountEquals(0)
        ui.onAllNodesWithContentDescription(label("Close")).assertCountEquals(0)
        val hiddenBarLabels =
            if (alternativeBar) listOf("Satellite", "Maps", "Settings") else listOf("More", "Show my location")
        hiddenBarLabels.forEach { ui.onAllNodesWithContentDescription(label(it)).assertCountEquals(0) }

        val actionable =
            ui.onAllNodes(hasClickAction() or SemanticsMatcher.keyIsDefined(SemanticsActions.SetProgress))
                .fetchSemanticsNodes()
        assertTrue("$tag editor must expose actionable controls", actionable.isNotEmpty())
        assertTrue(
            "$tag every actionable node must live inside $GLASS_EDITOR_SHEET_TAG",
            actionable.all { it.inEditorSheet() },
        )
        return pillBounds
    }

    private fun assertReturnedOnlyToSettings(expectedStack: List<Panel>) {
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG).assertCountEquals(0)
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG, useUnmergedTree = true).assertCountEquals(0)
        assertEquals(Panel.Settings, model.panel)
        assertEquals(expectedStack, model.stack.toList())
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed()
    }

    private fun SemanticsNode.inEditorSheet(): Boolean = hasAncestor {
        it.config.getOrNull(SemanticsProperties.TestTag) == GLASS_EDITOR_SHEET_TAG
    }

    private fun SemanticsNode.hasAncestor(match: (SemanticsNode) -> Boolean): Boolean =
        generateSequence(this) { it.parent }.any(match)
}
