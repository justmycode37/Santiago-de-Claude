package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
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

    @Test
    fun backTurnsTheArrivingEditorRoundToTheSameSettings() {
        model.push(Panel.Settings)
        mount()
        plates().assertCountEquals(0)
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).performClick()
        repeat(6) { frame() }
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG).assertCountEquals(1)
        ui.onAllNodesWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertCountEquals(0)
        plates().assertCountEquals(1)

        back()
        repeat(2) { frame() }
        assertEquals("Back must close the editor alone", listOf<Panel>(Panel.Settings), model.stack.toList())
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed()
        settle()
        ui.onAllNodesWithTag(GLASS_EDITOR_SHEET_TAG, useUnmergedTree = true).assertCountEquals(0)
        plates().assertCountEquals(0)

        back()
        settle()
        assertNull(model.panel)
    }

    @Test
    fun sheetScrimGrowsWithTheSheetAndIgnoresASidePane() {
        val scrim = Size(412f, 84f)
        assertEquals("At rest", 1f, sheetScrimShare(Rect(0f, -400f, 412f, 84f), scrim), 0f)
        assertEquals("Half gone", 0.5f, sheetScrimShare(Rect(0f, 42f, 412f, 500f), scrim), 0.001f)
        assertEquals("Below the window", 0f, sheetScrimShare(Rect(0f, 90f, 412f, 500f), scrim), 0f)
        assertEquals("Side pane", 0f, sheetScrimShare(Rect(0f, -500f, 386f, 84f), Size(840f, 84f)), 0f)
    }

    @Test
    fun plannerEndsBeforeTheSideSheet() {
        assertEquals("Portrait has a bottom sheet", 0.dp, appearanceSheetSide(412.dp, 892.dp, 0.dp))
        for (width in listOf(640.dp, 700.dp, 840.dp, 1200.dp)) {
            val sheetLeft = width - 12.dp - (width - 456.dp).coerceAtLeast(300.dp).coerceAtMost(400.dp)
            val plannerRight = width - appearanceSheetSide(width, 400.dp, 0.dp)
            assertTrue("$width: $plannerRight must end before $sheetLeft", plannerRight < sheetLeft)
        }
    }
}
