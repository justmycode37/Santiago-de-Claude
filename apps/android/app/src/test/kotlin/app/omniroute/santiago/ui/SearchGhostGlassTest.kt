package app.omniroute.santiago.ui

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.search.SearchScreen
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.GlassVeilPainter
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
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
 * What is left of Search's results over a map that really drew their glass. The real Search stands over a map of black
 * and white lines. This map draws glass for the surfaces that registered, tells the registry so, and stops the moment
 * one leaves, as GL does on an idle phone; [late], as under load, it goes on showing them. A map that only is not there
 * (LocalInspectionMode) never makes a surface live, and then the card has its whole veil all along. Picking a home
 * keeps the card small enough for glass. One pixel is one dp.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchGhostGlassTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var glass: GlassRegistry
    private lateinit var shell: SearchShellState
    private var mounts by mutableStateOf(0)

    /** The glass this map draws now, by surface. */
    private var slabs by mutableStateOf(emptyMap<Long, Rect>())

    /** This map still shows what left, until [mapCatchesUp]. */
    private var late = false
    private val lingering = ArrayList<GlassEntry>()
    private val map = GlassRegistry.Listener {
        if (late) return@Listener
        val kept = slabs.filterKeys { id -> glass.registered.any { it.id == id && it.placed } }
        if (kept.size != slabs.size) slabs = kept
    }

    private class Look(val name: String, val light: Boolean, val appearance: GlassAppearance = GlassAppearance()) {
        val style = GlassStyle.adjusted(light, appearance.frost, appearance.tint, appearance.depth)
    }

    private val day = Look("day", light = true)
    private val night = Look("night", light = false)
    private val tuned = Look("tuned night", light = false, GlassAppearance(frost = 0.2f, tint = 0.9f, depth = 0.9f))

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount(look: Look, liquid: Boolean = true) {
        ui.mainClock.autoAdvance = true
        model.home()
        model.search(start = false, role = "home")
        mapCatchesUp()
        mounts++
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = !look.light) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides liquid,
                        LocalGlassLight provides look.light,
                        LocalGlassAppearance provides look.appearance,
                        LocalReducedMotion provides false,
                    ) {
                        GlassHost { key(mounts) { Scene(look) } }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.runOnUiThread { glass.attach(map) }
        ui.waitForIdle()
    }

    /** Search, or what is left of it, as the app puts them over its map. */
    @Composable
    private fun Scene(look: Look) {
        val registry = LocalGlassRegistry.current!!
        val scope = rememberCoroutineScope()
        val search = model.panel as? Panel.Search
        // A page that opens over Search leaves it standing until it covers it.
        val open = search != null || model.panel == Panel.Saved
        val state = rememberSearchShell(open = search != null)
        SideEffect {
            glass = registry
            shell = state
            state.aim(open = open, animate = true, scope = scope)
        }
        Box(Modifier.fillMaxSize().background(Color.White).drawBehind { drawMap(look.style) }.testTag("scene")) {
            if (search != null) {
                SearchScreen(model, search, Modifier.fillMaxSize(), category = null, shell = state, plated = true)
            } else if (state.visible) {
                SearchGhost(state)
            }
        }
    }

    /** Lines, and for glass a blur of them (their mean) under the material, with its shadow. */
    private fun DrawScope.drawMap(style: GlassStyle) {
        var x = 0f
        while (x < size.width) {
            drawRect(Color.Black, Offset(x, 0f), Size(8f, size.height))
            x += 16f
        }
        // The painter fills the scope it draws in, so that is as large as the slab.
        for (slab in slabs.values) inset(slab.left, slab.top, size.width - slab.right, size.height - slab.bottom) {
            drawRoundRect(Color(0xFF808080), cornerRadius = CornerRadius(18f))
            GlassVeilPainter(
                    size = slab.size,
                    density = density,
                    radius = 18.dp,
                    spec = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = false, style),
                    dense = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = true, style),
                )
                .draw(this, level = 1f, thickness = 0f, shadow = true, press = 0f)
        }
    }

    /** The map drew the card's glass and tells so. The thin veil is all that is left over it afterwards. */
    private fun goLive(what: String) {
        ui.runOnUiThread {
            slabs = glass.registered.associate { it.id to Rect(it.left, it.top, it.right, it.bottom) }
            glass.showLive(slabs.keys)
            if (late)
                for (entry in glass.registered) {
                    entry.hold()
                    lingering += entry
                }
        }
        ui.waitForIdle()
        val card = glass.registered.single()
        assertEquals("$what: only the card is glass here", GlassKind.CARD, card.kind)
        assertTrue("$what: and it is live", card.live.value)
    }

    /** The map's frame without the surfaces that left is on screen. */
    private fun mapCatchesUp() = ui.runOnUiThread {
        late = false
        slabs = emptyMap()
        for (entry in lingering) entry.release()
        lingering.clear()
    }

    private fun assertGlassGone(what: String) {
        assertTrue("$what: no surface may stay registered", glass.registered.isEmpty())
        assertTrue("$what: the map draws no glass", slabs.isEmpty())
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun Bitmap.part(left: Float, top: Float, right: Float, bottom: Float): IntArray {
        val l = left.roundToInt().coerceIn(0, width - 1)
        val t = top.roundToInt().coerceIn(0, height - 1)
        val w = right.roundToInt().coerceIn(l + 1, width) - l
        val h = bottom.roundToInt().coerceIn(t + 1, height) - t
        return IntArray(w * h).also { getPixels(it, 0, w, l, t, w, h) }
    }

    /** Where the card rests. Its place is still known when it is gone. */
    private val card
        get() = requireNotNull(shell.pane)

    private fun Bitmap.card() = part(card.left, card.top, card.right, card.bottom)

    /** Right below the card there is nothing but its shadow. */
    private fun Bitmap.shadow() = part(card.left + 24f, card.bottom + 2f, card.right - 24f, card.bottom + 22f)

    /** All of the window under the card and its shadow. */
    private fun Bitmap.beyond() = part(0f, card.bottom + 60f, width.toFloat(), height.toFloat())

    /** The lines of [drawMap] with nothing over them, made without any of the app's drawing. */
    private fun bareMap(like: Bitmap): Bitmap {
        val black = 0xFF000000.toInt()
        val lines = IntArray(like.width * like.height) { if (it % like.width % 16 < 8) black else -1 }
        return Bitmap.createBitmap(lines, like.width, like.height, Bitmap.Config.ARGB_8888)
    }

    private fun assertMapUntouchedBeyond(what: String, picture: Bitmap) {
        val off = differing(bareMap(picture).beyond(), picture.beyond())
        assertEquals("$what: share of the map beyond the card and its shadow that is not bare", 0f, off, 0f)
    }

    /** The card and its shadow really are in [picture]: two pictures without them would be alike, too. */
    private fun assertCardShown(what: String, picture: Bitmap) {
        val map = bareMap(picture)
        val inside = differing(map.card(), picture.card())
        assertTrue("$what: only ${inside * 100} % of the card are not bare map", inside > 0.95f)
        assertTrue("$what: the card has a shadow", luma(picture.shadow()) < 124.0)
        assertMapUntouchedBeyond(what, picture)
    }

    private fun assertPictureKept(what: String) {
        assertTrue("$what: the results were recorded", shell.panePicture.filled)
        assertEquals(
            "$what: in their own size",
            IntSize(card.width.roundToInt(), card.height.roundToInt()),
            shell.panePicture.layer.size,
        )
        assertTrue("$what: the header was recorded", shell.headerPicture.filled)
    }

    private fun levels(pixel: Int) = intArrayOf(pixel shr 16 and 0xFF, pixel shr 8 and 0xFF, pixel and 0xFF)

    private fun luma(pixels: IntArray): Double = pixels.sumOf { levels(it).average() } / pixels.size

    /** Share of the pixels that are not the same to the eye. */
    private fun differing(a: IntArray, b: IntArray): Float {
        assertEquals(a.size, b.size)
        val off =
            a.indices.count { i ->
                val p = levels(a[i])
                val q = levels(b[i])
                p.indices.any { abs(p[it] - q[it]) > 6 }
            }
        return off.toFloat() / a.size
    }

    private fun assertSamePicture(what: String, expected: Bitmap, actual: Bitmap) {
        val inside = differing(expected.card(), actual.card())
        val below = differing(expected.shadow(), actual.shadow())
        assertTrue("$what: ${inside * 100} % of the card differ", inside <= 0.01f)
        assertTrue("$what: ${below * 100} % of its shadow differ", below <= 0.01f)
        assertEquals("$what: share beyond both that differs", 0f, differing(expected.beyond(), actual.beyond()), 0f)
    }

    @Test
    fun underAPageTheCardLeftBehindIsTheWholeFrostedOne() {
        for (look in listOf(day, night, tuned)) {
            mount(look)
            val frosted = shot()
            assertCardShown("${look.name}, frosted", frosted)
            goLive(look.name)
            val live = shot()
            assertCardShown("${look.name}, live", live)
            assertTrue("${look.name}: live glass is another picture", differing(frosted.card(), live.card()) > 0.2f)

            ui.runOnIdle { model.push(Panel.Saved) }
            ui.waitForIdle()
            assertGlassGone(look.name)
            assertEquals("${look.name}: Search stands still under the page", 1f, shell.progress, 0f)
            assertPictureKept(look.name)
            val left = shot()
            assertCardShown("${look.name}, left behind", left)
            assertSamePicture(look.name, frosted, left)
        }
    }

    @Test
    fun theFrameThatClosesSearchNeitherFlashesNorLosesTheShadowNorKeepsATarget() {
        for (look in listOf(day, night)) {
            mount(look)
            goLive(look.name)
            val resting = shot()
            assertCardShown("${look.name}, resting", resting)
            ui.mainClock.autoAdvance = false
            ui.runOnIdle { model.back() }
            frame()
            assertGlassGone(look.name)
            assertTrue("${look.name}: the way out has only begun (${shell.progress})", shell.progress > 0.98f)
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodes(hasClickAction(), useUnmergedTree = true).assertCountEquals(0)

            // The old picture let 45 % of the bare map through: about 40 levels here, and the shadow was gone.
            val leaving = shot()
            assertCardShown("${look.name}, leaving", leaving)
            assertEquals("${look.name}: brightness of the card", luma(resting.card()), luma(leaving.card()), 10.0)
            assertEquals("${look.name}: its one shadow", luma(resting.shadow()), luma(leaving.shadow()), 3.0)
        }
    }

    /** The way out of Search frame by frame, from a card with [live] glass or one that never had any. */
    private fun wayOut(look: Look, live: Boolean): List<Bitmap> {
        mount(look)
        if (live) goLive(look.name)
        // A phone has drawn Search before anyone can leave it. Here only a capture draws, and without one there is no
        // picture: the way out would be a film of the bare map.
        assertCardShown("${look.name}, resting", shot())
        assertPictureKept("${look.name}, resting")
        ui.mainClock.autoAdvance = false
        ui.runOnIdle { model.back() }
        val film =
            List(10) { i ->
                frame()
                shot().also {
                    val what = "${look.name}, frame $i"
                    val ink = paneInk(shell.paneProgress)
                    if (ink > 0.9f) assertCardShown(what, it) else assertMapUntouchedBeyond(what, it)
                    if (ink > 0.25f) {
                        val inside = differing(bareMap(it).card(), it.card())
                        assertTrue("$what: only ${inside * 100} % of the card show at $ink", inside > 0.4f)
                    }
                }
            }
        assertTrue("${look.name}: the card was seen on its way (${shell.progress})", shell.progress in 0.05f..0.6f)
        return film
    }

    @Test
    fun aCardThatHadLiveGlassFadesLikeOneThatNeverHadAndThenNothingIsKept() {
        for (look in listOf(day, night, tuned)) {
            val expected = wayOut(look, live = false)
            val actual = wayOut(look, live = true)
            for (i in expected.indices) assertSamePicture("${look.name}, frame $i", expected[i], actual[i])

            ui.mainClock.autoAdvance = true
            ui.waitForIdle()
            assertFalse(shell.visible)
            assertGlassGone(look.name)
            for ((part, picture) in listOf("results" to shell.panePicture, "header" to shell.headerPicture)) {
                assertFalse("${look.name}: no picture of the $part at rest", picture.filled)
                assertNull("${look.name}: nor the glass of the $part", picture.glass)
                assertEquals("${look.name}: nor the memory of the $part", IntSize(1, 1), picture.layer.size)
            }
            val rest = shot()
            assertEquals(
                "${look.name}: only the map is left",
                0f,
                differing(bareMap(rest).part(0f, 0f, 1e4f, 1e4f), rest.part(0f, 0f, 1e4f, 1e4f)),
                0f,
            )
        }
    }

    /** The frame that shows the first letter: the results that follow it get no glass. */
    private fun firstLetter(look: Look, live: Boolean): Bitmap {
        mount(look)
        if (live) goLive(look.name)
        ui.mainClock.autoAdvance = false
        ui.onNode(hasSetTextAction()).performTextInput("B")
        frame()
        assertEquals("B", model.query)
        assertGlassGone(look.name)
        return shot().also {
            val inside = differing(bareMap(it).card(), it.card())
            assertTrue("${look.name}: only ${inside * 100} % of the card are not bare map", inside > 0.95f)
        }
    }

    @Test
    fun theFirstLetterTakesTheGlassAwayUnderAWholeVeil() {
        // The card stays composed here, so its own veil closes in that very frame. No picture is involved.
        for (look in listOf(day, night)) {
            assertSamePicture(look.name, firstLetter(look, live = false), firstLetter(look, live = true))
        }
    }

    /**
     * How well the map's lines can be told apart through the card, as a contrast ratio: 1 is not at all. Measured at
     * its right end, where neither the resting card nor the rows of a waiting search have anything.
     */
    private fun showThrough(picture: Bitmap): Float {
        fun mean(from: Int): Float {
            val seen = ArrayList<Float>()
            for (x in (card.right - 52f).roundToInt() until (card.right - 20f).roundToInt()) {
                if (x % 16 !in from..from + 3) continue
                for (y in (card.bottom - 30f).roundToInt()..(card.bottom - 10f).roundToInt()) {
                    seen += Color(picture.getPixel(x, y)).luminance()
                }
            }
            return seen.average().toFloat() + 0.05f
        }
        val black = mean(2)
        val white = mean(10)
        return max(black, white) / min(black, white)
    }

    @Test
    fun theMapCannotBeReadThroughTypedRowsNorThroughWhatIsLeftOfThem() {
        for (look in listOf(day, night)) for (page in listOf(false, true)) {
            val what = "${look.name}, ${if (page) "under a page" else "after Back"}"
            mount(look)
            val resting = showThrough(shot())
            assertTrue("$what: the resting frost lets the lines through ($resting)", resting > 1.1f)
            goLive(what)
            ui.mainClock.autoAdvance = false
            ui.onNode(hasSetTextAction()).performTextInput("B")
            frame()
            assertGlassGone(what)
            val first = showThrough(shot())
            assertTrue("$what: in the frame of the first letter $first", first < 1.08f)
            repeat(30) { frame() }
            val typed = showThrough(shot())
            assertTrue("$what: under typed rows $typed", typed < 1.08f)

            ui.runOnIdle { if (page) model.push(Panel.Saved) else model.back() }
            frame()
            ui.onAllNodes(hasClickAction(), useUnmergedTree = true).assertCountEquals(0)
            val left = showThrough(shot())
            assertTrue("$what: under their picture $left", left < 1.08f)
        }
    }

    @Test
    fun glassTheMapStillShowsStaysUnderAWholeCardAndLeavesWithIt() {
        for (look in listOf(day, night)) {
            mount(look)
            late = true
            goLive(look.name)
            assertCardShown("${look.name}, resting", shot())
            ui.mainClock.autoAdvance = false
            ui.runOnIdle { model.back() }
            repeat(40) { i ->
                frame()
                assertEquals("${look.name}: the card waits for the map (frame $i)", 1f, shell.paneProgress, 0f)
                if (i % 13 == 0) assertCardShown("${look.name}, frame $i", shot())
            }
            assertEquals("${look.name}: the plate did not wait", 0f, shell.progress, 0f)
            assertEquals("${look.name}: the map still shows the glass", 1, slabs.size)
            assertTrue(shell.visible)
            // Only a picture: whatever is under it can be used already.
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodes(hasClickAction(), useUnmergedTree = true).assertCountEquals(0)

            mapCatchesUp()
            frame()
            assertCardShown("${look.name}, the glass has just gone", shot())
            repeat(40) { frame() }
            assertFalse("${look.name}: and then the card goes", shell.visible)
            assertFalse(shell.panePicture.filled)
            val rest = shot()
            assertEquals(
                "${look.name}: only the map is left",
                0f,
                differing(bareMap(rest).part(0f, 0f, 1e4f, 1e4f), rest.part(0f, 0f, 1e4f, 1e4f)),
                0f,
            )
        }
    }

    @Test
    fun searchOpenedAgainOverTheGlassOfTheLastOneTakesOverItsPlace() {
        mount(night)
        late = true
        goLive("night")
        assertCardShown("resting", shot())
        ui.mainClock.autoAdvance = false
        ui.runOnIdle { model.back() }
        repeat(6) { frame() }
        assertTrue("The plate is on its way (${shell.progress})", shell.progress in 0.05f..0.95f)
        ui.runOnIdle { model.search(start = false, role = "home") }
        repeat(40) { i ->
            frame()
            assertEquals("No gap over the old glass (frame $i)", 1f, shell.paneProgress, 0f)
            if (i % 13 == 0) assertCardShown("frame $i", shot())
        }
        ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)
        mapCatchesUp()
        repeat(10) { frame() }
        assertTrue(shell.settledOpen)
        assertEquals("Glass that goes under an open Search closes nothing", 1f, shell.paneProgress, 0f)
        assertCardShown("open again", shot())
    }

    @Test
    fun withoutLiquidGlassThePictureStillHasThePlainCard() {
        mount(day, liquid = false)
        val plain = shot()
        ui.runOnIdle { model.push(Panel.Saved) }
        ui.waitForIdle()
        assertGlassGone("plain")
        assertTrue(shell.panePicture.filled)
        assertTrue("The plain card is part of the picture", differing(plain.card(), shot().card()) <= 0.01f)
    }
}
