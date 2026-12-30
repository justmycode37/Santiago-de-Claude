package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollToNode
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.fares.FARES_PREFERENCES_NAME
import app.omniroute.santiago.fares.FareHistoryStore
import app.omniroute.santiago.i18n.AppLocalization
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

private const val HALF_FARE = "Half Fare Travelcard"

/**
 * The stored Half Fare card is read off the main thread, so it arrives while Settings is already sliding in. It may
 * redraw its own group then, never the whole page.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SettingsFareScopeTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var fares: FareHistoryStore
    private var visit by mutableIntStateOf(0)
    private var pageRuns = 0

    /** `SettingsScreen` puts its own size on this once each time its body runs, and at no other time. */
    private inner class CountingModifier : Modifier by Modifier {
        override infix fun then(other: Modifier): Modifier {
            pageRuns++
            return other
        }
    }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        for (name in listOf("santiago.shared", PrefsValues.FILE, "santiago.i18n", FARES_PREFERENCES_NAME)) {
            activity.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
        }
        AppLocalization.setLanguage(activity, "en")
        fares = FareHistoryStore.from(activity)
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()

        val counted = CountingModifier()
        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    // Every visit is a new page, as after closing Settings.
                    key(visit) { SettingsScreen(model, counted) }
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

    private fun isOn(): Boolean =
        ui.onNodeWithText(HALF_FARE).fetchSemanticsNode().config.getOrNull(SemanticsProperties.ToggleableState) ==
            ToggleableState.On

    /** Opens the page anew with [stored] on disk and returns how often its body ran until the row shows it. */
    private fun openWith(stored: Boolean): Int {
        ui.runOnIdle {
            assertTrue(fares.setHalfFare(stored))
            pageRuns = 0
            visit++
        }
        ui.waitForIdle()
        ui.waitUntil(5_000) { isOn() == stored }
        ui.waitForIdle()
        return pageRuns
    }

    @Test
    fun storedCardArrivingLateDoesNotRunTheWholePageAgain() {
        val without = openWith(stored = false)
        assertTrue("The page must have been composed", without >= 1)
        val with = openWith(stored = true)
        ui.onNodeWithText(HALF_FARE).assertIsDisplayed().assertIsOn()
        assertEquals("Runs of the page body with a stored card", without, with)
    }

    /** The value stays with the page, not with its row, so a row that scrolls back never starts from off again. */
    @Test
    fun storedCardSurvivesScrollingTheRowAway() {
        openWith(stored = true)
        val list = ui.onNodeWithTag("settings-list")

        list.performScrollToNode(hasText("Reset all settings"))
        ui.onNodeWithText(HALF_FARE).assertDoesNotExist()
        list.performScrollToNode(hasText(HALF_FARE))
        ui.onNodeWithText(HALF_FARE).assertIsOn()
    }
}
