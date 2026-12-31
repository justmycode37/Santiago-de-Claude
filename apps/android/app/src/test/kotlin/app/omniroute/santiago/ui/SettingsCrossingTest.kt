package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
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
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** What stands on the map while Settings or the appearance editor is on its way over it, with normal motion. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsCrossingTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        for (name in listOf("santiago.shared", PrefsValues.FILE, "santiago.i18n")) {
            activity.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
        }
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount() {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides false) { Santiago(model, dark = false) }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun settle() {
        ui.mainClock.advanceTimeBy(900L)
        repeat(3) { frame() }
    }

    private fun back() = host.get().onBackPressedDispatcher.onBackPressed()

    private fun plates() = ui.onAllNodesWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true)

    private fun pageLeft(): Float? =
        ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true)
            .fetchSemanticsNodes()
            .singleOrNull()
            ?.positionInRoot
            ?.x

    /** Follows the page for a while and returns how often it was seen part of the way in. */
    private fun followPage(check: () -> Unit): Int =
        (0 until 30).count {
            frame()
            val left = pageLeft()
            (left != null && left in 2f..410f).also { if (it) check() }
        }

    @Test
    fun plannerStaysUnderSettingsUntilItIsCoveredAndIsThereForTheWholeWayBack() {
        mount()
        plates().assertCountEquals(1)
        val settings = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center
        ui.onRoot().performTouchInput {
            down(settings)
            up()
        }
        val opening = followPage {
            assertEquals(Panel.Settings, model.panel)
            plates().assertCountEquals(1)
            // In sight, but only Settings can be read or used.
            ui.onAllNodesWithText("Search places").assertCountEquals(0)
        }
        assertTrue("Settings must have been seen on its way in", opening > 3)
        settle()
        plates().assertCountEquals(0)

        back()
        val closing = followPage { plates().assertCountEquals(1) }
        assertTrue("Settings must have been seen on its way out", closing > 3)
        settle()
        assertNull(model.panel)
        plates().assertCountEquals(1)
        ui.onAllNodesWithText("Search places").assertCountEquals(1)
    }
}
