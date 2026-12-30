package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.core.AnimationState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.kante.SharedRules
import kotlin.math.abs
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

/** Where the bottom bar stands beside a wide side pane while Settings comes and goes, with a paused clock. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w900dp-h600dp-land-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapBarSideMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private var finger = Offset.Zero
    private var rtl = false

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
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

    /** The planner with a sheet open, which a wide window puts in a pane at the start side. */
    private fun mount(rightToLeft: Boolean = false, reducedMotion: Boolean = false) {
        rtl = rightToLeft
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides reducedMotion,
                        LocalLayoutDirection provides if (rightToLeft) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        Santiago(model, dark = false)
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.runOnIdle { model.push(Panel.Nearby) }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        settle()
    }

    private fun bar(): Rect =
        ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    private fun barX() = bar().center.x

    private fun middle() = ui.onRoot().fetchSemanticsNode().boundsInRoot.center.x

    /** The middle of a tab where the bar stands now: 0 Satellite, 1 Maps, 2 Settings. */
    private fun tab(index: Int): Offset {
        val area = bar()
        val along = area.width * (index * 2 + 1) / 6f
        return Offset(if (rtl) area.right - along else area.left + along, area.center.y)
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

    private fun frames(count: Int): List<Float> =
        (1..count).map {
            frame()
            barX()
        }

    private fun press(at: Offset) {
        finger = at
        ui.onRoot().performTouchInput { down(at) }
        frame()
    }

    private fun glide(to: Offset, steps: Int = 10): List<Float> {
        val from = finger
        return (1..steps).map { i ->
            val at = from + (to - from) * (i / steps.toFloat())
            ui.onRoot().performTouchInput { moveTo(at) }
            finger = at
            frame()
            barX()
        }
    }

    private fun lift() {
        ui.onRoot().performTouchInput { up() }
        frame()
    }

    private fun assertStill(what: String, at: Float, values: List<Float>) =
        assertTrue("$what moved away from $at: $values", values.all { abs(it - at) <= 0.5f })

    private fun assertGlides(what: String, from: Float, to: Float, values: List<Float>) {
        var last = from
        for (value in values) {
            assertTrue("$what jumped $last -> $value in $values", abs(value - last) <= 60f)
            last = value
        }
        val low = minOf(from, to) + 8f
        val high = maxOf(from, to) - 8f
        assertTrue("$what never passed between $from and $to: $values", values.any { it in low..high })
        assertEquals("$what ended elsewhere", to, values.last(), 1f)
    }

    /** Drags from tab [from] to tab [to] and lets go. The bar must not move until then. */
    private fun dragTabs(from: Int, to: Int) {
        val rest = barX()
        val target = tab(to)
        press(tab(from))
        assertStill("Bar under a moving finger", rest, glide(target))
        assertStill("Bar under a resting finger", rest, frames(30))
        lift()
    }

    @Test
    fun committingSettingsByDragGlidesToTheCentreOnlyAfterTheLift() {
        mount()
        val beside = barX()
        assertTrue("Bar must start clear of the pane: $beside", beside > middle() + 150f)

        dragTabs(from = 1, to = 2)

        assertEquals(Panel.Settings, model.panel)
        assertGlides("Committing Settings", beside, middle(), listOf(barX()) + frames(30))
    }

    @Test
    fun closingSettingsByDragReturnsBesideThePane() {
        mount()
        val beside = barX()
        dragTabs(from = 1, to = 2)
        settle()
        val centred = barX()
        assertEquals(middle(), centred, 1f)

        dragTabs(from = 2, to = 1)

        assertEquals(Panel.Nearby, model.panel)
        assertGlides("Closing Settings", centred, beside, listOf(barX()) + frames(30))
    }

    @Test
    fun aDragTowardSettingsThatComesBackNeverMovesTheBar() {
        mount()
        val beside = barX()
        val maps = tab(1)
        val settings = tab(2)

        press(maps)
        assertStill("Toward Settings", beside, glide(settings))
        assertStill("Back to Maps", beside, glide(maps))
        lift()

        assertEquals(Panel.Nearby, model.panel)
        assertStill("After the lift", beside, frames(30))
    }

    @Test
    fun aFingerReturningMidGlideStopsTheBarThereAndAReversalFinishesBesideThePane() {
        mount()
        val beside = barX()
        dragTabs(from = 1, to = 2)
        val centred = middle()
        frames(2)

        press(tab(2))
        frame() // the frame already scheduled when the finger landed
        val caught = barX()
        assertTrue("Expected to catch the bar mid-glide: $caught", caught < beside - 8f && caught > centred + 8f)
        assertStill("Caught bar", caught, frames(20))
        assertStill("Caught bar under a drag", caught, glide(tab(1)))
        lift()

        assertEquals(Panel.Nearby, model.panel)
        frames(30)
        assertEquals(beside, barX(), 1f)
    }

    @Test
    fun rightToLeftMirrorsThePaneAndTheGlide() {
        mount(rightToLeft = true)
        val beside = barX()
        assertTrue("The pane is on the right in RTL: $beside", beside < middle() - 150f)

        dragTabs(from = 1, to = 2)

        assertEquals(Panel.Settings, model.panel)
        assertGlides("Committing Settings in RTL", beside, middle(), listOf(barX()) + frames(30))
    }

    @Test
    fun reducedMotionAlignsAtOnce() {
        mount(reducedMotion = true)
        val beside = barX()

        dragTabs(from = 1, to = 2)
        frames(3) // the commit, then its layout; a glide would still be far out
        assertStill("Centred at once", middle(), frames(4))

        ui.runOnUiThread { model.back() }
        frames(3)
        assertStill("Beside the pane at once", beside, frames(4))
    }

    @Test
    fun aTapOrPanRunsNoFramesWhileTheBarHasNowhereToGo() {
        val touch = ScreenTouch()
        var side by mutableStateOf(0.dp) // what a phone always asks for
        lateinit var shown: AnimationState<Dp, *>
        host.get().setContent {
            shown = rememberBarSide(side, 900.dp, touch, reducedMotion = false) as AnimationState<Dp, *>
            Box(Modifier.fillMaxSize().watchTouch(touch))
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        settle()

        fun assertIdleThroughATapAndAPan() {
            for (travel in listOf(0f, 80f)) {
                ui.onRoot().performTouchInput { down(center) }
                frame()
                assertFalse("Running under a resting finger", shown.isRunning)
                if (travel != 0f) ui.onRoot().performTouchInput { moveBy(Offset(travel, 0f)) }
                frame()
                assertFalse("Running under a panning finger", shown.isRunning)
                lift()
                repeat(3) {
                    assertFalse("Running after the lift", shown.isRunning)
                    frame()
                }
            }
        }
        assertIdleThroughATapAndAPan()

        // A real move does run, so the checks above can see one; at rest beside the pane it is idle again.
        ui.runOnUiThread { side = 425.dp }
        repeat(3) { frame() }
        assertTrue("A pane must still move the bar", shown.isRunning)
        settle()
        assertEquals(425.dp, shown.value)
        assertIdleThroughATapAndAPan()
        assertEquals(425.dp, shown.value)
    }

    @Test
    @Config(qualifiers = "w412dp-h892dp-mdpi")
    fun aPhoneBarStaysWhereItIs() {
        mount()
        val rest = barX()
        assertEquals(middle(), rest, 1f)

        dragTabs(from = 1, to = 2)
        assertEquals(Panel.Settings, model.panel)
        assertStill("Opening Settings", rest, frames(30))

        ui.runOnUiThread { model.back() }
        assertStill("Closing Settings", rest, frames(30))
    }
}
