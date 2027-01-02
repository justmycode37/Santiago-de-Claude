package app.omniroute.santiago.ui

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.LayoutDirection
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.Follow
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.PlanRequest
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Lean UX matrix validating core phone & wide-screen flows across compact localized large-font, RTL, dark mode, wide
 * and side-sheet states.
 *
 * Run fast behavioral assertions with `:app:testDebugUnitTest --tests "*.PhoneExperienceTest"`. Add `-PsantiagoScreens`
 * to emit fresh PNGs under `apps/android/app/build/reports/screens/ux_*.png`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PhoneExperienceTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private val planRequests = CopyOnWriteArrayList<PlanRequest>()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        planRequests.clear()
        model =
            Planner(
                activity.application,
                PhoneExperienceFixtures.offlineClient(planRequests),
            )
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            Follow.stop(host.get().application)
            AppLocalization.setLanguage(host.get(), "en")
        }
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun awaitPlan() {
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            model.plan != null || model.planError != null
        }
        ui.runOnIdle { assertNull(model.planError) }
        ui.waitForIdle()
    }

    private fun awaitDeparture(headsign: String) {
        val matcher = boardDepartureRowMatcher(headsign, label("Follow vehicle"))
        ui.waitUntil(10_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            ui.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty()
        }
        ui.waitForIdle()
    }

    private fun label(english: String): String = AppLocalization.engine(host.get()).translate(english)

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compactGermanLargeFontHomeSettingsAndJourneyFlow() {
        model.settings.chooseLanguage("de")
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.library.savePlace(PhoneExperienceFixtures.bern, "home")
        model.library.savePlace(PhoneExperienceFixtures.cafe, "fav", "Büro Bern")

        mountPhoneExperience(host.get(), ui, model, fontScale = 1.4f)
        awaitExperienceDictionary(ui, host.get(), "de")

        // Home: search trigger and top-end chrome controls stay inside viewport without overlap.
        val searchBounds =
            ui.onNodeWithText(label("Search places")).assertReachableWithinRoot(ui, "DE compact search pill")
        val moreBounds =
            ui.onNodeWithContentDescription(label("More")).assertReachableWithinRoot(ui, "DE compact More button")
        val locateBounds =
            ui.onNodeWithContentDescription(label("Show my location"))
                .assertReachableWithinRoot(ui, "DE compact Locate button")
        assertRectsDoNotOverlap("Search pill", searchBounds, "More button", moreBounds)
        assertRectsDoNotOverlap("More button", moreBounds, "Locate button", locateBounds)
        saveExperienceScreenshot(ui, "ux_compact_de_large_home")

        // Settings: key accessibility choice remains reachable at 1.4x.
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()
        val settingsList = ui.onNodeWithTag("settings-list")
        val stairsLabel = label("Stairs and access")
        val wheelchairLabel = label("Wheelchair accessible")
        settingsList.performScrollToNode(hasText(stairsLabel))
        val stairsNode = ui.onNodeWithText(stairsLabel).performScrollTo()
        stairsNode.assertReachableHorizontally(ui, "DE Stairs and access row")
        stairsNode.performClick()
        ui.onNodeWithText(wheelchairLabel).assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.wheelchair) }
        saveExperienceScreenshot(ui, "ux_compact_de_large_settings")

        // Journey results -> details -> save journey at compact 360dp / 1.4x German font.
        ui.runOnIdle {
            model.back()
            model.origin = PhoneExperienceFixtures.bern
            model.choose(PhoneExperienceFixtures.zurich)
        }
        awaitPlan()
        assertEquals(1, planRequests.size)

        val closeResultsBounds =
            ui.onNodeWithContentDescription(label("Close journey"))
                .assertReachableWithinRoot(ui, "DE Results close button")
        val firstCard = ui.onNode(journeyCardMatcher("IC 1"))
        val firstCardBounds = firstCard.assertReachableHorizontally(ui, "DE IC 1 journey card")
        assertRectsDoNotOverlap("Results close button", closeResultsBounds, "IC 1 card", firstCardBounds)
        saveExperienceScreenshot(ui, "ux_compact_de_large_results")

        firstCard.performClick()
        ui.waitUntil(5_000) { model.panel == Panel.Details }
        ui.waitForIdle()

        val startBounds = ui.onNodeWithText(label("Start")).assertReachableWithinRoot(ui, "DE Details Start button")
        val saveBtn = ui.onNodeWithContentDescription(label("Save journey"))
        val saveBounds = saveBtn.assertReachableWithinRoot(ui, "DE Save journey button")
        val closeDetailsBounds =
            ui.onNodeWithContentDescription(label("Close journey"))
                .assertReachableWithinRoot(ui, "DE Details close button")
        assertRectsDoNotOverlap("Details Start", startBounds, "Save journey", saveBounds)
        assertRectsDoNotOverlap("Details Start", startBounds, "Close journey", closeDetailsBounds)
        saveExperienceScreenshot(ui, "ux_compact_de_large_details")

        saveBtn.performClick()
        ui.runOnIdle {
            model.library.load()
            assertEquals(1, model.library.trips.size)
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compactFrenchLargeFontSearchAndSavedFlow() {
        model.settings.chooseLanguage("fr")
        model.settings.chooseTheme("light")
        model.library.savePlace(PhoneExperienceFixtures.bern, "home")
        model.library.savePlace(PhoneExperienceFixtures.zurich, "work")
        model.library.savePlace(PhoneExperienceFixtures.cafe, "fav", "Café Aare")
        model.library.remember(PhoneExperienceFixtures.olten)
        val (share, dep, arr) = PhoneExperienceFixtures.savedJourneyShare()
        model.library.saveTrip(share, dep, arr)

        mountPhoneExperience(host.get(), ui, model, fontScale = 1.35f)
        awaitExperienceDictionary(ui, host.get(), "fr")

        // Search flow in French at 360dp / 1.35x.
        ui.runOnIdle { model.search(start = false) }
        ui.waitForIdle()
        val inputNode = ui.onNode(hasSetTextAction())
        val inputBounds = inputNode.assertReachableWithinRoot(ui, "FR Search input")
        val backBounds =
            ui.onNodeWithContentDescription(label("Back")).assertReachableWithinRoot(ui, "FR Search back button")
        assertRectsDoNotOverlap("Search back button", backBounds, "Search input", inputBounds)

        inputNode.performTextInput("Ber")
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            model.searchReply?.items?.any { it.name == "Bern" } == true
        }
        ui.waitForIdle()
        ui.onAllNodesWithText("Bern", substring = true, useUnmergedTree = true)
            .onFirst()
            .assertReachableHorizontally(ui, "FR Search Bern result")
        saveExperienceScreenshot(ui, "ux_compact_fr_large_search")

        // Saved screen: places, starred favorite, and saved journey stay reachable without clipping.
        ui.runOnIdle {
            model.back()
            model.push(Panel.Saved)
        }
        ui.waitForIdle()

        val savedBack = ui.onNodeWithContentDescription(label("Back"))
        savedBack.assertReachableWithinRoot(ui, "FR Saved back button")
        val savedList = ui.onNode(hasScrollAction())
        savedList.performScrollToNode(hasText("Café Aare"))
        ui.onNodeWithText("Café Aare").assertReachableHorizontally(ui, "FR Saved favorite")
        val savedTripMatcher = hasText("Bern", substring = true) and hasText("Zürich HB", substring = true)
        savedList.performScrollToNode(savedTripMatcher)
        ui.onAllNodes(savedTripMatcher).onFirst().assertReachableHorizontally(ui, "FR Saved journey row")
        savedList.performScrollToNode(hasText("Olten", substring = true))
        ui.onAllNodesWithText("Olten", substring = true)
            .onFirst()
            .assertReachableHorizontally(ui, "FR Saved history row")
        saveExperienceScreenshot(ui, "ux_compact_fr_large_saved")

        savedBack.performClick()
        ui.runOnIdle { assertNull(model.panel) }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun rtlLayoutMirrorsChromeSettingsAndSearchWithoutClipping() {
        model.settings.chooseLanguage("ar")
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))

        var observedDirection: LayoutDirection? = null
        mountPhoneExperience(
            activity = host.get(),
            ui = ui,
            model = model,
            fontScale = 1.2f,
            onEnvironment = { dir -> observedDirection = dir },
        )
        awaitExperienceDictionary(ui, host.get(), "ar")
        assertEquals("SantiagoTheme must activate RTL for Arabic", LayoutDirection.Rtl, observedDirection)

        val root = rootViewport(ui)
        // 3-tab floating bar mirrors horizontally in RTL: Settings (end) on left, Satellite (start) on right.
        val barBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertReachableWithinRoot(ui, "RTL floating bar")
        val satelliteBounds =
            ui.onNodeWithContentDescription(label("Satellite")).assertReachableWithinRoot(ui, "RTL Satellite tab")
        val mapsBounds = ui.onNodeWithContentDescription(label("Maps")).assertReachableWithinRoot(ui, "RTL Maps tab")
        val settingsBounds =
            ui.onNodeWithContentDescription(label("Settings")).assertReachableWithinRoot(ui, "RTL Settings tab")
        assertTrue(
            "RTL bar tabs must mirror: Settings(${settingsBounds.center.x}) < Maps(${mapsBounds.center.x}) < Satellite(${satelliteBounds.center.x})",
            settingsBounds.center.x < mapsBounds.center.x && mapsBounds.center.x < satelliteBounds.center.x,
        )
        val searchPillBounds =
            ui.onNodeWithText(label("Search places")).assertReachableWithinRoot(ui, "RTL Search pill")
        assertRectsDoNotOverlap("RTL Search pill", searchPillBounds, "RTL floating bar", barBounds)
        saveExperienceScreenshot(ui, "ux_rtl_home")

        // Settings header Close (end-aligned) moves to the left half in RTL.
        ui.onNodeWithContentDescription(label("Settings")).performClick()
        ui.waitUntil(5_000) { model.panel == Panel.Settings }
        ui.waitForIdle()
        val closeBounds =
            ui.onNodeWithContentDescription(label("Close")).assertReachableWithinRoot(ui, "RTL Settings close button")
        assertTrue(
            "In RTL, end-aligned Settings close button ($closeBounds) must sit on the left half of $root",
            closeBounds.center.x < root.center.x,
        )
        saveExperienceScreenshot(ui, "ux_rtl_settings")

        // Search header Back (start-aligned) moves to the right half in RTL.
        ui.runOnIdle {
            model.back()
            model.search(start = false)
        }
        ui.waitForIdle()
        val searchBackBounds =
            ui.onNodeWithContentDescription(label("Back")).assertReachableWithinRoot(ui, "RTL Search back button")
        val searchInputBounds = ui.onNode(hasSetTextAction()).assertReachableWithinRoot(ui, "RTL Search input")
        assertTrue(
            "In RTL, start-aligned Search back button ($searchBackBounds) must sit on the right half of $root",
            searchBackBounds.center.x > root.center.x,
        )
        assertRectsDoNotOverlap("RTL Search back", searchBackBounds, "RTL Search input", searchInputBounds)
        saveExperienceScreenshot(ui, "ux_rtl_search")
    }

    @Test
    @Config(qualifiers = "w412dp-h892dp-mdpi")
    fun darkModeBoardAndTripFlowClearsFloatingBar() {
        model.settings.chooseTheme("dark")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)

        mountPhoneExperience(host.get(), ui, model)

        // Dispatch a realistic 48dp bottom system navigation bar inset (mdpi: 1dp = 1px).
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                .build()
        ViewCompat.dispatchApplyWindowInsets(host.get().window.decorView, insets)
        ui.waitForIdle()

        ui.runOnIdle { model.show(PhoneExperienceFixtures.boardStation) }
        awaitDeparture("Wabern")

        val barBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true)
                .assertReachableWithinRoot(ui, "Dark board floating bar")
        assertTrue(
            "Floating bar bottom (${barBounds.bottom}) must clear 48dp nav bar inset",
            barBounds.bottom <= 892f - 48f,
        )
        val directionsBounds =
            ui.onNodeWithText("Directions").assertReachableWithinRoot(ui, "Dark board Directions pill")
        val wabernNode = ui.onNode(boardDepartureRowMatcher("Wabern"))
        val wabernBounds = wabernNode.assertReachableWithinRoot(ui, "Dark board Wabern departure")
        val wabernFollowBounds =
            ui.onNode(boardFollowButtonMatcher("Wabern"))
                .assertReachableWithinRoot(ui, "Dark board Wabern follow button")
        assertTrue(
            "Board Wabern follow button ($wabernFollowBounds) must meet 48dp touch target",
            wabernFollowBounds.width >= 47.5f && wabernFollowBounds.height >= 47.5f,
        )
        assertRectsDoNotOverlap("Board Wabern row", wabernBounds, "Board Wabern follow button", wabernFollowBounds)
        assertClearsAbove("Board Directions pill", directionsBounds, "Floating bar", barBounds)
        assertClearsAbove("Board Wabern row", wabernBounds, "Floating bar", barBounds)
        assertClearsAbove("Board Wabern follow button", wabernFollowBounds, "Floating bar", barBounds)

        // Exercise step-free filter: Wankdorf Bahnhof (not accessible) hides while Wabern stays.
        ui.onNode(boardDepartureRowMatcher("Wankdorf Bahnhof")).assertExists()
        ui.onNode(hasScrollToNodeAction() and hasAnyDescendant(hasText("All")))
            .performScrollToNode(hasText("Step-free boarding"))
        val stepFreeFilter = ui.onNodeWithText("Step-free boarding")
        stepFreeFilter.assertReachableWithinRoot(ui, "Step-free filter")
        stepFreeFilter.performClick()
        ui.waitForIdle()
        ui.onAllNodes(hasContentDescription("Wankdorf Bahnhof", substring = true)).assertCountEquals(0)
        ui.onNode(boardDepartureRowMatcher("Wabern")).assertIsDisplayed()
        ui.onNode(boardFollowButtonMatcher("Wabern")).assertIsDisplayed()
        saveExperienceScreenshot(ui, "ux_dark_board")

        // Tap departure -> TripInfo sheet -> back returns to Board.
        ui.onNode(boardDepartureRowMatcher("Wabern")).performClick()
        ui.waitUntil(8_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            model.trip?.tripId == "ux-tram-A" && model.panel is Panel.TripInfo
        }
        ui.waitForIdle()
        val tripBarBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true)
                .assertReachableWithinRoot(ui, "Dark trip floating bar")
        val followVehicleBounds =
            ui.onNodeWithText("Follow vehicle").assertReachableWithinRoot(ui, "Dark trip Follow vehicle action")
        assertClearsAbove("Trip Follow vehicle", followVehicleBounds, "Floating bar", tripBarBounds)
        saveExperienceScreenshot(ui, "ux_dark_trip")

        ui.runOnIdle {
            assertTrue(model.back())
            assertTrue(model.panel is Panel.Board)
        }
    }

    @Test
    @Config(qualifiers = "w840dp-h640dp-land-mdpi")
    fun wideWidthSideSheetResultsDetailsAndCenteredSettings() {
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))

        mountPhoneExperience(host.get(), ui, model)

        ui.runOnIdle {
            model.origin = PhoneExperienceFixtures.bern
            model.choose(PhoneExperienceFixtures.zurich)
        }
        awaitPlan()

        val root = rootViewport(ui)
        val sheetBounds =
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true)
                .assertReachableWithinRoot(ui, "Wide results side sheet")
        val barBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertReachableWithinRoot(ui, "Wide floating bar")
        val locateBounds =
            ui.onNodeWithContentDescription("Show my location").assertReachableWithinRoot(ui, "Wide locate button")

        assertTrue(
            "Side sheet width (${sheetBounds.width}) should stay constrained (<= 430dp)",
            sheetBounds.width <= 430f,
        )
        assertTrue("Side sheet must leave open map space on the right", sheetBounds.right < root.width * 0.6f)
        assertRectsDoNotOverlap("Wide side sheet", sheetBounds, "Wide floating bar", barBounds)
        assertRectsDoNotOverlap("Wide side sheet", sheetBounds, "Wide locate button", locateBounds)
        saveExperienceScreenshot(ui, "ux_wide_results")

        val firstCard = ui.onNode(journeyCardMatcher("IC 1"))
        val firstCardBounds = firstCard.assertReachableWithinRoot(ui, "Wide IC 1 journey card")
        assertTrue(
            "Wide IC 1 card must stay inside the start side sheet",
            firstCardBounds.right <= sheetBounds.right + 2f,
        )
        firstCard.performClick()
        ui.waitUntil(5_000) { model.panel == Panel.Details }
        ui.waitForIdle()
        val startBounds = ui.onNodeWithText("Start").assertReachableWithinRoot(ui, "Wide details Start")
        assertTrue("Details Start must stay inside the start side sheet", startBounds.right <= sheetBounds.right + 2f)
        saveExperienceScreenshot(ui, "ux_wide_details")

        // Settings uses centered max-width column on wide displays.
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()
        val settingsListBounds = ui.onNodeWithTag("settings-list").assertReachableWithinRoot(ui, "Wide settings list")
        assertTrue(
            "Settings list width (${settingsListBounds.width}) should remain centered/constrained on 840dp",
            settingsListBounds.width <= 660f,
        )
        assertTrue(
            "Settings list (${settingsListBounds.center.x}) should be centered in viewport (${root.center.x})",
            abs(settingsListBounds.center.x - root.center.x) <= 4f,
        )
        saveExperienceScreenshot(ui, "ux_wide_settings")
    }

    @Test
    @Config(qualifiers = "w412dp-h892dp-mdpi")
    fun alternativeBarKeepsBoardAndMapControlsReachable() {
        model.settings.chooseTheme("dark")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        mountPhoneExperience(activity = host.get(), ui = ui, model = model)

        ui.runOnIdle { model.show(PhoneExperienceFixtures.boardStation) }
        awaitDeparture("Wabern")
        assertBoardReachable("dark")
        saveExperienceScreenshot(ui, "ux_dark_board")

        ui.runOnIdle {
            model.home()
            model.settings.chooseTheme("light")
        }
        ui.waitForIdle()
        val searchBounds = ui.onNodeWithText("Search places").assertReachableWithinRoot(ui, "search pill")
        val locateBounds =
            ui.onNodeWithContentDescription("Show my location").assertReachableWithinRoot(ui, "locate button")
        val barBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertReachableWithinRoot(ui, "bottom bar")
        for (tab in listOf("Satellite", "Maps", "Settings")) {
            ui.onNodeWithContentDescription(tab).assertReachableWithinRoot(ui, tab)
        }
        assertRectsDoNotOverlap("search", searchBounds, "locate", locateBounds)
        assertRectsDoNotOverlap("search", searchBounds, "bar", barBounds)
        saveExperienceScreenshot(ui, "ux_light_chrome")
    }

    @Test
    fun keyboardSearchUsesTheResultForTheTextJustEntered() {
        mountPhoneExperience(host.get(), ui, model)
        ui.runOnIdle { model.search(start = true) }
        val input = ui.onNode(hasSetTextAction())
        input.performTextInput("Zurich")
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            !model.searchWaiting && model.searchReply?.items?.firstOrNull()?.id == PhoneExperienceFixtures.zurich.id
        }
        input.performImeAction()
        ui.runOnIdle { assertEquals(PhoneExperienceFixtures.zurich.id, model.origin?.id) }
    }

    private fun assertBoardReachable(tag: String) {
        val barBounds =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertReachableWithinRoot(ui, "$tag bar")
        val dirBounds = ui.onNodeWithText("Directions").assertReachableWithinRoot(ui, "$tag Directions")
        val rowBounds = ui.onNode(boardDepartureRowMatcher("Wabern")).assertReachableWithinRoot(ui, "$tag Wabern row")
        val followBounds =
            ui.onNode(boardFollowButtonMatcher("Wabern")).assertReachableWithinRoot(ui, "$tag Wabern follow")
        assertTrue(
            "$tag Wabern follow button ($followBounds) must meet 48dp touch target",
            followBounds.width >= 47.5f && followBounds.height >= 47.5f,
        )
        assertRectsDoNotOverlap("$tag Wabern row", rowBounds, "$tag Wabern follow", followBounds)
        assertClearsAbove("$tag Directions", dirBounds, "$tag bar", barBounds)
        assertClearsAbove("$tag Wabern row", rowBounds, "$tag bar", barBounds)
        assertClearsAbove("$tag Wabern follow", followBounds, "$tag bar", barBounds)
        ui.onNodeWithContentDescription("Maps").assertReachableWithinRoot(ui, "$tag Maps tab")
        ui.onNodeWithContentDescription("Settings").assertReachableWithinRoot(ui, "$tag Settings tab")
    }
}
