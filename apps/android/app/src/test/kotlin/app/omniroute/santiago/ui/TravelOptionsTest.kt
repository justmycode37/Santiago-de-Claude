package app.omniroute.santiago.ui

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.Preferences
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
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
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class TravelOptionsTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val zurich: Place =
        Place.newBuilder()
            .setName("Zürich HB")
            .setId("st:Parentch:1:sloid:3000")
            .setPos(coord(47.3779, 8.5402))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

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
        if (::host.isInitialized) AppLocalization.setLanguage(host.get(), "en")
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mountOptions(fontScale: Float = 1f) {
        host.get().setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides true,
                LocalDensity provides
                    Density(density = host.get().resources.displayMetrics.density, fontScale = fontScale),
            ) {
                SantiagoTheme(model.settings.language, dark) {
                    Santiago(model, dark)
                }
            }
        }
        ui.waitForIdle()
    }

    @Test
    fun terminologyControlsAndTalkBackSemanticsAlignWithSettings() {
        mountOptions()
        ui.runOnIdle { model.push(Panel.Options) }
        ui.waitForIdle()

        // Section headings expose Heading semantics for TalkBack navigation.
        assertTrue(SemanticsProperties.Heading in ui.onNodeWithText("Transport").fetchSemanticsNode().config)
        assertTrue(
            SemanticsProperties.Heading in
                ui.onNodeWithText("Walking and changes").performScrollTo().fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.Heading in
                ui.onNodeWithText("Accessibility").performScrollTo().fetchSemanticsNode().config,
        )

        // Terminology & formatting align with Settings: "Extra change time" and "0 min" (not "+0 min").
        ui.onNodeWithText("Extra change time").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("0 min").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Extra time to change").assertDoesNotExist()
        ui.onNodeWithText("+0 min").assertDoesNotExist()

        // Stepper buttons expose live valueLabel stateDescription for TalkBack.
        val incChange = ui.onNodeWithContentDescription("More extra change time").performScrollTo()
        assertEquals("0 min", incChange.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        incChange.performClick()
        ui.onNodeWithText("1 min").performScrollTo().assertIsDisplayed()
        assertEquals("1 min", incChange.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        // Wheelchair row uses WebSettingsToggle switch semantics.
        val wheelchair = ui.onNodeWithTag("travel-options-wheelchair").performScrollTo()
        wheelchair.assert(isToggleable()).assertIsOff()
        assertEquals(Role.Switch, wheelchair.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Role))

        // Last remaining transport mode switch disables instead of allowing an empty set.
        for (mode in listOf("tram", "bus", "ship", "cableway")) {
            ui.onNodeWithTag("travel-options-mode-$mode").performScrollTo().performClick()
        }
        ui.onNodeWithTag("travel-options-mode-train").performScrollTo().assertIsOn().assertIsNotEnabled()

        // Apply button meets 44dp minimum target height.
        val applyBounds = ui.onNodeWithTag("travel-options-apply").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val minPx = 44f * host.get().resources.displayMetrics.density - 0.5f
        assertTrue("Apply button height ${applyBounds.height} < $minPx", applyBounds.height >= minPx)
    }

    @Test
    fun tripPrioritiesResetOnCloseUnlessSaved() {
        val prior = model.settings.prefs
        val next = prior.copy(lessWalking = true, avoidHills = true)
        model.applyTravelPreferences(next, save = false)
        assertEquals(prior, model.settings.prefs)
        assertTrue(model.routePreferences.lessWalking && model.routePreferences.avoidHills)
        model.resetRoute()
        assertEquals(prior, model.routePreferences)
        model.applyTravelPreferences(next, save = true)
        model.resetRoute()
        assertTrue(model.routePreferences.lessWalking && model.routePreferences.avoidHills)
    }

    @Test
    fun wheelchairModePreservesPriorStairPreferencesAndExplainsSupersededOptions() {
        model.settings.update(
            Preferences(
                stepFree = true,
                fewerStairs = true,
                noEscalators = true,
                extraChangeMin = 3,
                maxWalkMin = 30,
                lessOutside = true,
                flatterChanges = false,
            ),
        )
        mountOptions()
        ui.runOnIdle { model.push(Panel.Options) }
        ui.waitForIdle()

        // Step-free is on; hidden stair preferences trigger the superseded explanation and disclaimer.
        ui.onNodeWithTag("travel-options-step-free").performScrollTo().assertIsOn()
        ui.onNodeWithTag("travel-options-fewer-stairs").assertDoesNotExist()
        ui.onNodeWithTag("travel-options-no-escalators").assertDoesNotExist()
        ui.onNodeWithTag("travel-options-superseded-note").performScrollTo().assertIsDisplayed()
        ui.onNodeWithTag("travel-options-step-free-disclaimer").performScrollTo().assertIsDisplayed()

        // Enable Wheelchair and save: all prior preferences stay intact instead of being cleared.
        ui.onNodeWithTag("travel-options-wheelchair").performScrollTo().performClick()
        ui.onNodeWithTag("travel-options-step-free").assertDoesNotExist()
        ui.onNodeWithTag("travel-options-superseded-note").performScrollTo().assertIsDisplayed()
        ui.onNodeWithTag("travel-options-step-free-disclaimer").performScrollTo().assertIsDisplayed()

        ui.onNodeWithTag("travel-options-apply").performClick()
        ui.waitForIdle()

        val savedWithWheelchair = model.settings.prefs
        assertTrue(savedWithWheelchair.wheelchair)
        assertTrue(savedWithWheelchair.stepFree)
        assertTrue(savedWithWheelchair.fewerStairs)
        assertTrue(savedWithWheelchair.noEscalators)
        assertEquals(3, savedWithWheelchair.extraChangeMin)
        assertEquals(30, savedWithWheelchair.maxWalkMin)
        assertTrue(savedWithWheelchair.lessOutside)
        assertFalse(savedWithWheelchair.flatterChanges)

        // Reopen, turn Wheelchair off: Step-free returns still enabled; turning Step-free off restores both stair
        // switches.
        ui.runOnIdle { model.push(Panel.Options) }
        ui.waitForIdle()
        ui.onNodeWithTag("travel-options-wheelchair").performScrollTo().performClick()
        ui.onNodeWithTag("travel-options-step-free").performScrollTo().assertIsOn().performClick()
        ui.onNodeWithTag("travel-options-fewer-stairs").performScrollTo().assertIsOn()
        ui.onNodeWithTag("travel-options-no-escalators").performScrollTo().assertIsOn()
        ui.onNodeWithTag("travel-options-superseded-note").assertDoesNotExist()
        ui.onNodeWithTag("travel-options-step-free-disclaimer").assertDoesNotExist()

        ui.onNodeWithTag("travel-options-apply").performClick()
        ui.waitForIdle()

        val savedAfterTurningOff = model.settings.prefs
        assertFalse(savedAfterTurningOff.wheelchair)
        assertFalse(savedAfterTurningOff.stepFree)
        assertTrue(savedAfterTurningOff.fewerStairs)
        assertTrue(savedAfterTurningOff.noEscalators)
    }

    @Test
    fun togglingWheelchairOnAndOffRestoresOriginalDraftAndActionLabel() {
        model.destination = zurich
        model.settings.update(
            Preferences(
                fewerStairs = true,
                noEscalators = true,
                flatterChanges = false,
            ),
        )
        mountOptions()
        ui.runOnIdle { model.push(Panel.Options) }
        ui.waitForIdle()

        ui.onNodeWithTag("travel-options-apply").assertTextContains("Done")

        // Turning Wheelchair on marks draft changed -> "Show journey".
        ui.onNodeWithTag("travel-options-wheelchair").performScrollTo().performClick()
        ui.onNodeWithTag("travel-options-apply").assertTextContains("Show journey")

        // Turning Wheelchair back off restores exact original draft -> back to "Done".
        ui.onNodeWithTag("travel-options-wheelchair").performScrollTo().performClick()
        ui.onNodeWithTag("travel-options-fewer-stairs").performScrollTo().assertIsOn()
        ui.onNodeWithTag("travel-options-no-escalators").performScrollTo().assertIsOn()
        ui.onNodeWithTag("travel-options-flatter-changes").performScrollTo().assertIsOff()
        ui.onNodeWithTag("travel-options-apply").assertTextContains("Done")
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compact360dpGermanAtLargeFontKeepsControlsReadableAndUnclipped() {
        model.settings.chooseLanguage("de")
        mountOptions(fontScale = 1.34f)
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            val state = engine.state.value
            state.language == "de" && !state.loading
        }
        ui.runOnIdle { model.push(Panel.Options) }
        ui.waitForIdle()

        val extraChangeLabel = engine.translate("Extra change time")
        val wheelchairLabel = engine.translate("Wheelchair")
        assertEquals("Rollstuhl", wheelchairLabel)

        for (text in listOf(extraChangeLabel, "0 min", wheelchairLabel)) {
            val node = ui.onNodeWithText(text, useUnmergedTree = true).performScrollTo().assertIsDisplayed()
            val results = mutableListOf<TextLayoutResult>()
            node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
            val layout = results.single()
            assertFalse("$text overflowed height", layout.didOverflowHeight)
            repeat(layout.lineCount) { line ->
                assertFalse("$text ellipsized on line $line", layout.isLineEllipsized(line))
            }
        }
        ui.onNodeWithTag("travel-options-apply").assertIsDisplayed().assertIsEnabled()
    }
}
