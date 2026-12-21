package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.paces
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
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
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SettingsUsabilityTest {
    @get:Rule
    val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mountSantiago(reducedMotion: Boolean = true) {
        host.get().setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides reducedMotion,
            ) {
                SantiagoTheme(model.settings.language, dark) {
                    Santiago(model, dark)
                }
            }
        }
        ui.waitForIdle()
    }

    private fun place(index: Int): Place = Place.newBuilder()
        .setName("Station $index")
        .setId("st:test:$index")
        .setPos(coord(46.94 + index * 0.001, 7.43 + index * 0.001))
        .setKind(PlaceKind.PLACE_KIND_STATION)
        .addModes(Mode.MODE_RAIL)
        .build()

    @Test
    fun sectionKeysAndActiveSectionStaySynchronized() {
        val keys = settingsListItemKeys()
        assertEquals(keys.size, keys.distinct().size)
        for (target in settingsSectionTargets) {
            val idx = resolveSettingsSectionIndex(keys, target.key)
            assertNotNull("Missing key for ${target.key}", idx)
            assertEquals(target.key, activeSettingsSectionKey(idx!!, keys))
        }
        assertEquals("personal-head", activeSettingsSectionKey(0, keys))
        assertEquals("saved-head", activeSettingsSectionKey(keys.indexOf("saved-group"), keys))
        assertEquals("dev-head", activeSettingsSectionKey(999, keys))
        assertNull(resolveSettingsSectionIndex(keys, "missing"))

        val dynamicSubset = listOf(
            SettingsSectionTarget("saved-head", "Saved places"),
            SettingsSectionTarget("dev-head", "Dev"),
        )
        val subsetKeys = settingsListItemKeys(dynamicSubset)
        assertEquals(1, resolveSettingsSectionIndex(subsetKeys, "saved-head"))
        assertEquals(4, resolveSettingsSectionIndex(subsetKeys, "dev-head"))
        assertNull(resolveSettingsSectionIndex(subsetKeys, "access-head"))
    }

    @Test
    fun sectionNavigatorJumpsOverManyStarredPlacesAndClearsBottomBar() {
        repeat(25) { i ->
            model.library.savePlace(place(i), "fav", "Starred Place $i")
        }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        mountSantiago(reducedMotion = true)
        val decor = host.get().window.decorView
        val insets = WindowInsetsCompat.Builder()
            .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
            .build()
        ViewCompat.dispatchApplyWindowInsets(decor, insets)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        val navButton = ui.onNodeWithTag(SETTINGS_SECTION_NAV_TAG)
        assertEquals("Collapsed", navButton.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        navButton.performClick()
        assertEquals("Expanded", navButton.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        ui.onNodeWithTag("settings-nav-personal-head").assert(isSelected())

        ui.onNodeWithTag("settings-nav-access-head").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Walking and accessibility").assertIsDisplayed()
        assertEquals("Collapsed", navButton.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        navButton.performClick()
        ui.onNodeWithTag("settings-nav-dev-head").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Dev").assertIsDisplayed()
        val toggle = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed().assertIsOff()
        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val toggleBounds = toggle.fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected Liquid Glass row bottom (${toggleBounds.bottom}) to clear bar top (${barBounds.top})",
            toggleBounds.bottom <= barBounds.top - 24f,
        )
    }

    @Test
    fun headingsChoicesSpeedSliderClarifiedBarAndResetDialogMatchContract() {
        mountSantiago(reducedMotion = true)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        assertTrue(
            SemanticsProperties.Heading in ui.onNodeWithText("Settings").fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.Heading in ui.onNodeWithText("Personal preferences").fetchSemanticsNode().config,
        )

        // Jump to Walking and accessibility: choice expand state & radio menu item role.
        ui.onNodeWithTag(SETTINGS_SECTION_NAV_TAG).performClick()
        ui.onNodeWithTag("settings-nav-access-head").performClick()
        ui.waitForIdle()
        assertTrue(
            SemanticsProperties.Heading in ui.onNodeWithText("Walking and accessibility").fetchSemanticsNode().config,
        )
        val stairsRow = ui.onNodeWithText("Stairs and access")
        assertEquals("Collapsed", stairsRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        stairsRow.performClick()
        assertEquals("Expanded", stairsRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        val wheelchair = ui.onNodeWithText("Wheelchair accessible")
        assertEquals(Role.RadioButton, wheelchair.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Role))
        val fewerBoth = ui.onNodeWithText("Fewer stairs, no escalators")
        fewerBoth.performClick()
        ui.waitForIdle()
        assertEquals("Collapsed", stairsRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        assertTrue(model.settings.prefs.fewerStairs && model.settings.prefs.noEscalators)

        // Walking speed slider: non-duplicated stateDescription & NaN safety.
        ui.onNodeWithTag(SETTINGS_SECTION_NAV_TAG).performClick()
        ui.onNodeWithTag("settings-nav-speed-head").performClick()
        ui.waitForIdle()
        val slider = ui.onNodeWithContentDescription("Normal")
        assertEquals("4.7 km/h", slider.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        assertFalse(SemanticsProperties.HideFromAccessibility in slider.fetchSemanticsNode().config)
        assertTrue(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithText("Normal", useUnmergedTree = true).fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithText("4.7 km/h", useUnmergedTree = true).fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithText("Slow", useUnmergedTree = true).fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithText("Fast", useUnmergedTree = true).fetchSemanticsNode().config,
        )
        slider.performSemanticsAction(SemanticsActions.SetProgress) { it(Float.NaN) }
        assertEquals(paces[2], model.settings.prefs.walkKmh, 0.001)

        val credits = ui.onNodeWithText("Walking map credits")
        assertEquals("Collapsed", credits.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        credits.performClick()
        assertEquals("Expanded", credits.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        // Map and display: clarified bottom map bar guidance.
        ui.onNodeWithTag(SETTINGS_SECTION_NAV_TAG).performClick()
        ui.onNodeWithTag("settings-nav-map-head").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Bottom map bar (experimental)"))
        ui.onNodeWithText(SETTINGS_ALTERNATIVE_BAR_DETAIL, useUnmergedTree = true).assertIsDisplayed()

        // Reset all settings footnote and confirmation dialog match Settings.reset().
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Reset all settings"))
        ui.onNodeWithText(SETTINGS_RESET_FOOTNOTE_TEXT).assertIsDisplayed()
        ui.onNodeWithText("Reset all settings").performClick()
        ui.onNodeWithText(SETTINGS_RESET_DIALOG_TEXT).assertIsDisplayed()
        ui.onNodeWithText("Cancel").performClick()
        ui.waitForIdle()
    }

    @Test
    fun addonAboutDisclosureExposesExpandStateWithoutDuplicateDescription() {
        model.settings.addon("station-3d", true)
        mountSantiago(reducedMotion = true)
        ui.runOnIdle { model.push(Panel.Addons) }
        ui.waitForIdle()

        val description = "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor."
        val about = ui.onNode(hasTestTag(addonAboutTag("station-3d")) and hasText("About this add-on"))
        about.assertIsDisplayed()
        assertTrue(
            "About disclosure height ${about.fetchSemanticsNode().boundsInRoot.height}",
            about.fetchSemanticsNode().boundsInRoot.height >= 48f,
        )
        assertEquals("Collapsed", about.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        ui.onAllNodesWithText(description, useUnmergedTree = true).assertCountEquals(1)

        about.performClick()
        ui.waitForIdle()
        assertEquals("Expanded", about.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        ui.onAllNodesWithText(description, useUnmergedTree = true).assertCountEquals(1)

        about.performClick()
        ui.waitForIdle()
        assertEquals("Collapsed", about.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        ui.onAllNodesWithText(description, useUnmergedTree = true).assertCountEquals(1)
    }

    @Test
    fun largeTextWrapsLongChoiceLabelHeaderAndSliderWithoutOverflow() {
        val choiceTitle = "Stairs and access"
        val choiceValue = "Fewer stairs, no escalators"
        val speedReadout = "4.7 km/h"
        host.get().setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 1.6f)) {
                SantiagoTheme("en", false) {
                    Column(Modifier.width(320.dp)) {
                        SantiagoPageHeader(
                            title = "Settings",
                            onBack = {},
                            closeAtEnd = true,
                            actions = {
                                SettingsSectionNavigatorPlaceholder()
                            },
                        )
                        WebSettingsChoiceRow(
                            title = choiceTitle,
                            iconPath = WebIcons.Stairs,
                            iconColor = santiagoColors.navy,
                            options = listOf("both" to choiceValue),
                            selected = "both",
                            onSelect = {},
                        )
                        SantiagoSpeedSlider(
                            presets = listOf("Slow" to 3.0, "Normal" to 4.7, "Fast" to 6.5),
                            selectedIndex = 1,
                            onSelectIndex = {},
                        )
                    }
                }
            }
        }
        for (value in listOf("Settings", choiceTitle, choiceValue, speedReadout)) {
            val results = mutableListOf<TextLayoutResult>()
            val node = ui.onNodeWithText(value, useUnmergedTree = true).assertIsDisplayed()
            node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
            val layout = results.single()
            assertFalse(value, layout.didOverflowHeight)
            assertEquals(value, value.length, layout.getLineEnd(layout.lineCount - 1, visibleEnd = true))
            repeat(layout.lineCount) { line ->
                assertFalse(value, layout.isLineEllipsized(line))
            }
        }
    }

    @Test
    fun interactiveControlsMeetMinimum48dpTouchTargets() {
        var switchChecked by mutableStateOf(false)
        host.get().setContent {
            SantiagoTheme("en", false) {
                Column {
                    SantiagoMiniButton(text = "Rename", onClick = {})
                    SantiagoStepper(
                        value = 2,
                        min = 0,
                        max = 15,
                        decreaseLabel = "Decrease",
                        increaseLabel = "Increase",
                        valueLabel = "2 min",
                        onChange = {},
                    )
                    SantiagoSwitch(checked = switchChecked, onCheckedChange = { switchChecked = it })
                    SantiagoExpandableFootnote(summary = "Credits", body = "Details")
                }
            }
        }
        val renameBounds = ui.onNodeWithText("Rename").fetchSemanticsNode().boundsInRoot
        assertTrue("Rename width ${renameBounds.width}", renameBounds.width >= 48f)
        assertTrue("Rename height ${renameBounds.height}", renameBounds.height >= 48f)

        val decNode = ui.onNodeWithContentDescription("Decrease").fetchSemanticsNode()
        assertEquals("2 min", decNode.config.getOrNull(SemanticsProperties.StateDescription))
        assertTrue("Stepper height ${decNode.boundsInRoot.height}", decNode.boundsInRoot.height >= 48f)

        val switchNode = ui.onNode(isToggleable())
        switchNode.assertIsOff()
        val switchSemantics = switchNode.fetchSemanticsNode()
        assertEquals(Role.Switch, switchSemantics.config.getOrNull(SemanticsProperties.Role))
        val switchBounds = switchSemantics.boundsInRoot
        assertTrue("Switch width ${switchBounds.width}", switchBounds.width >= 51f)
        assertTrue("Switch height ${switchBounds.height}", switchBounds.height >= 48f)
        switchNode.performClick()
        ui.waitForIdle()
        switchNode.assertIsOn()
        assertTrue(switchChecked)

        val creditsBounds = ui.onNodeWithText("Credits").fetchSemanticsNode().boundsInRoot
        assertTrue("Footnote height ${creditsBounds.height}", creditsBounds.height >= 48f)
    }

    @androidx.compose.runtime.Composable
    private fun SettingsSectionNavigatorPlaceholder() {
        SantiagoMiniButton(text = "Jump", onClick = {})
    }
}
