package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.core.SnapSpec
import androidx.compose.animation.core.TweenSpec
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.CommunitySettings
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.community.communityGroupKeys
import app.omniroute.santiago.community.communityLayersFlow
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.addonNames
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.runBlocking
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SantiagoStyleAndSettingsTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val bern: Place =
        Place.newBuilder()
            .setName("Bern")
            .setId("st:Parentch:1:sloid:7000")
            .setPos(coord(46.9487, 7.4392))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, 0).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
        activity.setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, dark) {
                    Santiago(model, dark)
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun largeTextShowsFullSettingNamesValuesAndGestureInstructions() {
        val title = "Bottom map bar (experimental)"
        val detail =
            "Drag across the bar to preview Satellite, Maps or Settings. Tap the pin to see layers, " +
                "or hold it and slide up to choose one."
        val language = "Français (Suisse)"
        host.get().setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 1.6f)) {
                SantiagoTheme("en", false) {
                    Column(Modifier.width(320.dp)) {
                        WebSettingsEntry("Active language", WebIcons.Language, value = language, onClick = {})
                        WebSettingsToggle(title, true, WebIcons.Addons, detail = detail) {}
                    }
                }
            }
        }
        for (value in listOf("Active language", language, title, detail)) {
            val results = mutableListOf<TextLayoutResult>()
            val node = ui.onNodeWithText(value, useUnmergedTree = true).assertIsDisplayed()
            node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
            val bounds = node.fetchSemanticsNode().boundsInRoot
            val layout = results.single()
            assertFalse(value, layout.didOverflowHeight)
            assertEquals(value, value.length, layout.getLineEnd(layout.lineCount - 1, visibleEnd = true))
            repeat(layout.lineCount) { line ->
                assertFalse(value, layout.isLineEllipsized(line))
                assertTrue(
                    "$value at $bounds (line $line)",
                    layout.getLineRight(line) - layout.getLineLeft(line) <= bounds.width + 1,
                )
                assertTrue(value, layout.getLineBottom(line) <= bounds.height + 1)
            }
        }
    }

    @Test
    fun webPaletteIconsAndMotionSpecsMatchLightDarkAndReducedMotion() {
        assertEquals(Color(0xFF344D77), LightSantiagoColors.navy)
        assertEquals(LightSantiagoColors.navy, Navy)
        assertEquals(LightSantiagoColors.tang, Tang)
        assertEquals(LightSantiagoColors.sun, Sun)
        assertEquals(LightSantiagoColors.rose, Rose)
        assertEquals(Color(0xFFF2F2F7), LightSantiagoColors.settingsBg)
        assertEquals(Color(0xFF000000), DarkSantiagoColors.settingsBg)
        assertEquals(Color(0xFF1C1C1E), DarkSantiagoColors.settingsCard)
        assertEquals(Color(0xFF4A6AA3), DarkSantiagoColors.userBlue)
        assertEquals(Color(0xFF9DB4DD), DarkSantiagoColors.accentInk)

        assertTrue(SantiagoMotion.springTween<Float>(300, reducedMotion = false) is TweenSpec)
        assertTrue(SantiagoMotion.springTween<Float>(300, reducedMotion = true) is SnapSpec)
        assertTrue(SantiagoMotion.sizeSpring(reducedMotion = true) is SnapSpec)

        val allWebPaths =
            listOf(
                WebIcons.Language,
                WebIcons.Addons,
                WebIcons.HalfFare,
                WebIcons.Newcomer,
                WebIcons.History,
                WebIcons.Home,
                WebIcons.Work,
                WebIcons.Star,
                WebIcons.Stairs,
                WebIcons.Hills,
                WebIcons.Clock,
                WebIcons.Walk,
                WebIcons.Vibrate,
                WebIcons.LockNotice,
                WebIcons.AutoSpeed,
                WebIcons.Lock,
                WebIcons.Train,
                WebIcons.Tram,
                WebIcons.Bus,
                WebIcons.Boat,
                WebIcons.Cableway,
                WebIcons.Moon,
                WebIcons.LiveVehicles,
                WebIcons.Stations3d,
                WebIcons.Buildings3d,
                WebIcons.TwoFingerTurn,
                WebIcons.AlternativeBar,
                WebIcons.MapPin,
                WebIcons.TripTicket,
                WebIcons.Eye,
                WebIcons.EventsCalendar,
                WebIcons.AdaptiveSport,
                WebIcons.Food,
                WebIcons.Women,
                WebIcons.Terrain,
                WebIcons.Play,
                WebIcons.Info,
                WebIcons.Add,
                WebIcons.Bookmark,
                WebIcons.LessOutside,
            ) + addonNames.keys.map(WebIcons::forAddon)
        for (path in allWebPaths) {
            assertFalse(PathParser().parsePathString(path).toNodes().isEmpty())
        }
    }

    @Test
    fun settingsScreenMatchesWebStructureWithInlineSavedPlacesAndAccessibility() {
        ui.runOnIdle {
            model.library.savePlace(bern, "fav", "Station Bern")
            model.push(Panel.Settings)
        }
        // Top card has Language + Add-ons and header close button
        ui.onNodeWithContentDescription("Close").assertIsDisplayed()
        ui.onNodeWithText("Language").assertIsDisplayed()
        ui.onNodeWithText("Add-ons").assertIsDisplayed()
        ui.onNodeWithText("Personal preferences").assertIsDisplayed()
        ui.onNodeWithText("Remember searches").assertIsDisplayed()

        // Saved places are inline on Settings
        val list = ui.onNodeWithTag("settings-list")
        list.performScrollToNode(hasText("Saved places"))
        ui.onNodeWithText("Saved places").assertIsDisplayed()
        // Scrolling stops as soon as the heading shows, so go on to the last row: the group fits on one screen.
        list.performScrollToNode(hasText("Rename"))
        ui.onNodeWithText("Home").assertIsDisplayed()
        ui.onNodeWithText("Work").assertIsDisplayed()
        ui.onNodeWithText("Station Bern").assertIsDisplayed()
        ui.onNodeWithText("Rename").assertIsDisplayed()

        // Walking and accessibility are inline on Settings
        list.performScrollToNode(hasText("Walking and accessibility"))
        ui.onNodeWithText("Walking and accessibility").assertIsDisplayed()
        list.performScrollToNode(hasText("Stairs and access"))
        ui.onNodeWithText("Stairs and access").performClick()
        ui.onNodeWithText("Wheelchair accessible").performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.wheelchair) }

        list.performScrollToNode(hasContentDescription("More extra change time"))
        ui.onNodeWithContentDescription("More extra change time").performClick()
        ui.runOnIdle { assertEquals(1, model.settings.prefs.extraChangeMin) }

        // Walking speed slider
        list.performScrollToNode(hasText("Walking speed"))
        ui.onNodeWithText("Walking speed").assertIsDisplayed()
        list.performScrollToNode(hasContentDescription("Normal"))
        ui.onNodeWithContentDescription("Normal").performSemanticsAction(SemanticsActions.SetProgress) {
            it(4f)
        }
        ui.runOnIdle { assertEquals(6.5, model.settings.prefs.walkKmh, 0.01) }

        // Transport types & Map and display
        list.performScrollToNode(hasText("Transport types"))
        ui.onNodeWithText("Transport types").assertIsDisplayed()
        list.performScrollToNode(hasText("Cable car and funicular"))
        ui.onNodeWithText("Cable car and funicular").assertIsDisplayed()

        list.performScrollToNode(hasText("Bottom map bar (experimental)"))
        val barSwitch = ui.onNodeWithText("Bottom map bar (experimental)")
        barSwitch.assert(isToggleable()).assertIsOff()
        barSwitch.performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.alternativeSettings) }
        barSwitch.assertIsOn()

        // The theme has one control, at the top of the page and no longer among the map options.
        ui.onNodeWithText("Dark mode").assertDoesNotExist()
        list.performScrollToNode(hasText("App theme"))
        ui.onNodeWithText("App theme").assertIsDisplayed()
        ui.onNodeWithText("Dark").performClick()
        ui.runOnIdle { assertEquals("dark", model.settings.theme) }
        ui.onNodeWithText("Dark").assert(isSelected())
    }

    @Test
    fun addonsScreenShowsInlinePreferencesForEnabledAddons() {
        ui.runOnIdle {
            model.settings.addon("station-3d", true)
            model.settings.addon("fares", true)
            model.settings.addon("places", true)
            model.settings.addon("events", true)
            model.push(Panel.Addons)
        }

        val addonsList = ui.onNodeWithTag("addons-list")
        addonsList.performScrollToNode(hasText("First-person walk-through"))
        ui.onNodeWithText("First-person walk-through").assertIsDisplayed()

        addonsList.performScrollToNode(hasText("Trip history"))
        ui.onNodeWithText("Trip history").performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.fareTracking) }
        addonsList.performScrollToNode(hasText("Fare suggestions"))
        ui.onNodeWithText("Fare suggestions").assertIsDisplayed()

        addonsList.performScrollToNode(hasText("Map layers"))
        ui.onNodeWithText("Map layers").performClick()
        addonsList.performScrollToNode(hasText("Shown on the map"))
        ui.onNodeWithText("Shown on the map").assertIsDisplayed()

        addonsList.performScrollToNode(hasText("Blind or low vision"))
        ui.onNodeWithText("Blind or low vision").assertIsDisplayed()
    }

    @Test
    fun addonsScreenSplitsInstalledAvailableAndExpandsDisclosure() {
        ui.runOnIdle { model.push(Panel.Addons) }
        val addonsList = ui.onNodeWithTag("addons-list")
        ui.onNodeWithText("Available").assertIsDisplayed()
        ui.onNodeWithText("3D stations").performClick()
        ui.runOnIdle { assertEquals(true, model.settings.addons["station-3d"]) }

        ui.onNodeWithText("Installed").assertIsDisplayed()
        ui.onAllNodesWithText("About this add-on").onFirst().performClick()
        addonsList.performScrollToNode(hasText("Open"))
        ui.onNodeWithText("Open").assertIsDisplayed()
        addonsList.performScrollToNode(hasText("Remove"))
        ui.onNodeWithText("Remove").performClick()
        ui.onNodeWithText("Cancel").performClick()
        ui.runOnIdle { assertEquals(true, model.settings.addons["station-3d"]) }
    }

    @Test
    fun savedOptionsAndLanguageRoutesRemainReachableAndFunctional() {
        ui.runOnIdle {
            model.library.savePlace(bern, "fav", "Station Bern")
            model.push(Panel.Saved)
        }
        ui.onNodeWithText("Home").assertIsDisplayed()
        ui.onNodeWithText("Work").assertIsDisplayed()
        ui.onNodeWithText("Station Bern").assertIsDisplayed()

        ui.runOnIdle {
            model.back()
            model.push(Panel.Options)
        }
        ui.onNodeWithText("Travel options").assertIsDisplayed()
        ui.onNodeWithText("Wheelchair").performScrollTo().assertIsDisplayed()

        ui.runOnIdle {
            model.back()
            model.push(Panel.Language)
        }
        ui.onNode(hasSetTextAction()).performTextInput("German")
        val germanRow =
            ui.onNode(
                SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.RadioButton) and hasText("German"),
            )
        germanRow.performClick()
        ui.runOnIdle {
            assertEquals("de", model.settings.language)
            assertNull(model.panel)
        }

        ui.runOnIdle { model.push(Panel.Language) }
        ui.onAllNodes(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.RadioButton) and isSelected())
            .onFirst()
            .assertExists()
    }

    @Test
    fun reducedMotionPreferenceDisablesMotionSpecs() {
        val reducedHost = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        var observedReduced = false
        reducedHost.get().setContent {
            CompositionLocalProvider(LocalReducedMotion provides true) {
                observedReduced = isReducedMotion
                SantiagoSwitch(checked = true, onCheckedChange = {})
            }
        }
        ui.waitForIdle()
        assertTrue(observedReduced)
        assertFalse(SantiagoMotion.springTween<Float>(300, reducedMotion = true) is TweenSpec)
        reducedHost.pause().stop().destroy()
    }

    @Test
    fun addonsScreenRapidLayerTogglesSurviveFastBackAndReEntry() = runBlocking {
        val activity = host.get()
        ui.runOnIdle {
            model.settings.addon("places", true)
            model.settings.addon("events", true)
            model.settings.applyCommunitySettings(activity)
            model.push(Panel.Addons)
        }
        val addonsList = ui.onNodeWithTag("addons-list")
        addonsList.performScrollToNode(hasText("Map layers"))
        ui.onNodeWithText("Map layers").performClick()

        // Rapid toggle sequence across Places and Events followed by immediate Back navigation.
        addonsList.performScrollToNode(hasText("Toilets"))
        ui.onNodeWithText("Toilets").performScrollTo().performClick()
        ui.onNodeWithText("Toilets").performClick()
        ui.onNodeWithText("Toilets").performClick()
        addonsList.performScrollToNode(hasText("Drinking water"))
        ui.onNodeWithText("Drinking water").performScrollTo().performClick()
        addonsList.performScrollToNode(hasText("Health & emergency"))
        ui.onNodeWithText("Health & emergency").performScrollTo().performClick()
        addonsList.performScrollToNode(hasText("Events on the map"))
        ui.onNodeWithText("Events on the map").performScrollTo().performClick()
        ui.runOnIdle { model.back() }
        ui.waitForIdle()

        assertEquals(setOf("health"), communityLayersFlow(activity).value.on)
        val hiddenJson = model.storage.json("app-settings").getJSONArray("mapHidden")
        val hiddenSet = (0 until hiddenJson.length()).mapTo(mutableSetOf()) { hiddenJson.optString(it) }
        assertEquals((communityGroupKeys() - setOf("health")).toSet(), hiddenSet)

        // Re-enter AddonsScreen: switches and count match immediately without reverting or losing writes.
        ui.runOnIdle { model.push(Panel.Addons) }
        ui.waitForIdle()
        val reenteredList = ui.onNodeWithTag("addons-list")
        reenteredList.performScrollToNode(hasText("Map layers"))
        ui.onNodeWithText("1 / 19").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Map layers").performScrollTo().performClick()

        reenteredList.performScrollToNode(hasText("Events on the map"))
        ui.onNodeWithText("Events on the map").performScrollTo().assertIsOff()
        reenteredList.performScrollToNode(hasText("Toilets"))
        ui.onNodeWithText("Toilets").performScrollTo().assertIsOff()
        reenteredList.performScrollToNode(hasText("Drinking water"))
        ui.onNodeWithText("Drinking water").performScrollTo().assertIsOff()
        reenteredList.performScrollToNode(hasText("Health & emergency"))
        ui.onNodeWithText("Health & emergency").performScrollTo().assertIsOn()

        CommunityEngine.of(activity).settings.awaitPersisted()
        assertEquals(setOf("health"), CommunitySettings(PrefsValues(activity)).layers().on)
    }
}
