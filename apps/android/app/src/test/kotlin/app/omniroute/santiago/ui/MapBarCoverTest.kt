package app.omniroute.santiago.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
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
 * The bar over a map, a Settings page and a sheet at once. The map is one plain colour and its glass is claimed live,
 * so a pixel of the bar that shows that colour is bare live glass, and one that shows the page's is a hole. One pixel
 * is one dp; the window is 412 wide and the bar reaches from 54 to 358.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapBarCoverTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var glass: GlassRegistry
    private lateinit var scope: CoroutineScope
    private var peek = SettingsPeekState()
    private var light = true
    private var rtl = false
    private var topics by mutableStateOf(false)
    private var overSheet by mutableStateOf(false)
    private var sheet by mutableStateOf<Rect?>(null)
    private var mounts by mutableStateOf(0)

    private lateinit var bar: Rect
    private var barId = 0L

    private val mapLuma
        get() = if (light) 0x60 else 0xD0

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

    /**
     * Dark ink on light glass over a darker map, or white ink on dark glass over a pale one. The page is the opposite.
     */
    private fun mount(light: Boolean, rtl: Boolean = false, topicsOpen: Boolean = false, tellBounds: Boolean = true) {
        ui.mainClock.autoAdvance = true
        this.light = light
        this.rtl = rtl
        model.home()
        peek = SettingsPeekState()
        topics = topicsOpen
        overSheet = false
        sheet = null
        mounts++
        val map = if (light) Color(0xFF606060) else Color(0xFFD0D0D0)
        val page = if (light) Color.Black else Color.White
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = !light) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides true,
                        LocalGlassLight provides light,
                        LocalReducedMotion provides false,
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        GlassHost {
                            val registry = LocalGlassRegistry.current!!
                            val composed = rememberCoroutineScope()
                            SideEffect {
                                glass = registry
                                scope = composed
                            }
                            key(mounts) {
                                Box(Modifier.fillMaxSize().background(map).testTag("scene")) {
                                    val open = model.panel == Panel.Settings
                                    // The page exactly as the app places it.
                                    Box(
                                        Modifier.fillMaxSize()
                                            .settingsPeekSurface(
                                                peek = peek,
                                                alternative = true,
                                                settingsCommittedOpen = open,
                                                isCurrentTarget = true,
                                                reducedMotion = false,
                                            )
                                            .background(page),
                                    )
                                    MapBottomBar(
                                        model = model,
                                        modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 40.dp),
                                        overSheet = overSheet,
                                        settingsOpen = open,
                                        topicsExpanded = topics,
                                        onTopicsExpandedChange = { topics = it },
                                        peekState = peek,
                                        peekScope = composed,
                                        sheetBounds = if (tellBounds) ({ sheet }) else null,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        bar = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        barId = glass.registered.single { it.kind == GlassKind.BAR }.id
        goLive()
        ui.waitForIdle()
    }

    /** The map drew the glass of everything registered now. */
    private fun goLive() = ui.runOnUiThread { glass.showLive(glass.registered.map { it.id }.toSet()) }

    private fun inBothThemes(body: (light: Boolean) -> Unit) = listOf(true, false).forEach(body)

    private fun shot(): Bitmap = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()

    private fun Bitmap.luma(x: Int, y: Int): Int {
        val p = getPixel(x, y)
        return (AndroidColor.red(p) + AndroidColor.green(p) + AndroidColor.blue(p)) / 3
    }

    /** Above the tabs and the resting cursor there is nothing but the bar's own material. */
    private val top
        get() = bar.top.toInt() + 5

    /** The same below them. */
    private val bottom
        get() = bar.bottom.toInt() - 5

    private val across
        get() = bar.left.toInt() + 22..bar.right.toInt() - 22 step 8

    private fun assertBare(shot: Bitmap, x: Int, y: Int, what: String) =
        assertEquals("$what: live glass at ($x, $y)", mapLuma.toFloat(), shot.luma(x, y).toFloat(), 2f)

    private fun assertVeiled(shot: Bitmap, x: Int, y: Int, what: String) {
        val luma = shot.luma(x, y)
        // Light glass over the black page stays light, dark glass over the white one dark.
        assertTrue("$what: whole veil at ($x, $y), was $luma", if (light) luma > 170 else luma < 110)
    }

    /** Bare glass on the map's side of the page's [edge], the whole veil on the page's. */
    private fun assertSplit(edge: Float, what: String, xs: IntProgression = across) {
        val shot = shot()
        for (x in xs) {
            if (abs(x - edge) <= 2f) continue
            if (if (rtl) x < edge else x > edge) assertVeiled(shot, x, top, what) else assertBare(shot, x, top, what)
        }
        val entry = glass.registered.single { it.kind == GlassKind.BAR }
        assertEquals("$what: the bar stays one surface", barId, entry.id)
        assertTrue("$what: and keeps its glass", entry.live.value)
    }

    private fun edgeAt(slide: Float) = if (rtl) 412f * slide else 412f * (1f - slide)

    private fun reveal(slide: Float, open: Boolean = false) {
        ui.runOnUiThread { peek.preview(slide, settingsOpen = open) }
        ui.waitForIdle()
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    @Test
    fun coverFollowsThePageFromItsSideInBothDirections() {
        for (rtl in listOf(false, true)) {
            assertNull(settingsCover(0f, 412f, rtl))
            assertNull(settingsCover(Float.NaN, 412f, rtl))
            // Less than half a pixel in: the page, on whole pixels, is not in the window yet, and nothing there is
            // covered.
            val barely = settingsCover(0.001f, 412f, rtl)!!
            assertFalse(barely.overlaps(Rect(0f, 0f, 412f, 892f)))
            for (slide in listOf(0.002f, 0.1f, 0.5f, 0.998f)) {
                val cover = settingsCover(slide, 412f, rtl)!!
                val offset = settingsHorizontalOffsetPx(slide, 412f, rtl)
                assertEquals(if (rtl) 412f + offset else offset, if (rtl) cover.right else cover.left, 0f)
                assertEquals(!rtl, cover.contains(Offset(411.9f, 800f)))
                assertEquals(rtl, cover.contains(Offset(0.1f, 800f)))
            }
            val whole = settingsCover(1f, 412f, rtl)!!
            assertTrue(
                "shadows past the window's edge too",
                whole.contains(Offset(-50f, -50f)) && whole.contains(Offset(500f, 2000f)),
            )
            assertEquals("an unmeasured window is safe", whole, settingsCover(0.3f, 0f, rtl))
        }

        // The page is where settingsPeekSurface puts it: without motion, committed or gone unless a finger holds it.
        val peek = SettingsPeekState()
        assertEquals(1f, settingsShownSlide(settingsOpen = true, peek = null, reducedMotion = false), 0f)
        assertEquals(0f, settingsShownSlide(settingsOpen = true, peek = peek, reducedMotion = false), 0f)
        assertEquals(1f, settingsShownSlide(settingsOpen = true, peek = peek, reducedMotion = true), 0f)
        peek.preview(0.4f, settingsOpen = true)
        assertEquals(0.4f, settingsShownSlide(settingsOpen = true, peek = peek, reducedMotion = true), 0f)
    }

    @Test
    fun pageAndSheetTogetherCoverWhateverEitherDoes() {
        val area = Rect(54f, 792f, 358f, 852f)
        val page = settingsCover(0.5f, 412f, rtl = false)!!
        val sheet = Rect(0f, 500f, 412f, 892f)
        assertNull(barCover(null, null, area))
        assertEquals(page, barCover(page, null, area))
        assertEquals(sheet, barCover(null, sheet, area))
        assertEquals("the sheet is behind all of the bar", sheet, barCover(page, sheet, area))
        assertEquals("a pane beside the bar does not join in", page, barCover(page, Rect(0f, 0f, 53f, 892f), area))
        val out = settingsCover(0.05f, 412f, rtl = false)!!
        assertEquals(
            "nor does a page that is still beside it",
            sheet.copy(top = 830f),
            barCover(out, sheet.copy(top = 830f), area),
        )
        // An L shape has no single cover, so none of it may be left out.
        val both = barCover(page, sheet.copy(top = 830f), area)!!
        for (x in listOf(55f, 200f, 357f)) for (y in listOf(793f, 851f)) assertTrue(both.contains(Offset(x, y)))
    }

    @Test
    fun settingsVeilsOnlyItsPartThereAndBackInBothThemesAndDirections() = inBothThemes { light ->
        for (rtl in listOf(false, true)) {
            mount(light, rtl)
            val name = "light=$light rtl=$rtl"
            assertSplit(edgeAt(0f), "$name closed")
            for (slide in listOf(0.03f, 0.2f, 0.35f, 0.5f, 0.65f, 0.8f, 0.5f, 0.2f, 0.9f)) {
                reveal(slide)
                assertSplit(edgeAt(slide), "$name slide=$slide")
            }
            ui.runOnUiThread {
                model.push(Panel.Settings)
                peek.snap(true)
            }
            ui.waitForIdle()
            assertSplit(edgeAt(1f), "$name open")
            for (slide in listOf(0.95f, 0.7f, 0.4f, 0.1f)) {
                reveal(slide, open = true)
                assertSplit(edgeAt(slide), "$name back to $slide")
            }
            ui.runOnUiThread {
                model.home()
                peek.snap(false)
            }
            ui.waitForIdle()
            assertSplit(edgeAt(0f), "$name closed again")
        }
    }

    @Test
    fun noFrameOfASettleIsBareUnderThePageOrVeiledBesideIt() = inBothThemes { light ->
        mount(light)
        ui.mainClock.autoAdvance = false
        for (open in listOf(true, false)) {
            // The page alone: a tab change would carry the lifted lens across the pixels looked at here.
            ui.runOnUiThread { peek.settleTo(open = open, reducedMotion = false, scope = scope) }
            var between = 0
            repeat(24) { i ->
                frame()
                if (peek.slide > 0.1f && peek.slide < 0.9f) between++
                assertSplit(edgeAt(peek.slide), "light=$light open=$open frame=$i slide=${peek.slide}")
            }
            assertTrue("the page was seen on its way", between >= 3)
            assertEquals(if (open) 1f else 0f, peek.slide, 0f)
        }
    }

    @Test
    fun aFingerTowardsSettingsAndBackNeverTouchesTheFarSide() = inBothThemes { light ->
        for (rtl in listOf(false, true)) {
            mount(light, rtl)
            val maps = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
            val settings = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center
            // Under Satellite, out of reach of the lifted lens.
            val far =
                if (rtl) bar.right.toInt() - 60..bar.right.toInt() - 24 step 6
                else bar.left.toInt() + 24..bar.left.toInt() + 60 step 6
            ui.mainClock.autoAdvance = false
            ui.onRoot().performTouchInput { down(maps) }
            frame()
            var seen = 0f
            for (share in listOf(0.2f, 0.4f, 0.6f, 0.8f, 0.6f, 0.3f, 0.7f, 1f)) {
                ui.onRoot().performTouchInput { moveTo(maps + (settings - maps) * share) }
                frame()
                seen = maxOf(seen, peek.slide)
                assertSplit(edgeAt(peek.slide), "light=$light rtl=$rtl finger at $share", far)
            }
            assertTrue("Settings came along: $seen", seen > 0.7f)
            val hint = ui.onNodeWithTag(BAR_HINT_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val cursor = ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            assertEquals("light=$light rtl=$rtl hint stays over cursor", cursor.center.x, hint.center.x, 4f)
            ui.onRoot().performTouchInput { up() }
            repeat(24) {
                frame()
                assertSplit(edgeAt(peek.slide), "light=$light rtl=$rtl released", far)
            }
            assertEquals(Panel.Settings, model.panel)
            assertEquals(1f, peek.slide, 0f)
        }
    }

    @Test
    fun aSheetVeilsTheBarFromWhereItIsHoweverTheHostFlipsOverSheet() = inBothThemes { light ->
        mount(light)
        val xs = across
        fun at(next: Rect?, over: Boolean): Bitmap {
            sheet = next
            overSheet = over
            ui.waitForIdle()
            assertEquals("one surface all the way", barId, glass.registered.single { it.kind == GlassKind.BAR }.id)
            return shot()
        }
        val middle = bar.center.y
        for (over in listOf(true, false)) {
            val rising = at(Rect(0f, middle, 412f, 892f), over)
            for (x in xs) {
                assertBare(rising, x, top, "over=$over above the sheet")
                assertVeiled(rising, x, bottom, "over=$over on the sheet")
            }
            val risen = at(Rect(0f, 300f, 412f, 892f), over)
            for (x in xs) for (y in listOf(top, bottom)) assertVeiled(risen, x, y, "over=$over inside the sheet")
        }
        // A pane beside the bar leaves it alone.
        val pane = at(Rect(0f, 0f, 20f, 892f), over = true)
        for (x in xs) for (y in listOf(top, bottom)) assertBare(pane, x, y, "beside a pane")

        // Settings comes in over a sheet that is leaving: both are covered.
        sheet = Rect(0f, middle, 412f, 892f)
        reveal(0.5f)
        val both = shot()
        for (x in xs) {
            assertVeiled(both, x, bottom, "on the sheet")
            if (x > 208) assertVeiled(both, x, top, "on the page")
        }
        sheet = null
        ui.waitForIdle()
        assertSplit(edgeAt(0.5f), "the sheet has left")
    }

    @Test
    fun aSheetOfUnknownPlaceKeepsTheWholeBarDense() = inBothThemes { light ->
        mount(light, tellBounds = false)
        fun assertDense(what: String) {
            ui.waitForIdle()
            assertTrue(what, glass.registered.none { it.kind == GlassKind.BAR })
            val shot = shot()
            for (x in across) for (y in listOf(top, bottom)) assertVeiled(shot, x, y, what)
        }
        overSheet = true
        assertDense("over a sheet")
        reveal(0.6f)
        overSheet = false
        assertDense("the host let go of the sheet half-way")
        ui.runOnUiThread { peek.snap(false) }
        ui.waitForIdle()
        assertEquals(1, glass.registered.count { it.kind == GlassKind.BAR })
        val waiting = shot()
        for (x in across) assertVeiled(waiting, x, top, "until the map drew its glass")
    }

    @Test
    fun anOpenLayersPanelKeepsItsGlassBesideThePage() = inBothThemes { light ->
        mount(light, topicsOpen = true)
        val card = glass.registered.single { it.kind == GlassKind.CARD }
        assertTrue(card.live.value)
        val panel = ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val y = panel.bottom.toInt() - 4
        val before = shot()
        reveal(0.5f)
        val half = shot()
        for (x in panel.left.toInt() + 30..200 step 10) {
            assertEquals("untouched at $x", before.luma(x, y).toFloat(), half.luma(x, y).toFloat(), 1f)
        }
        for (x in 212..panel.right.toInt() - 30 step 10) assertVeiled(half, x, y, "panel on the page")
        assertEquals("one surface", card.id, glass.registered.single { it.kind == GlassKind.CARD }.id)
        assertTrue(card.live.value)
    }

    @Test
    fun theTabsStayReadableOverGlassAndPage() = inBothThemes { light ->
        mount(light)
        val maps = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
        fun ink(): Int {
            val shot = shot()
            val lumas =
                (-12..12).flatMap { dx -> (-14..14).map { dy -> shot.luma(maps.x.toInt() + dx, maps.y.toInt() + dy) } }
            return if (light) lumas.min() else lumas.max()
        }
        for (slide in listOf(0f, 0.5f, 0.8f)) {
            reveal(slide)
            val ink = ink()
            assertTrue("light=$light slide=$slide ink=$ink", if (light) ink < 50 else ink > 235)
        }
    }
}
