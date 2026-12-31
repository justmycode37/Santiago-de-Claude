package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotFocused
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.toSize
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.search.Category
import app.omniroute.santiago.search.SEARCH_HEADER_SURFACE_TAG
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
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

/** The planner's bar turning into Search and back in the real app, frame by frame. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchShellMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun mount(reduced: Boolean = false, rtl: Boolean = false) {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides reduced,
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        Santiago(model, dark = false)
                    }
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
        // Lays the frame out.
        ui.onAllNodes(isRoot()).fetchSemanticsNodes()
    }

    /**
     * [ms] of virtual time and three frames more, each announced as on a device. A single jump of the clock leaves what
     * runOnIdle wrote unannounced until after it, so a transition would only just have begun.
     */
    private fun settle(ms: Long = 800L) = repeat(((ms + 15L) / 16L).toInt() + 3) { frame() }

    /** Where the one surface that the planner and Search share is now, if it is there. */
    private fun plateOrNull(): Rect? =
        ui.onAllNodesWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).fetchSemanticsNodes().singleOrNull()?.let {
            Rect(it.positionInRoot, it.size.toSize())
        }

    private fun plate(): Rect = requireNotNull(plateOrNull())

    private fun headerBox(): Rect =
        ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    private fun assertNear(message: String, expected: Rect, actual: Rect) {
        assertTrue(
            "$message: expected $expected, was $actual",
            abs(expected.left - actual.left) <= 1.5f &&
                abs(expected.top - actual.top) <= 1.5f &&
                abs(expected.right - actual.right) <= 1.5f &&
                abs(expected.bottom - actual.bottom) <= 1.5f,
        )
    }

    private fun openPlan() {
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { model.destination = PhoneExperienceFixtures.zurich }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    @Test
    fun onePlateCarriesThePlannerIntoSearchAndBack() {
        mount()
        openPlan()
        val planner = plate()
        assertTrue("An open plan has several rows, was ${planner.height}", planner.height > 90f)

        ui.runOnIdle { model.search(start = false) }
        var last = planner
        repeat(45) {
            frame()
            val now = plate()
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.height - last.height) < 28f)
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.width - last.width) < 20f)
            last = now
        }
        val header = headerBox()
        assertNear("The plate rests under Search's header", header, plate())
        assertTrue("Search's header is a single row, was ${header.height}", header.height <= 56f)

        ui.runOnIdle { model.back() }
        last = plate()
        repeat(45) {
            frame()
            val now = plate()
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.height - last.height) < 28f)
            last = now
        }
        assertNear("The plate returns to the planner", planner, plate())
    }

    @Test
    fun backDuringTheOpeningTurnsRoundWhereItIs() {
        mount()
        openPlan()
        val planner = plate()

        ui.runOnIdle { model.search(start = false) }
        repeat(8) { frame() }
        val turning = plate()
        assertTrue(
            "Expected to be under way after eight frames, was $turning",
            turning.height < planner.height - 8f && turning.height > 56f,
        )

        ui.runOnIdle { model.back() }
        frame()
        assertTrue(
            "Back must not jump to either end ($turning -> ${plate()})",
            abs(plate().height - turning.height) < 28f,
        )
        settle()
        assertNear("The interrupted plate returns to the planner", planner, plate())
        assertNull(model.panel)
    }

    @Test
    fun closingFreesThePlannerAtOnceAndLeavesNoField() {
        mount()
        val resting = ui.onNodeWithText("Search places").fetchSemanticsNode().boundsInRoot
        ui.runOnIdle { model.search(start = false) }
        settle()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)

        ui.runOnIdle { model.back() }
        frame()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        ui.onAllNodesWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).assertCountEquals(0)
        repeat(6) { frame() }
        val under = ui.onNodeWithText("Search places").fetchSemanticsNode().boundsInRoot
        assertTrue("The bar must be caught on its way ($resting, $under)", under.left - resting.left in 4f..48f)

        // The bar answers while the picture of Search still fades above it.
        ui.onNodeWithText("Search places").performTouchInput {
            down(center)
            up()
        }
        frame()
        assertEquals(Panel.Search(start = false), model.panel)
        settle()
        ui.onNode(hasSetTextAction()).assertIsFocused()
        assertNear("Reopened in the middle of closing", headerBox(), plate())
    }

    @Test
    fun startAndDestinationShareOneFieldAndItsKeyboard() {
        mount()
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { model.search(start = false) }
        ui.waitForIdle()
        val field = ui.onNode(hasSetTextAction()).assertIsFocused().fetchSemanticsNode().id
        val header = headerBox()
        ui.onNode(hasSetTextAction()).performTextInput("Bern")
        ui.waitForIdle()

        ui.runOnIdle { model.search(start = true) }
        ui.waitForIdle()
        val again = ui.onNode(hasSetTextAction()).assertIsFocused().fetchSemanticsNode()
        assertEquals("Another endpoint must not get another field", field, again.id)
        assertEquals("", model.query)
        assertEquals("The header must not move between the two", header, headerBox())
    }

    @Test
    fun leavingForASheetLiftsThePlateAwayInsteadOfBlinking() {
        mount()
        ui.runOnIdle { model.search(start = false) }
        settle()
        val header = plate()

        ui.runOnIdle { model.showCategory(Category("Toilets", listOf("wc"), listOf("amenity=toilets"))) }
        frame()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        repeat(6) { frame() }
        val leaving = plateOrNull()
        assertNotNull("The plate must leave, not vanish", leaving)
        assertTrue("The plate must be on its way out ($leaving)", leaving!!.top < header.top - 4f)
        assertEquals(header.width, leaving.width, 1.5f)

        settle()
        assertNull("No plate may stay behind the sheet", plateOrNull())
    }

    @Test
    fun aPageOpenedFromSearchSlidesOverItAndUncoversItAgain() {
        mount()
        ui.runOnIdle { model.search(start = false) }
        settle()
        val header = plate()
        assertNear("Search has arrived before the page comes", headerBox(), header)

        ui.runOnIdle { model.push(Panel.Saved) }
        repeat(5) { frame() }
        assertNear("Search must not move under the page", header, plate())
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        settle()

        ui.runOnIdle { model.back() }
        repeat(2) { frame() }
        assertNear("Search is uncovered in its place", header, plate())
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)
        repeat(6) { frame() }
        // The field is drawn, but no keyboard comes up while the page is still sliding off it.
        ui.onNode(hasSetTextAction()).assertIsNotFocused()
        settle()
        ui.onNode(hasSetTextAction()).assertIsFocused()
        assertNear("And it stays there", header, plate())
    }

    @Test
    fun aPageSentBackOnItsWayInKeepsTheKeyboardDownUntilItIsGone() {
        mount()
        ui.runOnIdle { model.search(start = false) }
        settle()

        ui.runOnIdle { model.push(Panel.Saved) }
        repeat(8) { frame() }
        ui.runOnIdle { model.back() }
        repeat(6) { frame() }
        ui.onNode(hasSetTextAction()).assertIsNotFocused()
        settle()
        ui.onNode(hasSetTextAction()).assertIsFocused()
    }

    @Test
    fun reducedMotionChangesPlacesWithoutTravelling() {
        mount(reduced = true)
        openPlan()
        val planner = plate()

        ui.runOnIdle { model.search(start = false) }
        repeat(3) { frame() }
        assertNear("Reduced motion opens in place", headerBox(), plate())
        ui.runOnIdle { model.back() }
        repeat(3) { frame() }
        assertNear("Reduced motion closes in place", planner, plate())
    }

    @Test
    fun rightToLeftKeepsThePlateOnBothEnds() {
        mount(rtl = true)
        val planner = plate()
        ui.runOnIdle { model.search(start = false) }
        settle()
        assertNear("RTL header", headerBox(), plate())
        val back = ui.onNodeWithContentDescription("Back").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Back starts the row on the right in RTL ($back)", back.center.x > plate().center.x)
        ui.runOnIdle { model.back() }
        settle()
        assertNear("RTL planner", planner, plate())
    }
}
