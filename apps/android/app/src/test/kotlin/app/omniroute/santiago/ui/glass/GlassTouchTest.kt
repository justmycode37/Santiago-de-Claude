package app.omniroute.santiago.ui.glass

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.BAR_CURSOR_TAG
import app.omniroute.santiago.ui.BAR_SURFACE_TAG
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.MapBottomBar
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.barDragPosition
import app.omniroute.santiago.ui.barFocusX
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassTouchTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private var model: Planner? = null

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        model?.home()
        host.pause().stop().destroy()
    }

    // ---- the look a finger gives a surface ----

    @Test
    fun withoutSourcesThePressCountsAndTheFocusIsTheMiddle() {
        val touch = GlassTouch(GlassEntry(Any()), focus = null, pressure = null)
        assertTrue(touch.style(GlassKind.BAR, 30f, 1f, press = 0.4f))
        assertEquals(0.4f, touch.entry.press, 0f)
        assertEquals(0.5f, touch.entry.focusX, 0f)
        assertEquals(0.5f, touch.entry.focusY, 0f)
        assertFalse("nothing new", touch.style(GlassKind.BAR, 30f, 1f, press = 0.4f))
        assertFalse(touch.refresh())
    }

    @Test
    fun withoutStrengthTheFocusIsNotEvenRead() {
        var reads = 0
        var strength = 0f
        var at = Offset(0.2f, 0.5f)
        val touch =
            GlassTouch(
                GlassEntry(Any()),
                focus = {
                    reads++
                    at
                },
                pressure = { strength },
            )
        touch.style(GlassKind.BAR, 30f, 1f, press = 1f)
        assertEquals("the pressure stands in for the press", 0f, touch.entry.press, 0f)
        at = Offset(0.9f, 0.5f)
        assertFalse(touch.refresh())
        assertEquals(0, reads)

        strength = 0.5f
        assertTrue(touch.refresh())
        assertEquals(0.9f, touch.entry.focusX, 0f)
        assertEquals(0.5f, touch.entry.press, 0f)
        assertFalse(touch.refresh())
    }

    @Test
    fun aSpringPastItsEndsAndAPointThatIsNoneStayInRange() {
        var strength = 1.2f
        var at = Offset(1.4f, -0.3f)
        val touch = GlassTouch(GlassEntry(Any()), focus = { at }, pressure = { strength })
        touch.style(GlassKind.BAR, 30f, 1f, press = 0f)
        assertEquals(1f, touch.entry.press, 0f)
        assertEquals(1f, touch.entry.focusX, 0f)
        assertEquals(0f, touch.entry.focusY, 0f)
        at = Offset.Unspecified
        assertFalse("the last real point stays", touch.refresh())
        strength = Float.NaN
        assertTrue(touch.refresh())
        assertEquals(0f, touch.entry.press, 0f)
    }

    @Test
    fun theBarsFocusIsTheMiddleOfItsCursorOnTheFingersSide() {
        assertEquals(1f / 6f, barFocusX(0f, rtl = false), 1e-5f)
        assertEquals(0.5f, barFocusX(1f, rtl = false), 1e-5f)
        assertEquals(5f / 6f, barFocusX(0f, rtl = true), 1e-5f)
        for (rtl in listOf(false, true)) for (x in listOf(60f, 110f, 150f, 230f)) {
            assertEquals("x=$x rtl=$rtl", x / 300f, barFocusX(barDragPosition(x, 300f, rtl), rtl), 1e-4f)
        }
    }

    // ---- a surface that listens ----

    @Test
    fun theFingerReachesTheMapWithoutComposingOrLayingOutAndOnlyWhenItChangesTheGlass() {
        var registry: GlassRegistry? = null
        var x by mutableFloatStateOf(0.2f)
        var strength by mutableFloatStateOf(0f)
        var unrelated by mutableIntStateOf(0)
        var enabled by mutableStateOf(true)
        var reads = 0
        var compositions = 0
        var layouts = 0
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides enabled) {
                    val round = unrelated
                    SideEffect { compositions++ }
                    Box(
                        Modifier.liquidGlassSurface(
                                kind = GlassKind.BAR,
                                radius = 30.dp,
                                // New lambdas in every composition, as from a careless caller.
                                focus = {
                                    reads += 1 + round * 0
                                    Offset(x, 0.5f)
                                },
                                pressure = {
                                    reads += 1 + round * 0
                                    strength
                                },
                            )
                            .layout { measurable, constraints ->
                                layouts++
                                val placeable = measurable.measure(constraints)
                                layout(placeable.width, placeable.height) { placeable.place(0, 0) }
                            }
                            .size(300.dp, 60.dp),
                    )
                }
            }
        }
        ui.waitForIdle()
        val glass = registry!!
        val calls = mutableListOf<Boolean>()
        glass.attach { urgent -> calls += urgent }
        val entry = glass.registered.single()
        fun change(block: () -> Unit) {
            calls.clear()
            ui.runOnIdle { Snapshot.withMutableSnapshot(block) }
            ui.waitForIdle()
        }
        val composed = compositions
        val laidOut = layouts

        reads = 0
        change { x = 0.3f }
        assertEquals("a finger that bends nothing wakes nobody", 0, reads)
        assertTrue(calls.isEmpty())

        change {
            x = 0.4f
            strength = 0.6f
        }
        assertEquals("one snapshot for both", listOf(false), calls)
        assertEquals(0.4f, entry.focusX, 0f)
        assertEquals(0.6f, entry.press, 0f)
        change { x = 0.7f }
        assertEquals(listOf(false), calls)
        assertEquals(0.7f, entry.focusX, 0f)
        assertEquals(composed, compositions)
        assertEquals(laidOut, layouts)

        reads = 0
        change {}
        ui.mainClock.advanceTimeBy(1000L)
        ui.waitForIdle()
        assertEquals("held still, it is not asked again", 0, reads)
        assertTrue(calls.isEmpty())

        change { unrelated++ }
        assertTrue(compositions > composed)
        assertSame(entry, glass.registered.single())
        assertEquals("an unrelated composition keeps the finger", 0.7f, entry.focusX, 0f)
        assertEquals(0.6f, entry.press, 0f)
        assertTrue(calls.isEmpty())
        change { x = 0.1f }
        assertEquals("the new sources are heard", 0.1f, entry.focusX, 0f)

        change { enabled = false }
        assertTrue(glass.registered.isEmpty())
        reads = 0
        change {
            x = 0.9f
            strength = 1f
        }
        assertEquals("switched off, nothing listens", 0, reads)
        assertTrue(calls.isEmpty())
    }

    // ---- the bar ----

    private fun flushFrame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun rest() {
        flushFrame()
        ui.mainClock.advanceTimeBy(1700L)
        repeat(2) { flushFrame() }
    }

    private fun showBar(rtl: Boolean, reducedMotion: Boolean = false): GlassRegistry {
        host.get().getSharedPreferences(PrefsValues.FILE, 0).edit().clear().commit()
        val planner = Planner(host.get().application).also { model = it }
        planner.ready = true
        planner.settings.completeIntro()
        planner.settings.update(planner.settings.prefs.copy(alternativeSettings = true))
        var registry: GlassRegistry? = null
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides reducedMotion,
                            LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                        ) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(model = planner, overSheet = false)
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        return registry!!
    }

    /** Drags from the middle tab to the right, but not as far as the next one, and holds there. */
    private fun dragRight() {
        val width = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.width
        ui.onNodeWithContentDescription("Maps").performTouchInput {
            down(center)
            for (step in 1..4) moveTo(center + Offset(width * 0.03f * step, 0f))
        }
        rest()
    }

    private fun theGlassBulgesUnderTheLens(rtl: Boolean) {
        val glass = showBar(rtl)
        val entry = glass.registered.single { it.kind == GlassKind.BAR }
        assertEquals(0f, entry.press, 0f)

        // A finger resting on the chosen tab lifts no lens, and the bar does not light up as a whole.
        ui.onNodeWithContentDescription("Maps").performTouchInput { down(center) }
        repeat(6) { flushFrame() }
        assertEquals(0f, entry.press, 0f)
        ui.onNodeWithContentDescription("Maps").performTouchInput { cancel() }
        rest()

        dragRight()
        assertEquals(1f, entry.press, 0.01f)
        val cursor = ui.onNodeWithTag(BAR_CURSOR_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals(cursor.center.x, entry.left + (entry.right - entry.left) * entry.focusX, 2f)
        assertEquals(cursor.center.y, entry.top + (entry.bottom - entry.top) * entry.focusY, 2f)
        assertTrue("on the finger's side: ${entry.focusX}", entry.focusX > 0.55f)

        val calls = mutableListOf<Boolean>()
        glass.attach { urgent -> calls += urgent }
        calls.clear()
        rest()
        assertTrue("a finger held still asks for no frame", calls.isEmpty())

        ui.onNodeWithContentDescription("Maps").performTouchInput { up() }
        rest()
        assertSame(entry, glass.registered.single { it.kind == GlassKind.BAR })
        assertEquals(0f, entry.press, 0f)
        calls.clear()
        rest()
        assertTrue("nor does a bar at rest", calls.isEmpty())
    }

    @Test fun theBarsGlassBulgesUnderTheLens() = theGlassBulgesUnderTheLens(rtl = false)

    @Test fun theBarsGlassBulgesUnderTheLensInRtl() = theGlassBulgesUnderTheLens(rtl = true)

    @Test
    fun withReducedMotionTheBarsGlassStaysFlat() {
        val entry = showBar(rtl = false, reducedMotion = true).registered.single { it.kind == GlassKind.BAR }
        dragRight()
        assertEquals(0f, entry.press, 0f)
        assertEquals(0.5f, entry.focusX, 0f)
    }
}
