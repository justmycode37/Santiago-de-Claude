package app.omniroute.santiago.fares

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.ui.DarkSantiagoColors
import app.omniroute.santiago.ui.LightSantiagoColors
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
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
class FaresUiTest {
    @get:Rule val rules = FakeRules()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    // 2026-12-16 14:04 -> 15:00 Europe/Zurich
    private val dep = 1_797_426_240
    private val arr = 1_797_429_600

    private fun sampleJourney(fromStationId: String = "custom:bern"): Journey =
        Journey.newBuilder()
            .setId("ic8-ui")
            .setDep(dep)
            .setArr(arr)
            .addLegs(
                Leg.newBuilder()
                    .setRide(
                        RideLeg.newBuilder()
                            .setTripId("ic8-ui")
                            .setLine(Line.newBuilder().setCategory("IC").setName("IC8").setMode(Mode.MODE_RAIL))
                            .setFrom(
                                StopCall.newBuilder()
                                    .setAimedDep(dep)
                                    .setQuay(Quay.newBuilder().setStationId(fromStationId).setStationName("Bern")),
                            )
                            .setTo(
                                StopCall.newBuilder()
                                    .setAimedArr(arr)
                                    .setQuay(
                                        Quay.newBuilder().setStationId("custom:zurich").setStationName("Zürich HB"),
                                    ),
                            ),
                    ),
            )
            .build()

