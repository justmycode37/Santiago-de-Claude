package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kotlin.math.abs
import kotlin.math.roundToInt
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
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Controls that wait for a late map while Search comes over them, and that come back from under it. The first half is
 * the real app over a map that keeps the glass until the test says so. What must not show through is found by comparing
 * it with the same frames over a map that let the glass go at once: any trace of the controls is as strong as they
 * still are, and that differs between the two. The second half is a black strip under places set by hand, where every
 * pixel is known. One pixel is one dp.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassExitCoverTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var glass: GlassRegistry
    private val map = GlassRegistry.Listener {}
    private var held = emptyList<GlassEntry>()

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

    private fun mount(bar: Boolean, dark: Boolean = false, rtl: Boolean = false, reduced: Boolean = false) {
        letGo()
        ui.mainClock.autoAdvance = true
        ui.runOnIdle { model.home() }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = bar))
        model.settings.setLiquidGlass(true)
        host.get().setContent {
            GlassHost {
                glass = LocalGlassRegistry.current!!
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = dark) {
                        CompositionLocalProvider(
                            LocalReducedMotion provides reduced,
                            LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                        ) {
                            Box(Modifier.fillMaxSize().testTag("scene")) { Santiago(model, dark = dark) }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    /** The map draws all glass there is now, and keeps it until [letGo]. */
    private fun goLive() {
        ui.runOnUiThread {
            glass.attach(map)
            held = glass.registered.toList()
            held.forEach { it.hold() }
            glass.showLive(held.map { it.id }.toSet())
        }
        ui.waitForIdle()
        assertTrue("every surface is live", held.isNotEmpty() && held.all { it.live.value })
        ui.mainClock.autoAdvance = false
    }

    private fun letGo() = ui.runOnUiThread {
        held.forEach { it.release() }
        held = emptyList()
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
        // Lays the frame out.
        ui.onAllNodes(isRoot()).fetchSemanticsNodes()
    }

    private fun settle(ms: Long) = repeat((ms / 16L).toInt() + 1) { frame() }

    private fun search() = ui.runOnIdle { model.search(start = false) }

    private fun GlassEntry.box() = Rect(left, top, right, bottom)

    /** From the top: More, where there is no bar, and Locate. */
    private fun buttons(): List<Rect> =
        glass.registered
            .filter { it.kind == GlassKind.PILL && it.right - it.left < 60f }
            .map { it.box() }
            .sortedBy { it.top }

    private fun plate(): GlassEntry = glass.registered.single { it.kind == GlassKind.PILL && it.right - it.left > 200f }

    private fun assertButton(what: String, name: String) =
        assertEquals(
            "$what: $name",
            1,
            ui.onAllNodesWithContentDescription(name, useUnmergedTree = true).fetchSemanticsNodes().size,
        )

    // Only a capture draws here, and without one there is no picture to leave.
    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun Bitmap.part(box: Rect): IntArray {
        val w = box.width.roundToInt()
        val h = box.height.roundToInt()
        return IntArray(w * h).also { getPixels(it, 0, w, box.left.roundToInt(), box.top.roundToInt(), w, h) }
    }

    private fun apart(a: Int, b: Int): Int = listOf(16, 8, 0).maxOf { abs((a shr it and 0xFF) - (b shr it and 0xFF)) }

    /** Share of [box] that is not the same to the eye. */
    private fun differing(a: Bitmap, b: Bitmap, box: Rect): Float {
        val p = a.part(box)
        val q = b.part(box)
        return p.indices.count { apart(p[it], q[it]) > 6 }.toFloat() / p.size
    }

    /** The map's one colour, away from every control. */
    private fun Bitmap.bare(): Int = getPixel(4, height / 2 + 200)

    private fun Bitmap.icons(box: Rect): Int {
        val bare = bare()
        return part(box).count { apart(it, bare) > 90 }
    }

    /** Share of [box] that is not bare map. */
    private fun Bitmap.drawn(box: Rect): Float {
        val bare = bare()
        val pixels = part(box)
        return pixels.count { apart(it, bare) > 3 }.toFloat() / pixels.size
    }

    private class Still(val picture: Bitmap, val plate: Rect)

    private fun still() = Still(shot(), plate().box())

    /** The icon of [button] is there as in [live]. Its edges count a little differently on a frosted body. */
    private fun assertIcon(what: String, live: Bitmap, now: Bitmap, button: Rect) {
        val icon = live.icons(button)
        assertTrue("$what: the button at $button has an icon to compare", icon > 20)
        assertEquals("$what: the icon at $button", icon.toFloat(), now.icons(button).toFloat(), icon * 0.35f)
    }

    /** Across the middle of [button], where the round ends of the plate are as wide as its box: what it covers. */
    private fun covered(button: Rect, plate: Rect): Rect? =
        band(
            button,
            maxOf(button.left + 8f, plate.left + 2f),
            minOf(button.right - 8f, plate.right - 2f),
        )

    /** The same for what it has not reached. It comes from the left, or from the right in a right-to-left window. */
    private fun uncovered(button: Rect, plate: Rect, rtl: Boolean): Rect? =
        if (rtl) band(button, button.left + 8f, minOf(button.right - 8f, plate.left - 2f))
        else band(button, maxOf(button.left + 8f, plate.right + 2f), button.right - 8f)

    private fun band(button: Rect, left: Float, right: Float): Rect? =
        if (right - left >= 4f) Rect(left, button.center.y - 5f, right, button.center.y + 5f) else null

    /** [late] and [prompt] show the same frames; only what is left of the controls is stronger in the first. */
    private fun assertNothingThroughThePlate(
        what: String,
        button: Rect,
        late: List<Still>,
        prompt: List<Still>,
        least: Int,
    ) {
        var seen = 0
        for (i in late.indices) {
            assertEquals("$what: the two films run together (frame $i)", late[i].plate, prompt[i].plate)
            val box = covered(button, late[i].plate) ?: continue
            seen++
            val off = differing(late[i].picture, prompt[i].picture, box)
            assertEquals("$what: share of $box that shows More through the plate in frame $i", 0f, off, 0f)
        }
        assertTrue("$what: the plate was over More in $seen frames only", seen >= least)
    }

    @Test
    fun thePlateTakesMoreAwayAsItComesOverIt() {
        for (rtl in listOf(false, true)) {
            val what = if (rtl) "right to left" else "left to right"
            lateinit var more: Rect
            lateinit var live: Bitmap
            fun film(late: Boolean): List<Still> {
                mount(bar = false, rtl = rtl)
                goLive()
                more = buttons().first()
                live = shot()
                search()
                return List(26) { i ->
                    frame()
                    if (i == 0 && !late) letGo()
                    still()
                }
            }
            val prompt = film(late = false)
            val late = film(late = true)
            assertNothingThroughThePlate(what, more, late, prompt, least = 15)

            // What the plate has not reached waits for the map as before.
            var waiting = 0
            for ((i, now) in late.withIndex()) {
                val rest = uncovered(more, now.plate, rtl) ?: continue
                val icon = live.icons(rest)
                if (icon < 10) continue
                waiting++
                val left = now.picture.icons(rest)
                assertTrue(
                    "$what: $left of $icon pixels of More are left beside the plate in frame $i",
                    left >= icon * 0.7f,
                )
            }
            assertTrue("$what: More was seen beside the plate in $waiting frames only", waiting >= 3)
            assertTrue("$what: Search has its own icon there", late.last().picture.icons(more) > 20)
        }
    }

    @Test
    fun underSearchNothingIsLeftOfTheButtonsWhileTheBarStillWaits() {
        for (bar in listOf(false, true)) for (dark in listOf(false, true)) for (rtl in listOf(false, true)) {
            val what = "bar $bar, dark $dark, right to left $rtl"
            mount(bar = bar, dark = dark, rtl = rtl)
            goLive()
            val places = buttons()
            assertEquals("$what: Locate, and More where there is no bar", if (bar) 1 else 2, places.size)
            val live = shot()
            for (place in places) assertTrue("$what: a button without its icon", live.icons(place) > 20)
            val barBox = if (bar) glass.registered.single { it.kind == GlassKind.BAR }.box() else null

            search()
            settle(700)
            val waiting = shot()
            if (barBox != null) {
                val inside = barBox.deflate(3f) // (the bright line on the veil's outline is no icon)
                val icons = live.icons(inside)
                assertEquals(
                    "$what: the bar's icons wait",
                    icons.toFloat(),
                    waiting.icons(inside).toFloat(),
                    icons * 0.2f,
                )
            }

            letGo()
            settle(GLASS_EXIT_DISSOLVE_MS + 64L)
            val gone = shot()
            for (place in places) {
                val off = differing(waiting, gone, place.deflate(10f))
                assertEquals("$what: share of the button at $place that showed through Search", 0f, off, 0f)
            }
            if (barBox != null) assertEquals("$what: the bar goes with its glass", 0f, gone.drawn(barBox), 0f)
        }
    }

    @Test
    @Config(qualifiers = "w840dp-h900dp-mdpi")
    fun buttonsThatSearchDoesNotReachWaitWhole() {
        mount(bar = false)
        goLive()
        val places = buttons()
        assertEquals("More and Locate", 2, places.size)
        val live = shot()
        search()
        settle(500)
        assertTrue("Search stays clear of them", places.all { it.left > plate().right + 40f })
        val waiting = shot()
        for (place in places) {
            assertIcon("beyond Search", live, waiting, place)
            assertTrue("on a body of its own", waiting.drawn(place) > 0.6f)
        }
        letGo()
        settle(GLASS_EXIT_DISSOLVE_MS + 64L)
        val gone = shot()
        for (place in places) assertEquals("and then the map is bare at $place", 0f, gone.drawn(place), 0f)
    }

    @Test
    fun withoutMotionSearchHidesTheButtonsAtOnce() {
        mount(bar = false, reduced = true)
        goLive()
        val places = buttons()
        val live = shot()
        search()
        repeat(2) { frame() }
        val waiting = shot()
        letGo()
        repeat(4) { frame() }
        val gone = shot()
        for (place in places) {
            assertTrue("a button without its icon", live.icons(place) > 20)
            assertEquals("share of the button at $place", 0f, differing(waiting, gone, place.deflate(10f)), 0f)
        }
    }

    @Test
    fun turningBackEarlyMoreComesOutFromUnderThePlate() {
        for (rtl in listOf(false, true)) {
            val what = if (rtl) "right to left" else "left to right"
            lateinit var more: Rect
            lateinit var live: Bitmap
            fun film(late: Boolean): List<Still> {
                mount(bar = false, rtl = rtl)
                goLive()
                more = buttons().first()
                live = shot()
                search()
                repeat(9) { i ->
                    frame()
                    if (i == 0 && !late) letGo()
                }
                ui.runOnIdle { model.back() }
                return List(26) { i ->
                    frame()
                    if (i == 0 && late) {
                        assertButton(what, "More")
                        assertButton(what, "Show my location")
                    }
                    still()
                }
            }
            val prompt = film(late = false)
            val late = film(late = true)
            assertNothingThroughThePlate(what, more, late, prompt, least = 4)
            assertIcon("$what, More is whole again", live, late.last().picture, more)
        }
    }

    @Test
    fun resultsThatWaitForTheirGlassHideTheLocateButtonUnderThem() {
        mount(bar = false)
        goLive()
        val (more, locate) = buttons()
        val live = shot()
        search()
        settle(700)
        letGo()
        settle(200)
        goLive()
        assertTrue("the results have glass", held.any { it.kind == GlassKind.CARD })
        settle(300)
        shot()

        ui.runOnIdle { model.back() }
        frame()
        ui.onAllNodesWithContentDescription("Show my location", useUnmergedTree = true).assertCountEquals(0)
        val before = shot()
        settle(700)
        assertButton("behind the results", "Show my location")
        val behind = shot()
        assertEquals("share of Locate that shows through", 0f, differing(before, behind, locate.deflate(10f)), 0f)
        assertIcon("clear of the results", live, behind, more)

        letGo()
        settle(800)
        assertIcon("once the results are gone", live, shot(), locate)
    }

    @Test
    fun thePlateHasTheCornersItIsCutOutWith() {
        mount(bar = false)
        assertEquals(SHELL_RADIUS.value, plate().radius, 0.01f)
    }

    // A strip from 20 to 320, under a plate that grows from its start and results over its end.

    private lateinit var shell: SearchShellState
    private lateinit var exit: GlassExit
    private var there by mutableStateOf(true)
    private var searching by mutableStateOf(false)

    private fun mountStrip(top: Dp) {
        there = true
        searching = false
        host.get().setContent {
            GlassHost {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            val scope = rememberCoroutineScope()
                            val state = rememberSearchShell(open = false)
                            val left = rememberGlassExit()
                            val shown = there
                            val goal = searching
                            left.follow(shown, handOver = true)
                            SideEffect {
                                shell = state
                                exit = left
                                state.aim(open = goal, animate = true, scope = scope)
                            }
                            Box(Modifier.fillMaxSize().background(Color.White).testTag("scene")) {
                                if (shown) {
                                    Box(
                                        Modifier.padding(start = 20.dp, top = top)
                                            .size(300.dp, 60.dp)
                                            .underSearch(state)
                                            .glassExitPicture(left)
                                            .background(Color.Black),
                                    )
                                } else {
                                    GlassExitGhost(left, state)
                                }
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.runOnUiThread {
            shell.anchored = true
            shell.planner = Rect(20f, 100f, 80f, 160f)
            shell.header = Rect(20f, 100f, 140f, 160f)
            shell.pane = Rect(200f, 80f, 380f, 600f)
            exit.group.track(1L, on = true)
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    private fun leaveStrip() = ui.runOnUiThread {
        there = false
        searching = true
    }

    private fun mapCatchesUp() = ui.runOnUiThread { exit.group.track(1L, on = false) }

    private fun Bitmap.level(x: Float, y: Float): Float = (getPixel(x.roundToInt(), y.roundToInt()) and 0xFF).toFloat()

    /**
     * [strength]: how much of the strip there is to see where Search leaves it alone. Returns how far the results are.
     */
    private fun assertStrip(what: String, y: Float, plated: Boolean, strength: Float = 1f): Float {
        val picture = shot()
        val seen = paneInk(shell.paneProgress)
        val edge = requireNotNull(shell.plate()).right
        val beside = 255f * (1f - strength)
        assertEquals("$what: before the plate's edge", if (plated) 255f else beside, picture.level(edge - 4f, y), 4f)
        assertEquals("$what: past the plate's edge", beside, picture.level(edge + 4f, y), 4f)
        assertEquals("$what: just before the results", beside, picture.level(196f, y), 4f)
        assertEquals("$what: under results of $seen", 255f * (1f - strength * (1f - seen)), picture.level(260f, y), 5f)
        return seen
    }

    @Test
    fun aPictureThatWaitsIsCutByThePlateAndFadesUnderTheResults() {
        mountStrip(top = 100.dp)
        assertEquals("the strip is there", 0f, shot().level(170f, 130f), 0f)
        leaveStrip()
        var fading = 0
        repeat(40) { i ->
            frame()
            val seen = assertStrip("frame $i", 130f, plated = true)
            if (seen > 0.02f && seen < 0.98f) fading++
        }
        assertTrue("The results were seen fading in $fading frames only", fading >= 4)
        assertTrue("Search has arrived (${shell.progress})", shell.progress > 0.99f)
        assertTrue("The picture still stands", exit.standing)

        mapCatchesUp()
        repeat(16) { i ->
            frame()
            assertStrip("dissolving, frame $i", 130f, plated = true, strength = exit.ink)
        }
        assertEquals("nothing is left", 255f, shot().level(170f, 130f), 0f)
    }

    @Test
    fun aMapThatCatchesUpWhileTheResultsFadeBringsNothingBack() {
        mountStrip(top = 100.dp)
        shot()
        leaveStrip()
        repeat(5) { frame() }
        mapCatchesUp()
        var both = 0
        repeat(16) { i ->
            frame()
            val ink = exit.ink
            val seen = assertStrip("frame $i", 130f, plated = true, strength = ink)
            if (ink > 0.1f && ink < 0.95f && seen > 0.05f && seen < 0.95f) both++
        }
        assertTrue("Both fades were seen together in $both frames only", both >= 2)
    }

    @Test
    fun turnedRoundTheControlsThemselvesAreHiddenAsTheirPictureWas() {
        mountStrip(top = 100.dp)
        shot()
        leaveStrip()
        repeat(7) { frame() }
        assertTrue("Search is half way (${shell.progress})", shell.progress in 0.2f..0.9f)
        assertStrip("before Back", 130f, plated = true)
        ui.runOnUiThread {
            there = true
            searching = false
        }
        repeat(16) { i ->
            frame()
            if (shell.visible) assertStrip("back, frame $i", 130f, plated = true)
        }
        repeat(90) { frame() }
        assertFalse("Search is gone", shell.visible)
        val rest = shot()
        for (x in listOf(24f, 60f, 170f, 260f, 316f)) assertEquals("whole again at $x", 0f, rest.level(x, 130f), 0f)
    }

    @Test
    fun belowThePlateOnlyTheResultsHideAnything() {
        mountStrip(top = 400.dp)
        shot()
        leaveStrip()
        repeat(40) { i ->
            frame()
            assertStrip("frame $i", 430f, plated = false)
        }
        assertTrue("What the results leave open still stands", exit.standing)
        assertEquals("under them nothing does", 255f, shot().level(260f, 430f), 0f)
    }
}
