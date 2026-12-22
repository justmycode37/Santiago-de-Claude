package app.omniroute.santiago.ui

import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapSheetSwapMotionTest {
    @get:Rule
    val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    private var panel by mutableStateOf<Panel?>(Panel.Details)
    private var fraction by mutableFloatStateOf(0.5f)
    private var reduced by mutableStateOf(false)
    private val livePanels = mutableListOf<Panel>()
    private val actions = mutableListOf<Panel>()
    private val reports = mutableListOf<Rect?>()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(
                    LocalLiquidGlassEnabled provides false,
                    LocalReducedMotion provides reduced,
                ) {
                    Box(Modifier.size(412.dp, 800.dp)) {
                        MapSheet(
                            target = panel?.let { SheetTarget(it, fraction, stops, 0.dp, 80.dp) },
                            onAdjust = { fraction = it },
                            onSurfaceBounds = { reports.add(it) },
                        ) { t, modifier ->
                            DisposableEffect(t.panel) {
                                livePanels.add(t.panel)
                                onDispose { livePanels.remove(t.panel) }
                            }
                            Box(modifier, contentAlignment = Alignment.Center) {
                                Box(
                                    Modifier
                                        .size(80.dp)
                                        .testTag(ACTION)
                                        .background(Color.Black)
                                        .clickable { actions.add(t.panel) },
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun actionLeft(): Float =
        ui.onNodeWithTag(ACTION, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.left

    /** The black square on a light sheet: the darker its middle, the more ink is on screen. */
    private fun actionRed(): Int {
        val bitmap = ui.onNodeWithTag(ACTION, useUnmergedTree = true).captureToImage().asAndroidBitmap()
        return AndroidColor.red(bitmap.getPixel(bitmap.width / 2, bitmap.height / 2))
    }

    private fun assertOneInkedPanel(expected: Panel) {
        ui.onAllNodesWithTag(ACTION, useUnmergedTree = true).assertCountEquals(1)
        assertEquals(listOf(expected), livePanels)
        val red = actionRed()
        assertTrue("Content must stay substantially inked during a swap, red=$red", red < 100)
    }

    @Test
    fun everyFrameOfASwapHasInkOnePanelAndAShortOneWaySettle() {
        mount()
        val rest = actionLeft()
        ui.mainClock.autoAdvance = false

        panel = Panel.Results
        var previous = -SHEET_SWAP_SHIFT.value - 0.5f
        repeat(36) { index ->
            frame()
            assertOneInkedPanel(Panel.Results)
            val offset = actionLeft() - rest
            if (index == 0) assertTrue("Back content starts from the left, offset=$offset", offset < -5f)
            assertTrue("Settle must not reverse or overshoot: $previous -> $offset", offset >= previous - 0.05f)
            assertTrue("Overshot the resting position: $offset", offset <= 0.05f)
            previous = offset
        }
        assertEquals(0f, previous, 0.5f)
        assertTrue(actionRed() <= 2)
    }

    @Test
    fun fastReversalLeavesOnlyTheNewestPanelAndOneAction() {
        mount()
        val rest = actionLeft()
        ui.mainClock.autoAdvance = false

        panel = Panel.Results
        repeat(3) { frame() }
        panel = Panel.Details
        frame()

        assertOneInkedPanel(Panel.Details)
        assertTrue("Forward content starts from the right", actionLeft() - rest > 5f)
        ui.onNodeWithTag(ACTION, useUnmergedTree = true).performClick()
        frame()
        assertEquals(listOf<Panel>(Panel.Details), actions)

        ui.mainClock.advanceTimeBy(600L)
        frame()
        assertOneInkedPanel(Panel.Details)
        assertEquals(rest, actionLeft(), 0.5f)
    }

    @Test
    fun reducedMotionSwapsWithoutMovementOrFade() {
        reduced = true
        mount()
        val rest = actionLeft()
        ui.mainClock.autoAdvance = false

        panel = Panel.Results
        frame()

        assertEquals(rest, actionLeft(), 0.05f)
        assertTrue(actionRed() <= 2)

        // Turning motion back on must not replay an entry for content already on screen.
        reduced = false
        frame()
        assertEquals(rest, actionLeft(), 0.05f)
        assertTrue(actionRed() <= 2)
    }

    @Test
    fun surfaceBoundsFollowResizeAndExitThenClearOnce() {
        mount()
        fun surface() = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true)
            .fetchSemanticsNode().boundsInRoot

        val resting = requireNotNull(reports.last())
        assertEquals(surface().top, resting.top, 0.5f)
        assertEquals(surface().left, resting.left, 0.5f)
        assertEquals(surface().width, resting.width, 0.5f)

        val stableCount = reports.size
        ui.mainClock.advanceTimeBy(500L)
        ui.waitForIdle()
        assertEquals("A still sheet must not report again", stableCount, reports.size)

        fraction = 0.97f
        ui.waitForIdle()
        val expanded = requireNotNull(reports.last())
        assertTrue(expanded.top < resting.top)
        assertEquals(surface().top, expanded.top, 0.5f)

        ui.mainClock.autoAdvance = false
        panel = null
        repeat(5) { frame() }
        assertNotNull("Bounds stay published while the sheet slides out", reports.last())
        assertTrue(requireNotNull(reports.last()).top > expanded.top)

        ui.mainClock.advanceTimeBy(300L)
        repeat(2) { frame() }
        assertNull(reports.last())
        assertEquals(1, reports.count { it == null })
    }

    @Test
    fun aLateSurfaceCannotClearItsSuccessorsBounds() {
        val sent = mutableListOf<Rect?>()
        val publisher = SheetBoundsPublisher()
        val old = Any()
        val next = Any()
        val first = Rect(0f, 100f, 400f, 800f)
        val second = Rect(0f, 200f, 400f, 800f)

        publisher.publish(old, first)
        publisher.connect { sent.add(it) }
        publisher.publish(old, first)
        publisher.publish(next, second)
        publisher.release(old)
        assertEquals(listOf<Rect?>(first, second), sent)

        publisher.release(next)
        publisher.release(next)
        assertEquals(listOf(first, second, null), sent)
    }

    private companion object {
        const val ACTION = "swap-action"
    }
}
