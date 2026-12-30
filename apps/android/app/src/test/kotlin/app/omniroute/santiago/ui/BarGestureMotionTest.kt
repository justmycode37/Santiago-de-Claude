package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.kante.SharedRules
import kotlin.math.abs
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
import org.robolectric.annotation.GraphicsMode

/**
 * Real touch sequences on the bottom bar with a paused clock, in both material modes. The panel's progress is read back
 * from where its layer is actually drawn, not from internal state.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class BarGestureMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private var peek by mutableStateOf(SettingsPeekState())
    private var topics by mutableStateOf(false)
    private var preview: Boolean? = null
    private var mounts by mutableStateOf(0)

    private var satellite = Offset.Zero
    private var maps = Offset.Zero
    private var settings = Offset.Zero
    private var panelRest = 0f
    private var finger = Offset.Zero

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount(
        glass: Boolean,
        rtl: Boolean = false,
        reducedMotion: Boolean = false,
        settingsOpen: Boolean = false,
        topicsOpen: Boolean = false,
        satelliteView: Boolean = false,
    ) {
        ui.mainClock.autoAdvance = true
        model.home()
        if (model.satellite != satelliteView) model.selectMap(satelliteView)
        if (settingsOpen) model.push(Panel.Settings)
        peek = SettingsPeekState(initialOpen = settingsOpen)
        topics = topicsOpen
        preview = null
        mounts++
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides glass,
                        LocalReducedMotion provides reducedMotion,
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        key(mounts) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(
                                    model = model,
                                    settingsOpen = model.panel == Panel.Settings,
                                    topicsExpanded = topics,
                                    onTopicsExpandedChange = { topics = it },
                                    onPreviewMapView = { preview = it },
                                    peekState = peek,
                                    peekScope = rememberCoroutineScope(),
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        satellite = tab("Satellite").center
        maps = tab("Maps").center
        settings = tab("Settings").center
        panelRest =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top - 10f
        ui.mainClock.autoAdvance = false
    }

    private fun inBothModes(body: (glass: Boolean) -> Unit) = listOf(false, true).forEach(body)

    private fun tab(label: String): Rect = ui.onNodeWithContentDescription(label).fetchSemanticsNode().boundsInRoot

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun settle(ms: Long = 900L) {
        ui.mainClock.advanceTimeBy(ms)
        repeat(2) { frame() }
    }

    private fun panelShown() =
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    /** The drawn panel sits 24 px lower when closed than when open (mdpi: 1 dp = 1 px). */
    private fun progress(): Float {
        val nodes = ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNodes()
        return if (nodes.isEmpty()) 0f else 1f - (nodes.single().boundsInRoot.bottom - panelRest) / 24f
    }

    private fun press(at: Offset) {
        finger = at
        ui.onRoot().performTouchInput { down(at) }
        frame()
    }

    /** Moves the finger in small steps of 32 ms (the move and a frame), returning [read] after each. */
    private fun glide(to: Offset, steps: Int = 10, read: () -> Float = ::progress): List<Float> {
        val from = finger
        return (1..steps).map { i ->
            val at = from + (to - from) * (i / steps.toFloat())
            ui.onRoot().performTouchInput { moveTo(at) }
            finger = at
            frame()
            read()
        }
    }

    private fun lift() {
        ui.onRoot().performTouchInput { up() }
        frame()
    }

    private fun cancelTouch() {
        ui.onRoot().performTouchInput { cancel() }
        frame()
    }

    private fun frames(count: Int, read: () -> Float = ::progress): List<Float> =
        (1..count).map {
            frame()
            read()
        }

    private fun assertNoJump(what: String, start: Float, values: List<Float>, limit: Float) {
        var last = start
        for (v in values) {
            assertTrue("$what jumped $last -> $v in $values", abs(v - last) <= limit)
            last = v
        }
    }

    private fun assertRises(what: String, start: Float, values: List<Float>) {
        var last = start
        for (v in values) {
            assertTrue("$what fell back $last -> $v in $values", v >= last - 0.002f)
            assertTrue("$what overshot: $v", v <= 1.002f)
            last = v
        }
    }

    private fun assertFalls(what: String, start: Float, values: List<Float>) {
        var last = start
        for (v in values) {
            assertTrue("$what bounced $last -> $v in $values", v <= last + 0.002f)
            last = v
        }
    }

    private fun up(px: Float) = Offset(0f, -px)

    @Test
    fun partialPullFollowsTheFingerAndReleaseContinuesWithoutReplay() = inBothModes { glass ->
        mount(glass)
        press(maps)
        val pulled = glide(maps + up(42f), steps = 14)
        assertRises("Pull", 0f, pulled)
        assertNoJump("Pull", 0f, pulled, 0.08f)
        assertEquals(42f / 64f, pulled.last(), 0.03f)

        lift()
        assertTrue(topics)
        val atRelease = progress()
        assertTrue(
            "Release must not drop the panel: ${pulled.last()} -> $atRelease",
            atRelease >= pulled.last() - 0.002f,
        )
        val opening = frames(40)
        assertRises("Opening", atRelease, opening)
        assertNoJump("Opening", atRelease, opening, 0.2f)
        assertEquals(1f, opening.last(), 0.002f)

        // The same, let go below the half-way point.
        mount(glass)
        press(maps)
        val short = glide(maps + up(24f), steps = 12)
        assertTrue("${short.last()}", short.last() in 0.2f..0.45f)
        frames(8)
        lift()
        assertFalse(topics)
        val closing = frames(40)
        assertFalls("Closing", short.last(), closing)
        assertNoJump("Closing", short.last(), closing, 0.2f)
        assertFalse(panelShown())
    }

    @Test
    fun quickShortFlickOpensFromWhereItWasThrown() = inBothModes { glass ->
        mount(glass)
        ui.onRoot().performTouchInput {
            down(maps)
            moveTo(maps + up(7f), delayMillis = 8)
            moveTo(maps + up(14f), delayMillis = 8)
            moveTo(maps + up(21f), delayMillis = 8)
            up()
        }
        frame()
        assertTrue(topics)
        val opening = frames(40)
        assertTrue("Starts from the thrown position, not from open: $opening", opening.first() < 0.7f)
        assertRises("Flick", 0f, opening)
        assertEquals(1f, opening.last(), 0.002f)
    }

    @Test
    fun diagonalThumbPullsOpenTheLayersInsteadOfDraggingAlongTheBar() = inBothModes { glass ->
        for (side in listOf(-1f, 1f)) {
            mount(glass)
            press(maps)
            assertNoJump("Diagonal", 0f, glide(maps + Offset(side * 60f, -60f), steps = 15), 0.1f)
            assertNull(preview)
            lift()
            settle()
            assertTrue("side=$side", topics)
            assertNull(model.panel)
        }
    }

    @Test
    fun crossingFromEitherSideThenTurningUpOpensWithoutLiftingInBothDirections() = inBothModes { glass ->
        for (rtl in listOf(false, true)) {
            // From Satellite: the release also selects the map the finger slid to.
            mount(glass, rtl = rtl, satelliteView = true)
            press(satellite)
            glide(maps)
            assertEquals(false, preview)
            val pulled = glide(maps + up(54f), steps = 18)
            assertRises("Crossed pull", 0f, pulled)
            assertNoJump("Crossed pull", 0f, pulled, 0.1f)
            assertEquals("The map view must not flip back during the pull", false, preview)
            lift()
            assertTrue("rtl=$rtl", topics)
            assertFalse(model.satellite)
            assertRises("Crossed release", pulled.last(), frames(40))

            // From Settings, closed.
            mount(glass, rtl = rtl)
            press(settings)
            glide(maps)
            glide(maps + up(54f), steps = 18)
            lift()
            settle()
            assertTrue("rtl=$rtl", topics)
            assertNull(model.panel)
            assertEquals(0f, peek.reveal, 0f)
        }
    }

    @Test
    fun turningUpAfterSlidingTowardSettingsTakesTheRevealedPageAwaySmoothly() = inBothModes { glass ->
        mount(glass)
        val step = settings.x - maps.x
        press(maps)
        val sliding = glide(maps + Offset(step * 0.42f, 0f), steps = 14) { peek.reveal }
        assertNoJump("Settings preview", 0f, sliding, 0.06f)
        assertEquals(0.42f, sliding.last(), 0.02f)

        val reveals = mutableListOf<Float>()
        val pulled =
            glide(finger + up(60f), steps = 20) {
                reveals += peek.reveal
                progress()
            }
        assertRises("Pull", 0f, pulled)
        assertFalls("Settings", sliding.last(), reveals)
        assertNoJump("Settings", sliding.last(), reveals, 0.08f)

        // Coming back down brings the page back along the same path, and up again takes it away.
        glide(finger + Offset(0f, 40f), steps = 14)
        val back = peek.reveal
        assertTrue("$back", back > reveals.last() + 0.1f)
        glide(finger + up(44f), steps = 14)
        lift()
        settle()
        assertTrue(topics)
        assertNull(model.panel)
        assertEquals(0f, peek.reveal, 0f)
    }

    @Test
    fun touchingMapsWhileSettingsIsOpenMovesThePageFromWhereItIs() = inBothModes { glass ->
        // Sideways from Maps: the page glides to the finger instead of vanishing.
        mount(glass, settingsOpen = true)
        val step = settings.x - maps.x
        press(maps)
        assertEquals(1f, peek.reveal, 0f)
        val away = glide(maps - Offset(step * 0.3f, 0f), steps = 16) { peek.reveal }
        assertNoJump("Settings under a finger on Maps", 1f, away, 0.32f)
        assertEquals(0f, away.last(), 0.05f)
        cancelTouch()
        val returning = frames(30) { peek.reveal }
        assertRises("Interrupted return", away.last(), returning)
        assertEquals(1f, returning.last(), 0f)
        assertEquals(Panel.Settings, model.panel)

        // Upward: the page leaves in step with the panel, and comes back when the pull is undone.
        press(maps)
        val leaving = glide(maps + up(50f), steps = 18) { peek.reveal }
        assertFalls("Settings behind the pull", 1f, leaving)
        assertNoJump("Settings behind the pull", 1f, leaving, 0.1f)
        assertEquals(1f - progress(), peek.reveal, 0.03f)
        glide(maps + up(12f), steps = 12)
        lift()
        settle()
        assertFalse(topics)
        assertEquals(Panel.Settings, model.panel)
        assertEquals(1f, peek.reveal, 0f)

        // A full pull opens the layers over the map.
        press(maps)
        glide(maps + up(60f), steps = 18)
        lift()
        settle()
        assertTrue(topics)
        assertNull(model.panel)
        assertEquals(0f, peek.reveal, 0f)
    }

    @Test
    fun settingsCaughtWhileOpeningOrClosingContinuesUnderTheFinger() = inBothModes { glass ->
        mount(glass)
        // Tap Settings, then catch the page mid-way with a drag that starts on Maps.
        ui.onRoot().performTouchInput {
            down(settings)
            up()
        }
        frames(5)
        val opening = peek.reveal
        assertTrue("$opening", opening in 0.1f..0.95f)
        press(maps)
        val before = peek.reveal
        val dragged = glide(maps - Offset(60f, 0f), steps = 12) { peek.reveal }
        assertNoJump("Caught page", before, dragged, 0.32f)
        assertEquals(0f, dragged.last(), 0.1f)
        lift()
        settle()
        assertNull(model.panel)
        assertEquals(0f, peek.reveal, 0f)
    }

    @Test
    fun reversingAtHalfSettleKeepsThePanelUnderTheFingerInBothDirections() = inBothModes { glass ->
        mount(glass)
        press(maps)
        glide(maps + up(40f), steps = 12)
        lift()
        frames(3)
        val rising = progress()
        assertTrue("$rising", rising in 0.6f..0.99f)

        // Catch it while opening and push it back down.
        press(maps)
        val caught = progress()
        assertTrue("$rising -> $caught", caught >= rising - 0.002f)
        val pushed = glide(maps + Offset(0f, 60f), steps = 15)
        assertNoJump("Caught panel", caught, pushed, 0.12f)
        assertTrue("${pushed.last()}", pushed.last() < 0.3f)
        lift()
        assertFalse(topics)

        // Catch it again while closing and pull it open.
        val falling = progress()
        press(maps)
        val again = glide(maps + up(60f), steps = 15)
        assertNoJump("Regrab while closing", falling, again, 0.15f)
        lift()
        assertTrue(topics)
        settle()
        assertEquals(1f, progress(), 0.002f)
    }

    @Test
    fun tapsDuringOpeningAndClosingTurnThePanelAroundInPlace() = inBothModes { glass ->
        mount(glass)
        ui.onRoot().performTouchInput {
            down(maps)
            up()
        }
        frames(5)
        val opening = progress()
        assertTrue("$opening", opening in 0.05f..0.95f)
        ui.onRoot().performTouchInput {
            down(maps)
            up()
        }
        val closing = frames(5)
        assertFalse(topics)
        assertNoJump("Tap to close", opening, closing, 0.3f)
        ui.onRoot().performTouchInput {
            down(maps)
            up()
        }
        val reopening = frames(40)
        assertTrue(topics)
        assertNoJump("Tap to reopen", closing.last(), reopening, 0.3f)
        assertEquals(1f, reopening.last(), 0.002f)
    }

    @Test
    fun holdRaisesThePanelSmoothlyAndScrubbingSelectsTheRowUnderTheFinger() = inBothModes { glass ->
        mount(glass)
        val vehicles = model.settings.prefs.liveVehicles
        repeat(2) { round ->
            press(maps)
            ui.mainClock.advanceTimeBy(300L)
            val raising = frames(30)
            assertTrue("The hold must not pop the panel in: $raising", raising.first() < 0.5f)
            assertRises("Hold", 0f, raising)
            assertNoJump("Hold", 0f, raising, 0.25f)
            assertEquals(1f, raising.last(), 0.002f)

            val row = ui.onNodeWithText("Live vehicles").fetchSemanticsNode().boundsInRoot
            // Out to the row's switch end, over to its middle.
            glide(Offset(row.right - 24f, row.center.y), steps = 12)
            glide(row.center, steps = 6)
            assertEquals("Scrubbing leaves the panel in place", 1f, progress(), 0.002f)
            lift()
            assertEquals("round $round", if (round == 0) !vehicles else vehicles, model.settings.prefs.liveVehicles)
            assertFalse(topics)
            assertFalls("After choosing", 1f, frames(40))
            assertFalse(panelShown())
        }
    }

    @Test
    fun aimingRightAsTheHoldOpensHitsTheRowThatIsDrawnThere() = inBothModes { glass ->
        mount(glass, topicsOpen = true)
        // Both edges of where the row rests; bounds kept from the rising panel would miss the upper one.
        val row = ui.onNodeWithText("Live vehicles").fetchSemanticsNode().boundsInRoot
        for (y in listOf(row.top + 3f, row.bottom - 3f)) {
            mount(glass)
            val before = model.settings.prefs
            press(maps)
            ui.mainClock.advanceTimeBy(300L)
            glide(Offset(row.center.x, y), steps = 3)
            assertTrue("The panel is still on its way", progress() < 0.99f)
            settle()
            lift()
            assertEquals("y=$y in $row", !before.liveVehicles, model.settings.prefs.liveVehicles)
            assertEquals(before.buildings3d, model.settings.prefs.buildings3d)
            assertFalse(topics)
        }
    }

    @Test
    fun aPullAfterAHoldOpensWithoutARowAndReturningOrRestingDismisses() = inBothModes { glass ->
        mount(glass)
        press(maps)
        ui.mainClock.advanceTimeBy(340L)
        // Up past the bar but still below the first row.
        glide(maps + up(37f), steps = 8)
        lift()
        assertTrue(topics)
        settle()
        assertEquals(1f, progress(), 0.002f)

        // Resting and letting go is still only a look.
        mount(glass)
        press(maps)
        ui.mainClock.advanceTimeBy(500L)
        frames(2)
        lift()
        assertFalse(topics)
        settle()
        assertFalse(panelShown())

        // So is going up and coming back.
        mount(glass)
        press(maps)
        ui.mainClock.advanceTimeBy(340L)
        glide(maps + up(60f), steps = 8)
        glide(maps + up(6f), steps = 8)
        lift()
        assertFalse(topics)
    }

    @Test
    fun holdOverOpenSettingsTakesThePageAwayAndGivesItBack() = inBothModes { glass ->
        mount(glass, settingsOpen = true)
        press(maps)
        ui.mainClock.advanceTimeBy(300L)
        val leaving = frames(30) { peek.reveal }
        assertTrue("$leaving", leaving.first() > 0.5f)
        assertFalls("Settings during a hold", 1f, leaving)
        assertNoJump("Settings during a hold", 1f, leaving, 0.25f)
        assertEquals(0f, leaving.last(), 0.002f)
        lift()
        val back = frames(30) { peek.reveal }
        assertRises("Settings after a hold", 0f, back)
        assertEquals(1f, back.last(), 0f)
        assertEquals(Panel.Settings, model.panel)
    }

    @Test
    fun aPullAfterAHoldOverSettingsOpensTheLayersOverTheMap() = inBothModes { glass ->
        mount(glass, settingsOpen = true)
        press(maps)
        ui.mainClock.advanceTimeBy(340L)
        glide(maps + up(37f), steps = 8)
        lift()
        settle()
        assertTrue(topics)
        assertNull(model.panel)
        assertEquals(0f, peek.reveal, 0f)
        assertEquals(1f, progress(), 0.002f)
    }

    /** The whole app: closing Settings on the way must not take the freshly pulled panel with it. */
    @Test
    fun crossingFromOpenSettingsThenUpWorksThroughTheRealScreen() = inBothModes { glass ->
        ui.mainClock.autoAdvance = true
        model.home()
        model.settings.setLiquidGlass(glass)
        model.push(Panel.Settings)
        mounts++
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides false) {
                        key(mounts) { Santiago(model, dark = false) }
                    }
                }
            }
        }
        ui.waitForIdle()
        maps = tab("Maps").center
        settings = tab("Settings").center
        panelRest =
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top - 10f
        ui.mainClock.autoAdvance = false

        fun page() =
            ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true)
                .fetchSemanticsNodes()
                .singleOrNull()
                ?.positionInRoot
                ?.x ?: 412f

        press(settings)
        val sliding = glide(maps, steps = 14, read = ::page)
        assertRises("Page", 0f, sliding.map { it / 412f })
        val pulled = glide(maps + up(54f), steps = 18)
        assertRises("Pull", 0f, pulled)
        lift()
        assertRises("Release", pulled.last(), frames(40))
        assertNull(model.panel)
        assertEquals(1f, progress(), 0.002f)
        assertTrue(page() >= 411f)
        model.settings.setLiquidGlass(false)
    }

    @Test
    fun jigglingOnMapsNeverClosesAnOpenPanelButATapStillDoes() = inBothModes { glass ->
        for (wobble in listOf(Offset(14f, 0f), Offset(-14f, 2f), Offset(0f, 13f), Offset(2f, -14f))) {
            mount(glass, topicsOpen = true)
            press(maps)
            glide(maps + wobble, steps = 3)
            glide(maps, steps = 3)
            lift()
            settle()
            assertTrue("$wobble", topics)
            assertEquals("$wobble", 1f, progress(), 0.002f)

            // The same under a thumb that rested long enough to count as a hold.
            press(maps)
            ui.mainClock.advanceTimeBy(340L)
            glide(maps + Offset(12f, 6f), steps = 3)
            lift()
            settle()
            assertTrue(topics)
        }
        ui.onRoot().performTouchInput {
            down(maps)
            up()
        }
        settle()
        assertFalse(topics)
        assertFalse(panelShown())
    }

    @Test
    fun outerTabsDoNotOpenLayersAndSmallMovementsStayTaps() = inBothModes { glass ->
        for (fromSettings in listOf(false, true)) {
            mount(glass)
            val start = if (fromSettings) settings else satellite
            press(start)
            glide(start + up(120f), steps = 12)
            assertFalse(panelShown())
            lift()
            settle()
            assertFalse(topics)
            assertNull(model.panel)
            assertFalse(model.satellite)
        }
        // Within the slop it is a tap with its usual meaning.
        mount(glass)
        press(maps)
        glide(maps + Offset(3f, -5f), steps = 2)
        assertFalse(panelShown())
        lift()
        settle()
        assertTrue(topics)
    }

    @Test
    fun cancellationReturnsEverythingToItsCommittedStateFromWhereItIs() = inBothModes { glass ->
        mount(glass)
        press(maps)
        val pulled = glide(maps + up(50f), steps = 15).last()
        cancelTouch()
        assertFalse(topics)
        assertFalls("Cancelled pull", pulled, frames(40))
        assertFalse(panelShown())

        // Cancelled after crossing: neither the panel nor the other map view is chosen.
        mount(glass, satelliteView = true)
        press(satellite)
        glide(maps)
        glide(maps + up(50f), steps = 15)
        cancelTouch()
        settle()
        assertFalse(topics)
        assertTrue(model.satellite)
        assertNull(preview)

        // An open panel being pushed down, or held, springs back.
        mount(glass, topicsOpen = true)
        press(maps)
        val pushed = glide(maps + Offset(0f, 50f), steps = 15).last()
        assertTrue("$pushed", pushed < 0.5f)
        cancelTouch()
        assertRises("Cancelled push", pushed, frames(40))
        assertTrue(topics)
        press(maps)
        ui.mainClock.advanceTimeBy(340L)
        cancelTouch()
        settle()
        assertTrue(topics)
        assertEquals(1f, progress(), 0.002f)
    }

    @Test
    fun reducedMotionTracksTheFingerWithoutTravelAndEndsAtOnce() = inBothModes { glass ->
        mount(glass, reducedMotion = true)
        press(maps)
        glide(maps + up(40f), steps = 10) {
            if (panelShown()) assertEquals("No sliding", 1f, progress(), 0.002f)
            0f
        }
        assertTrue(panelShown())
        lift()
        frame()
        assertTrue(topics)

        mount(glass, reducedMotion = true)
        press(maps)
        glide(maps + up(20f), steps = 10)
        frames(8)
        lift()
        frame()
        assertFalse(topics)
        assertFalse(panelShown())
    }

    @Test
    @Config(qualifiers = "w1000dp-h800dp-mdpi")
    fun largeScreensKeepTheSameGestures() = inBothModes { glass ->
        mount(glass)
        press(satellite)
        glide(maps)
        assertRises("Large screen pull", 0f, glide(maps + up(54f), steps = 18))
        lift()
        settle()
        assertTrue(topics)
        assertNull(model.panel)
    }
}
