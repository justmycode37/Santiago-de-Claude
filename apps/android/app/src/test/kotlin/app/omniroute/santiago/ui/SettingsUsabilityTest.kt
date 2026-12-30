package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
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
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SettingsUsabilityTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
        }
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mountSantiago(
        reducedMotion: Boolean = true,
        layoutDirection: LayoutDirection? = null,
        fontScale: Float? = null,
        onCompose: @Composable () -> Unit = {},
    ) {
        host.get().setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, dark) {
                    val density = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides (fontScale?.let { Density(density.density, it) } ?: density),
                        LocalLayoutDirection provides (layoutDirection ?: LocalLayoutDirection.current),
                        LocalReducedMotion provides reducedMotion,
                    ) {
                        onCompose()
                        Santiago(model, dark)
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private fun place(index: Int): Place =
        Place.newBuilder()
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
        assertTrue(keys.indexOf("reset-group") > keys.indexOf("dev-group"))
        assertNull(resolveSettingsSectionIndex(keys, "missing"))

        val dynamicSubset =
            listOf(
                SettingsSectionTarget("saved-head", "Saved places"),
                SettingsSectionTarget("dev-head", "Dev"),
            )
        val subsetKeys = settingsListItemKeys(dynamicSubset)
        assertEquals(1, resolveSettingsSectionIndex(subsetKeys, "saved-head"))
        assertEquals(4, resolveSettingsSectionIndex(subsetKeys, "dev-head"))
        assertNull(resolveSettingsSectionIndex(subsetKeys, "access-head"))
        assertNull(resolveSettingsSectionIndex(subsetKeys, "reset-group"))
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
        val insets =
            WindowInsetsCompat.Builder()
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

        val description =
            "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor."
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

    @Test
    fun unmergedTreeExposesLocalizedLabelsOn48dpClickTargetsWithoutDecorativeDuplicates() {
        mountSantiago(reducedMotion = true)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        // Section navigator: accessible name is on the clickable 48dp IconButton itself, not the inner Icon.
        ui.onAllNodesWithContentDescription("Jump to section", useUnmergedTree = true).assertCountEquals(1)
        val navNode = ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).fetchSemanticsNode()
        assertEquals(SETTINGS_SECTION_NAV_TAG, navNode.config.getOrNull(SemanticsProperties.TestTag))
        assertTrue("Expected OnClick on unmerged Jump to section button", SemanticsActions.OnClick in navNode.config)
        assertEquals(Role.Button, navNode.config.getOrNull(SemanticsProperties.Role))
        assertEquals("Collapsed", navNode.config.getOrNull(SemanticsProperties.StateDescription))
        assertEquals(listOf("Jump to section"), navNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertTrue("Decorative inner icon must remain unlabeled", navNode.children.isEmpty())
        assertTrue("Navigator width ${navNode.boundsInRoot.width}", navNode.boundsInRoot.width >= 48f)
        assertTrue("Navigator height ${navNode.boundsInRoot.height}", navNode.boundsInRoot.height >= 48f)

        ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).performClick()
        ui.waitForIdle()
        assertEquals(
            "Expanded",
            ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true)
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )
        ui.onNodeWithTag("settings-nav-personal-head").assertIsDisplayed().assert(isSelected())
        ui.onNodeWithTag("settings-nav-about-head").performClick()
        ui.waitForIdle()
        assertEquals(
            "Collapsed",
            ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true)
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )

        // Header close action (closeAtEnd = true): label on 48dp clickable IconButton, inner Icon unlabeled.
        ui.onAllNodesWithContentDescription("Close", useUnmergedTree = true).assertCountEquals(1)
        val closeNode = ui.onNodeWithContentDescription("Close", useUnmergedTree = true).fetchSemanticsNode()
        assertTrue("Expected OnClick on unmerged Close button", SemanticsActions.OnClick in closeNode.config)
        assertEquals(Role.Button, closeNode.config.getOrNull(SemanticsProperties.Role))
        assertEquals(listOf("Close"), closeNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertTrue("Decorative close icon must remain unlabeled", closeNode.children.isEmpty())
        assertTrue("Close width ${closeNode.boundsInRoot.width}", closeNode.boundsInRoot.width >= 48f)
        assertTrue("Close height ${closeNode.boundsInRoot.height}", closeNode.boundsInRoot.height >= 48f)

        ui.onNodeWithContentDescription("Close", useUnmergedTree = true).performClick()
        ui.waitForIdle()
        assertNull(model.panel)

        // Header back action (closeAtEnd = false): label on 48dp clickable IconButton, inner Icon unlabeled.
        ui.runOnIdle { model.push(Panel.Language) }
        ui.waitForIdle()
        ui.onAllNodesWithContentDescription("Back", useUnmergedTree = true).assertCountEquals(1)
        val backNode = ui.onNodeWithContentDescription("Back", useUnmergedTree = true).fetchSemanticsNode()
        assertTrue("Expected OnClick on unmerged Back button", SemanticsActions.OnClick in backNode.config)
        assertEquals(Role.Button, backNode.config.getOrNull(SemanticsProperties.Role))
        assertEquals(listOf("Back"), backNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertTrue("Decorative back icon must remain unlabeled", backNode.children.isEmpty())
        assertTrue("Back width ${backNode.boundsInRoot.width}", backNode.boundsInRoot.width >= 48f)
        assertTrue("Back height ${backNode.boundsInRoot.height}", backNode.boundsInRoot.height >= 48f)

        ui.onNodeWithContentDescription("Back", useUnmergedTree = true).performClick()
        ui.waitForIdle()
        assertNull(model.panel)

        // Same-page stepper icon buttons also carry labels on their 48dp clickable boxes.
        host.get().setContent {
            SantiagoTheme("en", false) {
                SantiagoStepper(
                    value = 2,
                    min = 0,
                    max = 15,
                    decreaseLabel = "Decrease",
                    increaseLabel = "Increase",
                    valueLabel = "2 min",
                    onChange = {},
                )
            }
        }
        ui.waitForIdle()
        for (label in listOf("Decrease", "Increase")) {
            ui.onAllNodesWithContentDescription(label, useUnmergedTree = true).assertCountEquals(1)
            val node = ui.onNodeWithContentDescription(label, useUnmergedTree = true).fetchSemanticsNode()
            assertTrue("Expected OnClick on unmerged $label stepper", SemanticsActions.OnClick in node.config)
            assertEquals(Role.Button, node.config.getOrNull(SemanticsProperties.Role))
            assertEquals("2 min", node.config.getOrNull(SemanticsProperties.StateDescription))
            assertTrue("Decorative stepper icon for $label must remain unlabeled", node.children.isEmpty())
            assertTrue("$label width ${node.boundsInRoot.width}", node.boundsInRoot.width >= 48f)
            assertTrue("$label height ${node.boundsInRoot.height}", node.boundsInRoot.height >= 48f)
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun localizedCompactRtlSectionNavigatorPreservesLabelsOrderAndPopupDismissal() {
        model.settings.chooseLanguage("de")
        model.settings.chooseTheme("dark")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        mountSantiago(reducedMotion = false, layoutDirection = LayoutDirection.Rtl)
        awaitExperienceDictionary(ui, host.get(), "de")

        val engine = AppLocalization.engine(host.get())
        val jumpLabel = engine.translate("Jump to section")
        val closeLabel = engine.translate("Close")
        val collapsedLabel = engine.translate("Collapsed")
        val expandedLabel = engine.translate("Expanded")
        val settingsTitle = engine.translate("Settings")
        assertEquals("Zu Abschnitt springen", jumpLabel)
        assertEquals("Schliessen", closeLabel)
        assertEquals("Eingeklappt", collapsedLabel)
        assertEquals("Ausgeklappt", expandedLabel)

        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        // Default state: menu collapsed and absent.
        ui.onNodeWithTag("settings-nav-dev-head").assertDoesNotExist()
        ui.onAllNodesWithContentDescription(jumpLabel, useUnmergedTree = true).assertCountEquals(1)
        ui.onAllNodesWithContentDescription(closeLabel, useUnmergedTree = true).assertCountEquals(1)

        val navNode = ui.onNodeWithContentDescription(jumpLabel, useUnmergedTree = true).fetchSemanticsNode()
        val closeNode = ui.onNodeWithContentDescription(closeLabel, useUnmergedTree = true).fetchSemanticsNode()
        val titleNode =
            ui.onNode(
                    SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading) and hasText(settingsTitle),
                )
                .fetchSemanticsNode()

        assertEquals(collapsedLabel, navNode.config.getOrNull(SemanticsProperties.StateDescription))
        assertTrue(SemanticsActions.OnClick in navNode.config)
        assertTrue(SemanticsActions.OnClick in closeNode.config)
        assertTrue(navNode.children.isEmpty())
        assertTrue(closeNode.children.isEmpty())
        assertTrue(
            "RTL header should mirror Close < Navigator < Title",
            closeNode.boundsInRoot.center.x < navNode.boundsInRoot.center.x,
        )
        assertTrue(
            "RTL header should mirror Navigator < Title",
            navNode.boundsInRoot.center.x < titleNode.boundsInRoot.center.x,
        )

        // Open navigator: verify exact menu order, translated labels, sizing, selection, and clean dismissal.
        ui.onNodeWithContentDescription(jumpLabel, useUnmergedTree = true).performClick()
        ui.waitForIdle()
        assertEquals(
            expandedLabel,
            ui.onNodeWithContentDescription(jumpLabel, useUnmergedTree = true)
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )
        ui.onNodeWithTag("settings-nav-personal-head").assert(isSelected())

        var previousTop = Float.NEGATIVE_INFINITY
        for (target in settingsSectionTargets) {
            val expectedTitle = engine.translate(target.title)
            val item = ui.onNodeWithTag("settings-nav-${target.key}").assertIsDisplayed().assert(hasText(expectedTitle))
            val bounds = item.fetchSemanticsNode().boundsInRoot
            assertTrue("Expected ${target.key} height >= 48f, got ${bounds.height}", bounds.height >= 48f)
            assertTrue("Expected ${target.key} width <= 360f, got ${bounds.width}", bounds.width <= 360f)
            assertTrue(
                "Expected ${target.key} below previous item ($previousTop -> ${bounds.top})",
                bounds.top > previousTop,
            )
            previousTop = bounds.top
        }

        ui.onNodeWithTag("settings-nav-dev-head").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("settings-nav-dev-head").assertDoesNotExist()
        assertEquals(
            collapsedLabel,
            ui.onNodeWithContentDescription(jumpLabel, useUnmergedTree = true)
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed()
    }

    @Test
    fun normalMotionSectionJumpToDevExposesLiquidGlassAboveInsetsAndBottomBar() {
        assertEquals(
            0,
            trailingSectionOverflowPx(
                contentOffset = 500,
                contentSize = 100,
                viewportEndOffset = 700,
                afterContentPadding = 98,
            ),
        )
        assertEquals(
            38,
            trailingSectionOverflowPx(
                contentOffset = 540,
                contentSize = 100,
                viewportEndOffset = 700,
                afterContentPadding = 98,
            ),
        )
        assertEquals(
            20,
            trailingSectionOverflowPx(
                contentOffset = 20,
                contentSize = 200,
                viewportEndOffset = 200,
                afterContentPadding = 98,
            ),
        )
        // Empty padding above the first row may scroll away too, but only as far as it is needed.
        assertEquals(
            36,
            trailingSectionOverflowPx(
                contentOffset = 20,
                contentSize = 200,
                viewportEndOffset = 200,
                afterContentPadding = 98,
                blankTop = 16,
            ),
        )
        assertEquals(
            28,
            trailingSectionOverflowPx(
                contentOffset = 20,
                contentSize = 110,
                viewportEndOffset = 200,
                afterContentPadding = 98,
                blankTop = 16,
            ),
        )

        repeat(25) { i ->
            model.library.savePlace(place(i), "fav", "Starred Place $i")
        }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        var observedReducedMotion: Boolean? = null
        mountSantiago(reducedMotion = false) {
            observedReducedMotion = isReducedMotion
        }
        assertEquals(false, observedReducedMotion)

        val decor = host.get().window.decorView
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.statusBars(), Insets.of(0, 24, 0, 0))
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                .build()
        ViewCompat.dispatchApplyWindowInsets(decor, insets)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        // Actual animated normal-motion jump to Dev without bottom bar clears 48px nav bar inset.
        ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).performClick()
        ui.onNodeWithTag("settings-nav-dev-head").performClick()
        ui.waitForIdle()

        val rootBounds = rootViewport(ui)
        ui.onNodeWithText("Dev").assertIsDisplayed()
        val toggle = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed().assertIsOff()
        val toggleBounds = toggle.fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected Liquid Glass row top (${toggleBounds.top}) below status inset",
            toggleBounds.top >= 24f,
        )
        assertTrue(
            "Expected Liquid Glass row bottom (${toggleBounds.bottom}) to clear 48px nav bar inset (root bottom=${rootBounds.bottom})",
            toggleBounds.bottom <= rootBounds.bottom - 48f - 24f,
        )

        toggle.performClick()
        ui.waitForIdle()
        toggle.assertIsOn()
        assertTrue(model.settings.liquidGlass)

        // Repeat animated jump from top with floating bottom map bar active.
        ui.runOnIdle {
            model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        }
        ui.waitForIdle()
        ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).performClick()
        ui.onNodeWithTag("settings-nav-personal-head").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Personal preferences").assertIsDisplayed()

        ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).performClick()
        ui.onNodeWithTag("settings-nav-dev-head").performClick()
        ui.waitForIdle()

        ui.onNodeWithText("Dev").assertIsDisplayed()
        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val toggleWithBarBounds =
            ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected Liquid Glass row bottom (${toggleWithBarBounds.bottom}) to clear bar top (${barBounds.top})",
            toggleWithBarBounds.bottom <= barBounds.top - 24f,
        )
        assertTrue(
            "Expected Liquid Glass row bottom (${toggleWithBarBounds.bottom}) to clear 48px nav bar inset",
            toggleWithBarBounds.bottom <= rootBounds.bottom - 48f,
        )
    }

    @Test
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpKeepsSwitchAboveBarWithReducedMotion() {
        assertShortViewportDevSwitchClearsBar(reducedMotion = true)
    }

    @Test
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpKeepsSwitchAboveBarWithNormalMotion() {
        assertShortViewportDevSwitchClearsBar(reducedMotion = false)
    }

    // Legacy graphics gives every text line the same 35px; these use the real font and line heights.
    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpClearsBarWithRealTextAndNormalMotion() {
        assertShortViewportDevSwitchClearsBar(reducedMotion = false)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpClearsBarWithRealTextRtlAndReducedMotion() {
        assertShortViewportDevSwitchClearsBar(reducedMotion = true, layoutDirection = LayoutDirection.Rtl)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpClearsBarWithHugeTextAndNormalMotion() {
        assertHugeTextDevRowIsWholeAboveBar(reducedMotion = false, layoutDirection = LayoutDirection.Ltr)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(qualifiers = "w640dp-h320dp-land-mdpi")
    fun shortViewportDevJumpClearsBarWithHugeTextRtlAndReducedMotion() {
        assertHugeTextDevRowIsWholeAboveBar(reducedMotion = true, layoutDirection = LayoutDirection.Rtl)
    }

    @Test
    @Config(qualifiers = "w640dp-h260dp-land-mdpi")
    fun tooTallDevCardLandsOnItsFirstControlWithLargeText() {
        val (list, toggle) = jumpToDevWithBar(reducedMotion = false, fontScale = 1.8f)
        val safeHeight = list.height - 4f - settingsBottomClearance(true).value
        assertTrue("Card must be too tall for this case (${toggle.height} vs $safeHeight)", toggle.height > safeHeight)
        // The section header and the empty padding above the row's text have scrolled away.
        assertTrue(
            "Expected the first control at the list top (toggle=${toggle.top}, list=${list.top})",
            toggle.top >= list.top && toggle.top <= list.top + 10f,
        )
    }

    /** The row is taller than the padded space here, so it must still show whole between header and bar. */
    private fun assertHugeTextDevRowIsWholeAboveBar(reducedMotion: Boolean, layoutDirection: LayoutDirection) {
        val (list, toggle) = jumpToDevWithBar(reducedMotion, fontScale = 1.8f, layoutDirection = layoutDirection)
        val title =
            ui.onNode(
                    hasText("Liquid Glass") and hasAnyAncestor(hasTestTag(LIQUID_GLASS_TOGGLE_TAG)),
                    useUnmergedTree = true,
                )
                .fetchSemanticsNode()
        // positionInRoot is not clipped by the list, unlike boundsInRoot.
        assertTrue(
            "Row title (${title.positionInRoot.y}) must not scroll under the header (${list.top})",
            title.positionInRoot.y >= list.top - 0.5f,
        )
        val bar = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertTrue("Switch row bottom (${toggle.bottom}) must clear the bar (${bar.top})", toggle.bottom <= bar.top)
    }

    private fun assertShortViewportDevSwitchClearsBar(
        reducedMotion: Boolean,
        layoutDirection: LayoutDirection? = null,
    ) {
        val (list, toggle) = jumpToDevWithBar(reducedMotion, layoutDirection = layoutDirection)
        val safeBottom = list.bottom - settingsBottomClearance(true).value
        assertTrue("Switch row top (${toggle.top}) must be inside the list (${list.top})", toggle.top >= list.top)
        assertTrue(
            "Switch row bottom (${toggle.bottom}) must clear the insets and bar ($safeBottom)",
            toggle.bottom <= safeBottom,
        )
    }

    /** Jumps to Dev with system insets and the floating bar; returns list and switch row bounds. */
    private fun jumpToDevWithBar(
        reducedMotion: Boolean,
        fontScale: Float? = null,
        layoutDirection: LayoutDirection? = null,
    ): Pair<Rect, Rect> {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        mountSantiago(reducedMotion = reducedMotion, layoutDirection = layoutDirection, fontScale = fontScale)
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.statusBars(), Insets.of(0, 24, 0, 0))
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                .build()
        ViewCompat.dispatchApplyWindowInsets(host.get().window.decorView, insets)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        ui.onNodeWithTag(SETTINGS_SECTION_NAV_TAG).performClick()
        // The menu scrolls in short windows, so invoke the item rather than tapping its position.
        ui.onNodeWithTag("settings-nav-dev-head").performSemanticsAction(SemanticsActions.OnClick)
        ui.waitForIdle()

        val list = ui.onNodeWithTag("settings-list").fetchSemanticsNode().boundsInRoot
        val toggle = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed().assertIsOff()
        return list to toggle.fetchSemanticsNode().boundsInRoot
    }

    @Composable
    private fun SettingsSectionNavigatorPlaceholder() {
        SantiagoMiniButton(text = "Jump", onClick = {})
    }
}