    private fun stateDesc(expected: String): SemanticsMatcher =
        SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, expected)

    private fun show(
        dark: Boolean = false,
        reducedMotion: Boolean = true,
        fontScale: Float = 1f,
        layoutDirection: LayoutDirection = LayoutDirection.Ltr,
        content: @Composable () -> Unit,
    ) {
        host.get().setContent {
            SantiagoTheme("en", dark) {
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalReducedMotion provides reducedMotion,
                    LocalDensity provides Density(LocalDensity.current.density, fontScale = fontScale),
                    LocalLayoutDirection provides layoutDirection,
                ) {
                    content()
                }
            }
        }
        ui.waitForIdle()
    }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences(FARES_PREFERENCES_NAME, 0).edit().clear().commit()
        FareHistoryRevision.bump()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    // ---- presentation & responsive helper tests ----

    @Test
    fun responsiveLayoutHelpersHandleNarrowLargeFontRtlAndPaletteTokens() {
        assertFalse(shouldStackFareFields(screenWidthDp = 412, fontScale = 1.0f))
        assertFalse(shouldStackFareFields(screenWidthDp = 360, fontScale = 1.0f))
        assertTrue(shouldStackFareFields(screenWidthDp = 359, fontScale = 1.0f))
        assertTrue(shouldStackFareFields(screenWidthDp = 412, fontScale = 1.35f))
        assertTrue(shouldStackFareFields(screenWidthDp = 412, fontScale = 1.6f))

        assertEquals("→", routeDirectionArrow(isRtl = false))
        assertEquals("←", routeDirectionArrow(isRtl = true))

        assertEquals(FareStatusTone.ERROR, fareStatusTone("Could not save fares."))
        assertEquals(FareStatusTone.ERROR, fareStatusTone("Enter a price in CHF, such as 12.40."))
        assertEquals(FareStatusTone.POSITIVE, fareStatusTone("Trip saved to your trip history"))
        assertEquals(FareStatusTone.POSITIVE, fareStatusTone("Travel profile saved."))
        assertEquals(FareStatusTone.NEUTRAL, fareStatusTone("Checking the fare…"))
        assertEquals(FareStatusTone.NEUTRAL, fareStatusTone("Trip already saved"))

        val lightSurface = fareHighlightSurfaceColor(LightSantiagoColors)
        assertNotEquals(LightSantiagoColors.settingsCard, lightSurface)
        assertNotEquals(LightSantiagoColors.accentInk, lightSurface)
        assertTrue(fareHighlightBorderColor(LightSantiagoColors).alpha in 0.15f..0.3f)

        val darkSurface = fareHighlightSurfaceColor(DarkSantiagoColors)
        assertNotEquals(DarkSantiagoColors.settingsCard, darkSurface)
        assertNotEquals(DarkSantiagoColors.accentInk, darkSurface)
        assertTrue(fareHighlightBorderColor(DarkSantiagoColors).alpha in 0.25f..0.4f)
    }

    // ---- FaresScreen UI tests ----

    @Test
    fun faresScreenDisplaysHeroOfferAnimatedDisclosuresAndStickyStatusBar() {
        val store = FareHistoryStore.from(host.get())
        val now = System.currentTimeMillis()
        store.saveProfile(PricingProfile(age = 30, months = 1, covered = true, hasHalfFare = false))
        for (daysAgo in 1..10) {
            val dayMs = now - daysAgo * 86_400_000L
            store.addManualTrip(
                from = "Bern",
                to = "Zürich HB",
                date = swissDateKey(dayMs),
                fare = 56.0,
                halfFare = 28.0,
                nowEpochMillis = now,
            )
        }

        fun way(kind: String, cost: Int) = JSONObject().put("kind", kind).put("cost", cost).put("url", "https://sbb.ch")
        rules.answers["advise"] =
            JSONObject()
                .put(
                    "ranked",
                    JSONArray()
                        .put(way("one-month-ga", 465).put("price", 465))
                        .put(
                            way("buy-half-fare", 475)
                                .put("card", 195)
                                .put("counts", JSONArray())
                                .put("estimated", false),
                        ),
                )
                .put("tripCount", 10)
                .put("dayCount", 10)
                .put("missingCount", 0)
                .put("monthlySpend", 560)
                .put("savings", 95.5)

        show {
            FaresScreen(
                journey = null,
                from = null,
                to = null,
                enabled = true,
                onEnable = {},
                onBack = {},
                modifier = Modifier.fillMaxSize(),
            )
        }

        ui.onNodeWithText("Fare suggestions").assertIsDisplayed()
        ui.onNodeWithText("1-month GA Travelcard").assertIsDisplayed()
        ui.onNodeWithText(
                "Estimated savings of CHF 95.50 over 1 month compared with buying the same route tickets.",
            )
            .assertIsDisplayed()

        val list = ui.onNodeWithTag("fares-list")
        list.performScrollToNode(hasText("Compare other options"))
        ui.onNodeWithText("Compare other options").assert(stateDesc("Collapsed")).performClick()
        ui.onNodeWithText("Compare other options").assert(stateDesc("Expanded"))
        ui.onNodeWithText("Half Fare Travelcard + tickets").assertIsDisplayed()

        list.performScrollToNode(hasText("Travel profile"))
        ui.onNodeWithText("Travel profile").assert(stateDesc("Collapsed")).performClick()
        ui.onNodeWithText("Travel profile").assert(stateDesc("Expanded"))
        list.performScrollToNode(hasText("Save profile"))
        ui.onNodeWithText("Save profile").performClick()

        // Sticky bottom status bar appears without scrolling back to top and can be dismissed
        ui.onNodeWithText("Travel profile saved.").assertIsDisplayed()
        ui.onNodeWithContentDescription("Close").performClick()
        ui.onNodeWithText("Travel profile saved.").assertDoesNotExist()
    }

    @Test
    fun faresScreenCurrentJourneyCardAndSeniorEligibilityChipsWork() {
        show {
            FaresScreen(
                journey = sampleJourney(),
                from = null,
                to = null,
                enabled = true,
                onEnable = {},
                onBack = {},
                modifier = Modifier.fillMaxSize(),
            )
        }

        ui.onNodeWithText("Bern → Zürich HB").assertIsDisplayed()
        ui.onNodeWithText("Confirm trip").assertIsDisplayed()

        val list = ui.onNodeWithTag("fares-list")
        list.performScrollToNode(hasText("Travel profile"))
        ui.onNodeWithText("Travel profile").performClick()
        list.performScrollToNode(hasText("Age (16+)"))
        ui.onNode(hasText("Age (16+)") and hasSetTextAction()).performTextInput("64")

        list.performScrollToNode(hasText("Eligible for the GA Senior rate?"))
        ui.onNodeWithText("Eligible for the GA Senior rate?").assertIsDisplayed()
        list.performScrollToNode(hasText("Yes"))
        ui.onNodeWithText("Select eligibility").assertIsSelected()
        ui.onNodeWithText("Yes").assertIsNotSelected().performClick()
        ui.onNodeWithText("Yes").assertIsSelected()
        ui.onNodeWithText("Select eligibility").assertIsNotSelected()
    }

    @Test
    @Config(sdk = [35], qualifiers = "w640dp-h360dp-land-mdpi")
    fun faresScreenAdaptsToLandscapeLargeFontAndRtl() {
        show(dark = true, fontScale = 1.6f, layoutDirection = LayoutDirection.Rtl) {
            FaresScreen(
                journey = sampleJourney(),
                from = null,
                to = null,
                enabled = true,
                onEnable = {},
                onBack = {},
                modifier = Modifier.fillMaxSize(),
            )
        }

        ui.onNodeWithText("Fare suggestions").assertIsDisplayed()
        ui.onNodeWithTag("fares-list").performScrollToNode(hasText("Bern ← Zürich HB"))
        ui.onNodeWithText("Bern ← Zürich HB").assertIsDisplayed()
    }

    // ---- JourneyFare UI tests ----

    @Test
    fun journeyFareDisclosureExpandsConfirmsAndCallsSuggestions() {
        val store = FareHistoryStore.from(host.get())
        val now = System.currentTimeMillis()
        store.setHalfFare(true)
        store.addManualTrip(
            from = "Bern",
            to = "Zürich HB",
            date = swissDateKey(now - 86_400_000L),
            fare = 56.0,
            halfFare = 28.0,
            nowEpochMillis = now,
        )

        rules.answers["shown"] =
            JSONObject().put("as", "saved").put("rate", "half-fare").put("amount", 28).put("date", "2026-12-15")

        var suggestionsTapped = 0
        val journey = sampleJourney(fromStationId = "custom:bern")
        show(reducedMotion = true) {
            Column {
                JourneyFare(
                    journey = journey,
                    from = null,
                    to = null,
                    historyEnabled = true,
                    publicPlan = false,
                    current = true,
                    held = false,
                    onSuggestions = { suggestionsTapped++ },
                )
            }
        }

        val toggle = ui.onNode(stateDesc("Collapsed"))
        toggle.assertIsDisplayed()
        ui.onNodeWithText("CHF 28", useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithText("Half Fare · Saved price", useUnmergedTree = true).assertIsDisplayed()

        toggle.performClick()
        ui.onNode(stateDesc("Expanded")).assertIsDisplayed()
        ui.onNodeWithText("Half Fare (CHF)").assertIsDisplayed()
        ui.onNodeWithText("Fare suggestions").performClick()
        assertEquals(1, suggestionsTapped)

        ui.onNodeWithText("Confirm trip").performClick()
        ui.onNodeWithText("Trip saved to your trip history").assertIsDisplayed()
        val extracted = extractJourneyTrip(journey)!!
        assertNotNull(store.findConfirmed(extracted.id))
    }

    @Test
    fun halfFareSettingTogglesAndPersistsProfileRate() {
        val store = FareHistoryStore.from(host.get())
        show {
            HalfFareSetting()
        }

        ui.onNodeWithText("Half Fare Travelcard").assertIsDisplayed().assertIsOff().performClick()
        ui.onNodeWithText("Half Fare Travelcard").assertIsOn()
        assertEquals(true, store.profile().hasHalfFare)
    }
}
