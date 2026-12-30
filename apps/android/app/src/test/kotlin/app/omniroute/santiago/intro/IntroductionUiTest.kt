package app.omniroute.santiago.intro

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.unit.Density
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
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
class IntroductionUiTest {
    @get:org.junit.Rule val applicationRules = app.omniroute.santiago.kante.SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.push(Panel.Intro)
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount(darkOverride: Boolean? = null, reducedMotion: Boolean = false, fontScale: Float = 1f) {
        host.get().setContent {
            val dark = darkOverride ?: (model.settings.theme == "dark")
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalDemoWithoutMap provides true,
                LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
            ) {
                SantiagoTheme(model.settings.language, dark) {
                    if (reducedMotion) {
                        CompositionLocalProvider(LocalReducedMotion provides true) {
                            Santiago(model, dark)
                        }
                    } else {
                        Santiago(model, dark)
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    @Test
    fun welcomeLanguageChooserSpeedCheckmarksAndImpliedAccessSwitchesPersistToSettings() {
        mount()

        // Welcome screen hero copy, primary/quiet actions, and Language chooser pill
        ui.onNodeWithText("Want to see what the app can do for you?").assertIsDisplayed()
        ui.onNodeWithText("Language · English").assertIsDisplayed().performClick()
        ui.runOnIdle { assertEquals(Panel.Language, model.panel) }
        ui.runOnIdle { model.back() }
        ui.runOnIdle { assertEquals(Panel.Intro, model.panel) }

        // Forward to Question 1 (Speed)
        ui.onNodeWithText("Skip demo").performClick()
        ui.onNodeWithText("How fast do you walk?").assertIsDisplayed()
        val radioRole = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.RadioButton)
        ui.onNode(radioRole and hasText("Normal")).assertIsSelected()

        ui.onNode(radioRole and hasText("Brisk")).performScrollTo().performClick()
        ui.runOnIdle { assertEquals(5.5, model.settings.prefs.walkKmh, 0.001) }
        ui.onNode(radioRole and hasText("Brisk")).assertIsSelected()

        val autoRow =
            ui.onNode(
                SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Switch) and hasText("Adjust to how I walk"),
            )
        autoRow.performScrollTo().assertIsOff().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.autoSpeed) }
        autoRow.assertIsOn()

        // Back returns to Welcome, and forward preserves chosen settings
        ui.onNodeWithText("Back").performClick()
        ui.onNodeWithText("Want to see what the app can do for you?").assertIsDisplayed()
        ui.onNodeWithText("Skip demo").performClick()
        ui.onNode(radioRole and hasText("Brisk")).assertIsSelected()

        // Forward to Question 2 (Access needs)
        ui.onNodeWithText("Next").performClick()
        ui.onNodeWithText("Is there anything the app should plan around?").assertIsDisplayed()
        val switchRole = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Switch)
        val wheelchair = ui.onNode(switchRole and hasText("I use a wheelchair"))
        val stepFree = ui.onNode(switchRole and hasText("I can’t take stairs or escalators"))
        val fewerStairs = ui.onNode(switchRole and hasText("Stairs are hard for me"))
        val noEscalators = ui.onNode(switchRole and hasText("I avoid escalators"))
        val lowVision = ui.onNode(switchRole and hasText("I’m blind or have low vision"))

        wheelchair.performScrollTo().assertIsOff().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.wheelchair) }
        wheelchair.assertIsOn().assertIsEnabled()
        // Milder needs show as included and disabled while lowVision remains independent
        stepFree.performScrollTo().assertIsOn().assertIsNotEnabled()
        fewerStairs.performScrollTo().assertIsOn().assertIsNotEnabled()
        noEscalators.performScrollTo().assertIsOn().assertIsNotEnabled()
        lowVision.performScrollTo().assertIsOff().assertIsEnabled()

        ui.onNodeWithText("Open the map").performClick()
        ui.runOnIdle {
            assertNull(model.panel)
            assertTrue(model.settings.onboarded)
            assertTrue(model.settings.prefs.wheelchair)
            assertEquals(5.5, model.settings.prefs.walkKmh, 0.001)
        }
    }

    @Test
    fun demoSupportsDarkReducedMotionViaSantiagoStyleAndInteractiveScrubbing() {
        mount(darkOverride = true, reducedMotion = true)
        ui.onNodeWithText("Yes, show me").performClick()

        // Cover appears first; pressing Next in reduced motion dismisses cover or steps through stills
        val session = introSession(model)
        if (!session.demoShown) {
            ui.onNodeWithText("Next").performClick()
        }
        ui.runOnIdle {
            assertTrue(session.demoShown)
            assertEquals(1, session.still)
        }

        // Scrubbing directly to the middle of the bar selects Act 2 (Tram 9)
        ui.onNodeWithTag("demo-scrub").performSemanticsAction(SemanticsActions.SetProgress) {
            it(0.5f)
        }
        ui.runOnIdle {
            assertEquals(2, session.still)
            assertFalse(session.demoArrived)
        }
        val tabRole = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        ui.onNode(tabRole and hasText("Tram 9"))
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, true))

        // Tapping Act 3 reaches arrival, and Next leads on to Question 1
        ui.onNode(tabRole and hasText("Walk to the station")).performClick()
        ui.runOnIdle {
            assertEquals(3, session.still)
            assertTrue(session.demoArrived)
        }
        ui.onNodeWithText("Next").performClick()
        ui.onNodeWithText("How fast do you walk?").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w800dp-h380dp-mdpi")
    fun sidewaysPhonePlacesQuietActionLeftAndPrimaryActionRight() {
        mount()
        val quietBounds = ui.onNodeWithText("Skip demo").assertIsDisplayed().getUnclippedBoundsInRoot()
        val primaryBounds = ui.onNodeWithText("Yes, show me").assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue("Expected Skip demo left of Yes, show me in landscape", quietBounds.left < primaryBounds.left)
    }

    @Test
    @Config(qualifiers = "w800dp-h1280dp-mdpi")
    fun tabletCentersConstrainedContentAndStacksActions() {
        mount(fontScale = 1.75f)
        val primaryBounds = ui.onNodeWithText("Yes, show me").assertIsDisplayed().getUnclippedBoundsInRoot()
        val quietBounds = ui.onNodeWithText("Skip demo").assertIsDisplayed().getUnclippedBoundsInRoot()
        assertTrue("Expected stacked buttons on tablet", primaryBounds.top < quietBounds.top)
        ui.onNodeWithText("Skip demo").performClick()
        ui.onNodeWithText("How fast do you walk?").assertIsDisplayed()
        ui.onNodeWithText("4.7 km/h").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Next").performClick()
        ui.onNodeWithText("Is there anything the app should plan around?").assertIsDisplayed()
        ui.onNodeWithText("Open the map").assertIsDisplayed()
    }
}
