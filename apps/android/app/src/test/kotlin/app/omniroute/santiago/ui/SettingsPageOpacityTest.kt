package app.omniroute.santiago.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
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
import org.robolectric.annotation.GraphicsMode

/**
 * The Settings page on its way over the map. The map is black and white bands, the hardest thing to hide, and the page
 * one plain colour, so whatever shows through the page tells the two bands apart. One pixel is one dp.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsPageOpacityTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var scope: CoroutineScope
    private val peek = SettingsPeekState()
    private var glass by mutableStateOf(true)
    private var rtl by mutableStateOf(false)
    private var alternative by mutableStateOf(true)
    private var reduced by mutableStateOf(false)
    private var committed by mutableStateOf(false)
    private var mapTaps = 0
    private var pageTaps = 0

    @Before
    fun mount() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(
                LocalLiquidGlassEnabled provides glass,
                LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
            ) {
                val composed = rememberCoroutineScope()
                SideEffect { scope = composed }
                Box(Modifier.fillMaxSize().testTag(SCENE)) {
                    Box(
                        Modifier.fillMaxSize()
                            .clickable(interactionSource = null, indication = null) { mapTaps++ }
                            .drawBehind {
                                drawRect(Color.White)
                                var y = BAND.toFloat()
                                while (y < size.height) {
                                    drawRect(Color.Black, Offset(0f, y), Size(size.width, BAND.toFloat()))
                                    y += 2 * BAND
                                }
                            },
                    )
                    Box(
                        Modifier.fillMaxSize()
                            .settingsPeekSurface(
                                peek = peek,
                                alternative = alternative,
                                settingsCommittedOpen = committed,
                                isCurrentTarget = true,
                                reducedMotion = reduced,
                            )
                            .background(Color(PAGE)),
                    ) {
                        Box(
                            Modifier.fillMaxSize()
                                .clickable(interactionSource = null, indication = null) { pageTaps++ }
                                .semantics { contentDescription = PAGE_CONTENT },
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun shot(): Bitmap = ui.onNodeWithTag(SCENE).captureToImage().asAndroidBitmap()

    private fun drag(slide: Float) {
        ui.runOnUiThread { peek.preview(slide, settingsOpen = committed) }
        ui.waitForIdle()
    }

    private fun rest(open: Boolean) {
        ui.runOnUiThread {
            committed = open
            peek.snap(open)
        }
        ui.waitForIdle()
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun assertColor(expected: Int, shot: Bitmap, x: Int, y: Int, what: String) {
        val actual = shot.getPixel(x, y)
        val off =
            maxOf(
                abs(AndroidColor.red(expected) - AndroidColor.red(actual)),
                abs(AndroidColor.green(expected) - AndroidColor.green(actual)),
                abs(AndroidColor.blue(expected) - AndroidColor.blue(actual)),
            )
        assertTrue(
            "$what at ($x, $y): expected ${Integer.toHexString(expected)}, was ${Integer.toHexString(actual)}",
            off <= 2,
        )
    }

    /** The untouched map up to the page's leading edge at [slide], and nothing but the page from there on. */
    private fun assertSplit(slide: Float, what: String) {
        val shot = shot()
        val edge = if (rtl) WIDTH * slide else WIDTH * (1f - slide)
        val besideEdge = listOf(-3, -2, 2, 3).map { edge.toInt() + it }
        for (x in ((0 until WIDTH step 9) + (WIDTH - 1) + besideEdge).filter { it in 0 until WIDTH }) {
            // The edge falls between two pixels while the page moves, and blends within them.
            if (slide > 0f && slide < 1f && abs(x + 0.5f - edge) < 1.5f) continue
            val onPage = if (rtl) x < edge else x >= edge
            for ((y, band) in BANDS) {
                assertColor(if (onPage) PAGE else band, shot, x, y, "$what, ${if (onPage) "page" else "map"}")
            }
        }
    }

    @Test
    fun glassPageIsSolidFromItsLeadingEdgeForwardAndBack() {
        for (direction in listOf(false, true)) {
            rtl = direction
            rest(open = false)
            assertSplit(0f, "rtl=$rtl closed")
            for (slide in listOf(0.02f, 0.06f, 0.12f, 0.5f, 0.94f, 0.5f, 0.06f, 0f)) {
                drag(slide)
                assertSplit(slide, "rtl=$rtl finger at $slide")
            }
            rest(open = true)
            assertSplit(1f, "rtl=$rtl open")
            for (slide in listOf(0.94f, 0.5f, 0.06f, 0f, 0.06f)) {
                drag(slide)
                assertSplit(slide, "rtl=$rtl finger back at $slide")
            }
            rest(open = false)
            assertSplit(0f, "rtl=$rtl closed again")
        }
    }

    @Test
    fun everyFrameOfTheGlassPagesOwnWayIsSolid() {
        for (direction in listOf(false, true)) {
            rtl = direction
            rest(open = false)
            ui.mainClock.autoAdvance = false
            for (open in listOf(true, false)) {
                ui.runOnUiThread {
                    committed = open
                    peek.settleTo(open = open, reducedMotion = false, scope = scope)
                }
                var between = 0
                repeat(24) { i ->
                    frame()
                    if (peek.slide > 0.02f && peek.slide < 0.98f) between++
                    assertSplit(peek.slide, "rtl=$rtl open=$open frame=$i slide=${peek.slide}")
                }
                assertTrue("the page was seen on its way", between >= 3)
                assertEquals(if (open) 1f else 0f, peek.slide, 0f)
            }
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun calmGlassPageIsThereOrGoneUnlessAFingerHoldsIt() {
        reduced = true
        for (direction in listOf(false, true)) {
            rtl = direction
            rest(open = false)
            assertSplit(0f, "calm rtl=$rtl closed")
            drag(0.06f)
            assertSplit(0.06f, "calm rtl=$rtl under the finger")
            rest(open = false)
            // Committed, with the slide still to follow.
            committed = true
            ui.waitForIdle()
            assertEquals(0f, peek.slide, 0f)
            assertSplit(1f, "calm rtl=$rtl committed")
        }
    }

    @Test
    fun plainPageKeepsItsFade() {
        glass = false
        for (direction in listOf(false, true)) {
            rtl = direction
            rest(open = false)
            assertSplit(0f, "plain rtl=$rtl closed")
            drag(0.06f)
            val early = shot()
            val alpha = settingsPeekAlpha(0.06f)
            val x = if (rtl) 8 else WIDTH - 9
            for ((y, band) in BANDS) {
                fun mix(channel: (Int) -> Int) = (channel(PAGE) * alpha + channel(band) * (1f - alpha)).toInt()
                val expected =
                    AndroidColor.rgb(mix(AndroidColor::red), mix(AndroidColor::green), mix(AndroidColor::blue))
                assertColor(expected, early, x, y, "plain rtl=$rtl fading in")
            }
            drag(0.5f)
            assertSplit(0.5f, "plain rtl=$rtl past its fade")
            // Switching the glass on or off reaches a page that is already on its way.
            drag(0.06f)
            glass = true
            ui.waitForIdle()
            assertSplit(0.06f, "rtl=$rtl glass switched on")
            glass = false
            ui.waitForIdle()
            assertColor(early.getPixel(x, BANDS[0].first), shot(), x, BANDS[0].first, "rtl=$rtl glass switched off")
        }
    }

    @Test
    fun withoutTheBottomBarThePageNeverMovesOrFades() {
        alternative = false
        for (on in listOf(true, false)) {
            glass = on
            ui.waitForIdle()
            assertEquals(0f, peek.slide, 0f)
            assertSplit(1f, "glass=$on without the bar")
        }
    }

    @Test
    fun solidPageTakesNoTapsAndSaysNothingBeforeItIsOpen() {
        for (direction in listOf(false, true)) {
            rtl = direction
            mapTaps = 0
            pageTaps = 0
            rest(open = false)
            val y = BANDS[0].first.toFloat()
            // Just inside the side the page comes from.
            val pageSide = Offset(if (rtl) 8f else WIDTH - 8f, y)
            val mapSide = Offset(WIDTH - pageSide.x, y)
            fun tap(at: Offset) {
                ui.onNodeWithTag(SCENE).performTouchInput { click(at) }
                ui.waitForIdle()
            }

            tap(pageSide)
            assertEquals("rtl=$rtl a page beside the window is in nobody's way", 1, mapTaps)
            ui.onAllNodesWithContentDescription(PAGE_CONTENT).assertCountEquals(0)

            drag(0.06f)
            tap(pageSide)
            assertEquals("rtl=$rtl the page covers the map under it", 1, mapTaps)
            tap(mapSide)
            assertEquals("rtl=$rtl the map beside it stays in reach", 2, mapTaps)
            assertEquals("rtl=$rtl nothing on the page is in reach yet", 0, pageTaps)
            ui.onAllNodesWithContentDescription(PAGE_CONTENT).assertCountEquals(0)

            rest(open = true)
            tap(pageSide)
            assertEquals("rtl=$rtl the open page works", 1, pageTaps)
            assertEquals(2, mapTaps)
            ui.onAllNodesWithContentDescription(PAGE_CONTENT).assertCountEquals(1)
        }
    }

    private companion object {
        const val SCENE = "scene"
        const val PAGE_CONTENT = "Page content"
        const val WIDTH = 412
        const val BAND = 20
        val PAGE = AndroidColor.rgb(0x20, 0x60, 0xA0)

        /** The middle of a white and a black band near the top, in the middle and further down. */
        val BANDS =
            listOf(110, 450, 690).flatMap { y ->
                listOf(y, y + BAND).map { it to if (it / BAND % 2 == 0) AndroidColor.WHITE else AndroidColor.BLACK }
            }
    }
}
