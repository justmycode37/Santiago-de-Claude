package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.glass.MapGlass
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.VEIL_RISE_MS
import app.omniroute.santiago.ui.glass.rememberGlassRegistration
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
 * The bar and the map's buttons making way for Search in the real app, over a map that keeps their glass for as long as
 * the test says. The map itself is not there: its place is one plain colour, so whatever is drawn on it shows.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassExitTest {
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

    private fun mount(
        dark: Boolean = false,
        bar: Boolean = true,
        liquid: Boolean = true,
        reduced: Boolean = false,
        rtl: Boolean = false,
    ) {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = bar))
        model.settings.setLiquidGlass(liquid)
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

    /**
     * The planner's plate is the map's glass, everything else frosted: how it is after a way back from Search that the
     * map drew no new glass for. The plate never leaves. Its shadow, which reaches down to Locate, is then the map's as
     * well, and this map draws none. So it takes this look, not an all frosted one, to compare such an end with.
     */
    private fun shotWithOnlyThePlateLive(): Bitmap {
        val plate = glass.registered.single { it.kind == GlassKind.PILL && it.right - it.left > 200f }
        ui.runOnUiThread {
            glass.attach(map)
            glass.showLive(setOf(plate.id))
        }
        ui.waitForIdle()
        assertEquals("only the plate is live", listOf(plate), glass.registered.filter { it.live.value })
        return shot()
    }

    private fun letGo() = ui.runOnUiThread { held.forEach { it.release() } }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
        // Lays the frame out.
        ui.onAllNodes(isRoot()).fetchSemanticsNodes()
    }

    private fun settle(ms: Long) = repeat((ms / 16L).toInt() + 1) { frame() }

    private fun GlassEntry.box() = Rect(left, top, right, bottom)

    private fun buttons(): List<GlassEntry> =
        glass.registered.filter { it.kind == GlassKind.PILL && it.right - it.left < 60f }

    private fun barBox(): Rect = glass.registered.single { it.kind == GlassKind.BAR }.box()

    // Only a capture draws here, and without one there is no picture to leave.
    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun Bitmap.part(box: Rect): IntArray {
        val left = box.left.roundToInt()
        val top = box.top.roundToInt()
        val w = box.width.roundToInt()
        val h = box.height.roundToInt()
        return IntArray(w * h).also { getPixels(it, 0, w, left, top, w, h) }
    }

    private fun Bitmap.all(): IntArray = part(Rect(0f, 0f, width.toFloat(), height.toFloat()))

    private fun levels(pixel: Int) = intArrayOf(pixel shr 16 and 0xFF, pixel shr 8 and 0xFF, pixel and 0xFF)

    private fun apart(a: Int, b: Int): Int {
        val p = levels(a)
        val q = levels(b)
        return p.indices.maxOf { abs(p[it] - q[it]) }
    }

    /** Share of the pixels that are not the same to the eye. */
    private fun differing(a: IntArray, b: IntArray): Float {
        assertEquals(a.size, b.size)
        return a.indices.count { apart(a[it], b[it]) > 6 }.toFloat() / a.size
    }

    /** The map's one colour, just beside the bar's place and away from every control. */
    private fun Bitmap.bare(): Int = getPixel(4, height / 2 + 200)

    /** How many pixels of [box] are icon, in either theme. The bright line on the veil's outline is none. */
    private fun Bitmap.icons(box: Rect): Int {
        val bare = bare()
        return part(box.deflate(3f)).count { apart(it, bare) > 90 }
    }

    /** Share of [box] that is not bare map. */
    private fun Bitmap.drawn(box: Rect): Float {
        val bare = bare()
        val pixels = part(box)
        return pixels.count { apart(it, bare) > 3 }.toFloat() / pixels.size
    }

    private fun assertNothingToTouch(what: String) {
        ui.onAllNodesWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertCountEquals(0)
        for (name in listOf("Show my location", "More", "Satellite", "Settings")) {
            assertEquals(
                "$what: $name",
                0,
                ui.onAllNodesWithContentDescription(name, useUnmergedTree = true).fetchSemanticsNodes().size,
            )
        }
    }

    private fun search() = ui.runOnIdle { model.search(start = false) }

    private fun theBarWaitsForItsGlass(what: String, dark: Boolean = false, rtl: Boolean = false) {
        mount(dark = dark, rtl = rtl)
        goLive()
        val bar = barBox()
        val live = shot()
        val icons = live.icons(bar)
        assertTrue("$what: the bar has icons ($icons)", icons > 100)

        search()
        frame()
        assertNothingToTouch(what)
        assertTrue(
            "$what: the glass goes at once",
            glass.registered.none { it.kind == GlassKind.BAR } && buttons().isEmpty(),
        )
        val leaving = differing(live.part(bar), shot().part(bar))
        assertTrue("$what: ${leaving * 100} % of the bar changed as Search opened", leaving < 0.01f)

        // Half a second without a frame of the map.
        settle(500)
        val waiting = shot()
        assertEquals("$what: the icons wait with it", icons.toFloat(), waiting.icons(bar).toFloat(), icons * 0.2f)
        assertTrue("$what: on a body of their own", waiting.drawn(bar) > 0.6f)

        letGo()
        frame()
        assertTrue("$what: they do not vanish", shot().icons(bar) > icons * 0.5f)
        settle(GLASS_EXIT_DISSOLVE_MS + 64L)
        assertEquals("$what: and then the map is bare", 0f, shot().drawn(bar), 0f)
    }

    @Test fun theBarWaitsForItsGlassByDay() = theBarWaitsForItsGlass("day")

    @Test fun theBarWaitsForItsGlassAtNight() = theBarWaitsForItsGlass("night", dark = true)

    @Test fun theBarWaitsInItsPlaceRightToLeft() = theBarWaitsForItsGlass("right to left", rtl = true)

    @Test
    fun theButtonsStandStillInTheFrameThatOpensSearch() {
        for (bar in listOf(true, false)) for (rtl in listOf(false, true)) {
            val what = "bar $bar, right to left $rtl"
            ui.mainClock.autoAdvance = true
            ui.runOnIdle { model.home() }
            mount(bar = bar, rtl = rtl)
            goLive()
            val places = buttons().map { it.box() }
            assertEquals("$what: Locate, and More where there is no bar", if (bar) 1 else 2, places.size)
            val live = shot()
            search()
            frame()
            assertNothingToTouch(what)
            val leaving = shot()
            for (place in places) {
                assertTrue("$what: a button without its icon", live.icons(place) > 20)
                val off = differing(live.part(place), leaving.part(place))
                assertTrue("$what: ${off * 100} % of the button at $place changed", off < 0.01f)
            }
            letGo()
        }
    }

    @Test
    fun withoutMotionThePictureGoesWithTheGlass() {
        mount(reduced = true)
        goLive()
        val bar = barBox()
        val icons = shot().icons(bar)
        search()
        settle(300)
        assertEquals("the icons wait", icons.toFloat(), shot().icons(bar).toFloat(), icons * 0.2f)
        letGo()
        repeat(3) { frame() }
        assertEquals("and are gone without a fade", 0f, shot().drawn(bar), 0f)
    }

    @Test
    fun frostedControlsDoNotWait() {
        mount()
        ui.mainClock.autoAdvance = false
        val bar = barBox()
        val frosted = shot()
        search()
        frame()
        assertTrue("no blink", differing(frosted.part(bar), shot().part(bar)) < 0.02f)
        settle(GLASS_EXIT_DISSOLVE_MS + 64L)
        assertEquals("no map holds them", 0f, shot().drawn(bar), 0f)
    }

    @Test
    fun turningBackPutsTheControlsInThePlaceOfTheirPicture() {
        mount()
        val frosted = shotWithOnlyThePlateLive()
        goLive()
        val bar = barBox()
        val locate = buttons().single().box()
        val live = shot()
        search()
        repeat(6) { frame() }

        ui.runOnIdle { model.back() }
        frame()
        ui.onAllNodesWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Show my location", useUnmergedTree = true).assertCountEquals(1)
        assertEquals("the bar is back where it was", bar, barBox())
        assertEquals("Locate was whole, so it may have glass again at once", locate, buttons().single().box())
        // A picture left under the real bar would make its body denser and its shadow darker.
        val off = differing(frosted.part(bar), shot().part(bar))
        assertTrue("${off * 100} % of the bar are not one frosted bar", off < 0.02f)

        letGo()
        settle(800)
        ui.onAllNodesWithContentDescription("Show my location", useUnmergedTree = true).assertCountEquals(1)
        assertTrue("one bar at rest", differing(frosted.part(bar), shot().part(bar)) < 0.02f)
        assertTrue("one Locate at rest", differing(frosted.part(locate), shot().part(locate)) < 0.02f)
        assertEquals("nothing else is left on the map", 0f, differing(frosted.all(), shot().all()), 0f)

        // Clear glass would show a picture that is still under it.
        ui.mainClock.autoAdvance = true
        goLive()
        assertEquals("the map's glass is as clear as before", 0f, differing(live.all(), shot().all()), 0f)
    }

    @Test
    fun onTheWayBackTheButtonsGetGlassOnlyOnceTheyAreWhole() {
        for (bar in listOf(true, false)) {
            ui.mainClock.autoAdvance = true
            ui.runOnIdle { model.home() }
            mount(bar = bar)
            goLive()
            shot()
            search()
            letGo()
            settle(800)
            assertTrue(buttons().isEmpty())

            ui.runOnIdle { model.back() }
            var seen = -1
            var claimed = -1
            for (i in 0 until 60) {
                frame()
                val there =
                    ui.onAllNodesWithContentDescription("Show my location", useUnmergedTree = true)
                        .fetchSemanticsNodes()
                if (seen < 0 && there.isNotEmpty()) seen = i
                if (claimed < 0 && buttons().isNotEmpty()) claimed = i
            }
            assertTrue("bar $bar: Locate comes back", seen >= 0)
            assertTrue("bar $bar: it asked for glass in frame $claimed, seen since $seen", claimed >= seen + 4)
            assertEquals("bar $bar: all have glass in the end", if (bar) 1 else 2, buttons().size)
        }
    }

    @Test
    fun aPageThatCoversTheMapLeavesNoPictureUnderIt() {
        mount()
        goLive()
        val bar = barBox()
        shot()
        ui.runOnIdle { model.push(Panel.Saved) }
        frame()
        // The page still waits below the window: what shows in the bar's place is the map.
        ui.onAllNodesWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertCountEquals(0)
        assertEquals("a picture under the page", 0f, shot().drawn(bar), 0.01f)
        ui.mainClock.autoAdvance = true
        letGo()
        ui.waitForIdle()
        ui.runOnIdle { model.back() }
        ui.waitForIdle()
        assertEquals("the bar is back once", bar, barBox())
    }

    @Test
    fun withoutLiquidGlassTheControlsGoAtOnceAsBefore() {
        mount(liquid = false)
        ui.mainClock.autoAdvance = false
        val bar = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertTrue(shot().drawn(bar) > 0.5f)
        search()
        frame()
        assertNothingToTouch("plain")
        assertEquals(0f, shot().drawn(bar), 0f)
    }

    /**
     * A map that is never late: whatever it is told is on screen before the UI's next frame. What it may draw is what
     * the app's own link to the glass says.
     */
    private inner class FastMap : GlassRegistry.Listener {
        private val link = MapGlass(glass, glass.registered.first().root)
        private val known = HashMap<Long, GlassEntry>()
        private var drawn = emptySet<Long>()

        /** It ever drew two bars at once. */
        var doubled = false
            private set

        override fun glassChanged(urgent: Boolean) {
            for (entry in glass.registered) known[entry.id] = entry
            val specs = link.specs()
            if (specs.count { it.kind == GlassKind.BAR } > 1) doubled = true
            val next = specs.map { it.id }.toSet()
            for (id in next - drawn) known.getValue(id).hold()
            for (id in drawn - next) known.getValue(id).release()
            drawn = next
        }

        fun shows(entry: GlassEntry) = entry.id in drawn
    }

    private fun goLiveOnAFastMap(): FastMap {
        lateinit var fast: FastMap
        ui.runOnUiThread {
            fast = FastMap()
            glass.attach(fast)
            glass.showLive(glass.registered.map { it.id }.toSet())
        }
        ui.waitForIdle()
        assertTrue("every surface is live", glass.registered.isNotEmpty() && glass.registered.all { it.live.value })
        ui.mainClock.autoAdvance = false
        return fast
    }

    private fun bar(): GlassEntry = glass.registered.single { it.kind == GlassKind.BAR }

    /**
     * The pictures of the UI's frames from the one that opens Search, for as long as [fast] shows the glass of [bar].
     */
    private fun framesOnGlass(fast: FastMap, bar: GlassEntry, others: List<GlassEntry>): List<Bitmap> {
        val pictures = ArrayList<Bitmap>()
        for (i in 0 until 30) {
            frame()
            if (i == 0) assertNothingToTouch("the frame that opens Search")
            if (!fast.shows(bar)) break
            assertTrue("frame $i: the buttons keep theirs as long", others.all { fast.shows(it) })
            pictures += shot()
        }
        assertFalse("the glass goes in the end", fast.shows(bar))
        return pictures
    }

    private fun aFastMapWaitsForTheBody(what: String, dark: Boolean) {
        mount(dark = dark)
        val fast = goLiveOnAFastMap()
        val bar = bar()
        val place = bar.box()
        val locate = buttons()
        assertEquals("$what: Locate", 1, locate.size)
        val live = shot()
        search()
        val pictures = framesOnGlass(fast, bar, locate)
        // The rise, and two frames for it to reach the screen.
        assertTrue(
            "$what: icons on a bare map after ${pictures.size} frames",
            pictures.size * 16 >= VEIL_RISE_MS + 2 * 16,
        )
        assertTrue("$what: kept for ${pictures.size} frames", pictures.size * 16 <= VEIL_RISE_MS + 5 * 16)
        assertTrue("$what: no step", differing(live.part(place), pictures.first().part(place)) < 0.01f)
        // The last two frames over the glass already had the whole body.
        val (first, second) = pictures.takeLast(2)
        assertTrue("$what: a body of their own", first.drawn(place) > 0.6f)
        assertEquals("$what: a whole one", 0f, differing(first.part(place), second.part(place)), 0f)
        assertTrue("$what: the button's glass went with it", locate.none { fast.shows(it) })

        settle(GLASS_EXIT_DISSOLVE_MS + 64L)
        assertEquals("$what: and then the map is bare", 0f, shot().drawn(place), 0f)
    }

    @Test fun aFastMapWaitsForTheBodyByDay() = aFastMapWaitsForTheBody("day", dark = false)

    @Test fun aFastMapWaitsForTheBodyAtNight() = aFastMapWaitsForTheBody("night", dark = true)

    @Test
    fun withoutMotionAFastMapWaitsForTheBodyToo() {
        mount(reduced = true)
        val fast = goLiveOnAFastMap()
        val bar = bar()
        val place = bar.box()
        shot()
        search()
        val pictures = framesOnGlass(fast, bar, emptyList())
        assertTrue("kept for ${pictures.size} frames", pictures.size in 2..4)
        assertTrue("a body of their own", pictures.last().drawn(place) > 0.6f)
        repeat(3) { frame() }
        assertEquals("gone without a fade", 0f, shot().drawn(place), 0f)
    }

    @Test
    fun turningBackOnAFastMapThereIsOneBarAndNoneStaysBehind() {
        mount()
        val fast = goLiveOnAFastMap()
        val first = bar()
        shot()
        search()
        repeat(3) { frame() }
        assertTrue("its body is not whole yet", fast.shows(first))

        ui.runOnIdle { model.back() }
        frame()
        assertFalse("the old glass is gone", fast.shows(first))
        val second = bar()
        assertTrue("the map has the new one", fast.shows(second))
        shot()

        // And away again, before that one was ever live.
        search()
        settle(400)
        assertFalse(fast.shows(first) || fast.shows(second))
        assertFalse("never two bars at once", fast.doubled)
        assertEquals("nothing is left", 0f, shot().drawn(second.box()), 0f)
    }

    /** Controls that left without a ghost, so nothing but [end] ever ends their exit. */
    private fun keptGlassGoesWith(end: (scene: MutableState<Boolean>, handOver: MutableState<Boolean>) -> Unit) {
        val scene = mutableStateOf(true)
        val handOver = mutableStateOf(true)
        var shown by mutableStateOf(true)
        host.get().setContent {
            GlassHost {
                glass = LocalGlassRegistry.current!!
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    Box(Modifier.fillMaxSize().testTag("scene")) {
                        if (scene.value) {
                            val exit = rememberGlassExit()
                            exit.follow(shown, handOver = handOver.value)
                            if (shown)
                                GlassExitScope(exit) {
                                    val registration = rememberGlassRegistration(GlassKind.BAR, 20.dp)
                                    Box(Modifier.size(200.dp, 48.dp).glassExitPicture(exit).then(registration.modifier))
                                }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        val fast = goLiveOnAFastMap()
        val bar = bar()
        shot()
        ui.runOnIdle { shown = false }
        settle(300)
        assertTrue("kept for a picture that has not begun to leave", fast.shows(bar))
        ui.runOnIdle { end(scene, handOver) }
        frame()
        assertFalse("nothing stands on that glass any more", fast.shows(bar))
    }

    @Test
    fun aSceneThatGoesBeforeThePictureLeftTakesTheGlassAlong() = keptGlassGoesWith { scene, _ -> scene.value = false }

    @Test
    fun somethingOpaqueInTheirPlaceEndsTheWaitAtOnce() = keptGlassGoesWith { _, handOver -> handOver.value = false }

    @Test
    fun faintControlsMayNotHaveGlass() {
        assertFalse(mayHaveGlass(0f))
        assertFalse(mayHaveGlass(controlsInk(0.25f)))
        assertTrue(mayHaveGlass(controlsInk(0f)))
    }
}
