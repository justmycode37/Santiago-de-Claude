package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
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
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.search.Category
import app.omniroute.santiago.search.SEARCH_HEADER_SURFACE_TAG
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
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
    private var registry: GlassRegistry? = null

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

    private fun mount(glass: Boolean, reduced: Boolean = false, rtl: Boolean = false) {
        model.settings.setLiquidGlass(glass)
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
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

    /** The shared plate: the only wide pill. The map's round buttons are pills, too. */
    private fun plates(): List<GlassEntry> =
        requireNotNull(registry).registered.filter { it.kind == GlassKind.PILL && it.right - it.left > 200f }

    private fun GlassEntry.box() = Rect(left, top, right, bottom)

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
    fun onePieceOfGlassCarriesThePlannerIntoSearchAndBack() {
        mount(glass = true)
        openPlan()
        val plate = plates().single()
        val planner = plate.box()
        assertTrue("An open plan has several rows, was ${planner.height}", planner.height > 90f)

        ui.runOnIdle { model.search(start = false) }
        var last = planner
        repeat(45) {
            frame()
            assertSame("Search must not get glass of its own (frame $it)", plate, plates().single())
            val now = plate.box()
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.height - last.height) < 28f)
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.width - last.width) < 20f)
            last = now
        }
        val header = headerBox()
        assertNear("The plate rests under Search's header", header, plate.box())
        assertTrue("Search's header is a single row, was ${header.height}", header.height <= 56f)

        ui.runOnIdle { model.back() }
        last = plate.box()
        repeat(45) {
            frame()
            assertSame("The planner must get the same glass back (frame $it)", plate, plates().single())
            val now = plate.box()
            assertTrue("The plate jumped from $last to $now in frame $it", abs(now.height - last.height) < 28f)
            last = now
        }
        assertNear("The plate returns to the planner", planner, plate.box())
    }

    @Test
    fun backDuringTheOpeningTurnsRoundWhereItIs() {
        mount(glass = true)
        openPlan()
        val plate = plates().single()
        val planner = plate.box()

        ui.runOnIdle { model.search(start = false) }
        repeat(8) { frame() }
        val turning = plate.box()
        assertTrue(
            "Expected to be under way after eight frames, was $turning",
            turning.height < planner.height - 8f && turning.height > 56f,
        )

        ui.runOnIdle { model.back() }
        frame()
        assertTrue(
            "Back must not jump to either end ($turning -> ${plate.box()})",
            abs(plate.box().height - turning.height) < 28f,
        )
        settle()
        assertSame(plate, plates().single())
        assertNear("The interrupted plate returns to the planner", planner, plate.box())
        assertNull(model.panel)
    }

    @Test
    fun closingFreesThePlannerAtOnceAndLeavesNoField() {
        mount(glass = true)
        val plate = plates().single()
        val resting = ui.onNodeWithText("Search places").fetchSemanticsNode().boundsInRoot
        ui.runOnIdle { model.search(start = false) }
        settle()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)

        ui.runOnIdle { model.back() }
        frame()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        ui.onAllNodesWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).assertCountEquals(0)
        assertTrue("The way back must still be animating", plates().isNotEmpty())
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
        assertSame(plate, plates().single())
        assertNear("Reopened in the middle of closing", headerBox(), plate.box())
    }

    @Test
    fun startAndDestinationShareOneFieldAndItsKeyboard() {
        mount(glass = false)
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
        mount(glass = true)
        ui.runOnIdle { model.search(start = false) }
        settle()
        val plate = plates().single()
        val header = plate.box()

        ui.runOnIdle { model.showCategory(Category("Toilets", listOf("wc"), listOf("amenity=toilets"))) }
        frame()
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        repeat(6) { frame() }
        val leaving = plates().singleOrNull()
        assertNotNull("The plate must leave, not vanish", leaving)
        assertSame(plate, leaving)
        assertTrue("The plate must be on its way out (${plate.box()})", plate.box().top < header.top - 4f)
        assertEquals(header.width, plate.box().width, 1.5f)

        settle()
        assertTrue("No glass may stay behind the sheet", plates().isEmpty())
    }

    @Test
    fun aPageOpenedFromSearchSlidesOverItAndUncoversItAgain() {
        mount(glass = true)
        ui.runOnIdle { model.search(start = false) }
        settle()
        val plate = plates().single()
        val header = plate.box()
        assertNear("Search has arrived before the page comes", headerBox(), header)

        ui.runOnIdle { model.push(Panel.Saved) }
        repeat(5) { frame() }
        assertSame("Search stays under the page that slides in", plate, plates().singleOrNull())
        assertNear("Search must not move under the page", header, plate.box())
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        settle()
        assertTrue("A covered Search needs no glass", plates().isEmpty())

        ui.runOnIdle { model.back() }
        repeat(2) { frame() }
        assertNear("Search is uncovered in its place", header, plates().single().box())
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)
        repeat(6) { frame() }
        // The field is drawn, but no keyboard comes up while the page is still sliding off it.
        ui.onNode(hasSetTextAction()).assertIsNotFocused()
        settle()
        ui.onNode(hasSetTextAction()).assertIsFocused()
        assertNear("And it stays there", header, plates().single().box())
    }

    @Test
    fun aPageSentBackOnItsWayInKeepsTheKeyboardDownUntilItIsGone() {
        mount(glass = true)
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
        mount(glass = true, reduced = true)
        openPlan()
        val plate = plates().single()
        val planner = plate.box()

        ui.runOnIdle { model.search(start = false) }
        repeat(3) { frame() }
        assertNear("Reduced motion opens in place", headerBox(), plate.box())
        ui.runOnIdle { model.back() }
        repeat(3) { frame() }
        assertSame(plate, plates().single())
        assertNear("Reduced motion closes in place", planner, plate.box())
    }

    @Test
    fun rightToLeftKeepsThePlateOnBothEnds() {
        mount(glass = true, rtl = true)
        val plate = plates().single()
        val planner = plate.box()
        ui.runOnIdle { model.search(start = false) }
        settle()
        assertNear("RTL header", headerBox(), plate.box())
        val back = ui.onNodeWithContentDescription("Back").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Back starts the row on the right in RTL ($back)", back.center.x > plate.box().center.x)
        ui.runOnIdle { model.back() }
        settle()
        assertNear("RTL planner", planner, plate.box())
    }

    @Test
    fun withoutLiquidGlassTheSamePlateIsPlainAndRegistersNothing() {
        mount(glass = false)
        ui.onNodeWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).assertIsDisplayed()
        val planner = ui.onNodeWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        ui.runOnIdle { model.search(start = false) }
        repeat(6) { frame() }
        assertTrue(requireNotNull(registry).registered.isEmpty())
        settle()
        assertTrue(requireNotNull(registry).registered.isEmpty())
        assertNear(
            "The plain plate arrives under the header",
            headerBox(),
            ui.onNodeWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot,
        )
        ui.runOnIdle { model.back() }
        settle()
        ui.onAllNodesWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).assertCountEquals(1)
        assertNear(
            "The plain plate returns to the planner",
            planner,
            ui.onNodeWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot,
        )
    }

    @Test
    fun draggingAPinOffTheSharedPlateDropsItsGlassUntilTheBarIsSolidAgain() {
        mount(glass = true)
        assertEquals(1, plates().size)
        val pin =
            ui.onNodeWithContentDescription("Destination pin: drag it onto the map, or tap it and then tap the map")
        pin.performTouchInput {
            down(center)
            moveTo(Offset(180f, 320f))
        }
        frame()
        assertTrue("A bar that turns see-through must drop its glass", plates().isEmpty())
        ui.mainClock.advanceTimeBy(180L)
        pin.performTouchInput { up() }
        repeat(3) { frame() }
        assertTrue("The bar is still fading back", plates().isEmpty())
        settle(260L)
        assertEquals(1, plates().size)
    }

    private fun GlassEntry.focusInRoot() = Offset(left + (right - left) * focusX, top + (bottom - top) * focusY)

    private fun assertUnder(message: String, finger: Offset, plate: GlassEntry) {
        val at = plate.focusInRoot()
        assertTrue("$message: expected $finger, was $at", (at - finger).getDistance() <= 2f)
    }

    private fun theGlassGivesWayUnderTheFinger(rtl: Boolean) {
        mount(glass = true, rtl = rtl)
        val plate = plates().single()
        val rest = plate.box()
        val field = ui.onNodeWithText("Search places")
        val place = field.fetchSemanticsNode().boundsInRoot
        val first = Offset(place.width * 0.25f, place.height * 0.5f)
        val second = Offset(place.width * 0.7f, place.height * 0.5f)
        assertEquals(0f, plate.press, 0f)

        field.performTouchInput { down(first) }
        settle()
        assertEquals(CONTACT_PEAK, plate.press, 0.01f)
        assertUnder("Pressed", place.topLeft + first, plate)
        val held = plate.box()
        assertTrue("The glass swells a little ($rest -> $held)", held.width - rest.width in 1f..4f)
        assertTrue("The glass swells a little ($rest -> $held)", held.height - rest.height in 1f..4f)
        assertEquals("The words stay put", place, field.fetchSemanticsNode().boundsInRoot)

        field.performTouchInput { moveTo(second) }
        repeat(2) { frame() }
        assertUnder("Followed", place.topLeft + second, plate)

        // A cancelled touch springs back and opens nothing.
        field.performTouchInput { cancel() }
        var smallest = held.width
        var last = plate.press
        repeat(50) {
            frame()
            assertTrue("The glass let go with a jump ($last -> ${plate.press})", abs(plate.press - last) < 0.35f)
            last = plate.press
            smallest = minOf(smallest, plate.box().width)
        }
        assertTrue("A small swing past its rest (${rest.width}, $smallest)", smallest < rest.width - 0.05f)
        assertTrue("But only a small one (${rest.width}, $smallest)", smallest > rest.width - 1.5f)
        assertEquals(0f, plate.press, 0f)
        assertNear("At rest again", rest, plate.box())
        assertSame(plate, plates().single())
        assertNull(model.panel)
    }

    @Test fun theGlassGivesWayUnderTheFingerAndSpringsBack() = theGlassGivesWayUnderTheFinger(rtl = false)

    @Test fun theGlassGivesWayUnderTheFingerAndSpringsBackInRtl() = theGlassGivesWayUnderTheFinger(rtl = true)

    @Test
    fun aTapStillOpensSearchOnceAndTheGlassIsAtRestThere() {
        mount(glass = true)
        val plate = plates().single()
        ui.onNodeWithText("Search places").performTouchInput {
            down(center)
            up()
        }
        var strongest = 0f
        repeat(12) {
            frame()
            strongest = maxOf(strongest, plate.press)
        }
        assertTrue("Even a short tap shows ($strongest)", strongest > 0.1f)
        assertEquals(Panel.Search(start = false), model.panel)
        settle()
        assertSame(plate, plates().single())
        assertEquals(0f, plate.press, 0f)
        assertNear("The plate rests under the header", headerBox(), plate.box())
        ui.runOnIdle { model.back() }
        assertNull("One tap, one Search", model.panel)
    }

    @Test
    fun theOpenHeaderAnswersTheFingerAndLeavesTheFieldAlone() {
        mount(glass = true)
        ui.runOnIdle { model.search(start = false) }
        settle()
        val plate = plates().single()
        val field = ui.onNode(hasSetTextAction())
        val place = field.fetchSemanticsNode().boundsInRoot
        val at = Offset(place.width * 0.4f, place.height * 0.5f)
        field.performTouchInput { down(at) }
        repeat(10) { frame() }
        assertTrue(plate.press > 0.5f)
        assertUnder("In the header", place.topLeft + at, plate)
        field.performTouchInput { up() }
        settle()
        assertEquals(0f, plate.press, 0f)
        field.assertIsFocused().performTextInput("Bern")
        settle()
        assertEquals("Typing presses nothing", 0f, plate.press, 0f)
        assertEquals("Bern", model.query)
        assertSame(plate, plates().single())
    }

    @Test
    fun aFingerThatSlidesOffLetsGoAndAPinPressesNothing() {
        mount(glass = true)
        val plate = plates().single()
        val field = ui.onNodeWithText("Search places")
        field.performTouchInput { down(center) }
        repeat(10) { frame() }
        assertTrue(plate.press > 0.5f)
        field.performTouchInput { moveTo(center + Offset(0f, 200f)) }
        settle()
        assertEquals(0f, plate.press, 0f)
        field.performTouchInput { up() }
        settle()
        assertNull(model.panel)

        val pin =
            ui.onNodeWithContentDescription("Destination pin: drag it onto the map, or tap it and then tap the map")
        pin.performTouchInput { down(center) }
        repeat(10) { frame() }
        assertEquals("The pin has its own answer", 0f, plate.press, 0f)
        pin.performTouchInput { cancel() }
        settle()
    }

    @Test
    fun withReducedMotionThePlateNeitherBulgesNorMoves() {
        mount(glass = true, reduced = true)
        val plate = plates().single()
        val rest = plate.box()
        ui.onNodeWithText("Search places").performTouchInput { down(center) }
        repeat(10) {
            frame()
            assertEquals(0f, plate.press, 0f)
            assertEquals(rest, plate.box())
        }
        ui.onNodeWithText("Search places").performTouchInput { up() }
        settle()
        assertEquals(Panel.Search(start = false), model.panel)
    }

    @Test
    fun journeyPillTakesGlassWhenItsEntryHasEndedNotAfterAFixedTime() {
        val journey = PhoneExperienceFixtures.directJourney()
        ui.mainClock.autoAdvance = false
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            JourneyProgressPill(
                                follow = FollowState(journey = journey, legIndex = 0, position = null, bearing = null),
                                onEdit = {},
                            )
                        }
                    }
                }
            }
        }
        repeat(4) { frame() }
        assertTrue("The pill is still sliding in", requireNotNull(registry).registered.isEmpty())
        settle(500L)
        val pill = requireNotNull(registry).registered.single()
        assertEquals(GlassKind.PILL, pill.kind)
        assertEquals("At rest in its own place", 0f, pill.top, 1f)
    }
}
