package app.omniroute.santiago.ui.glass

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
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

/** The group as a host uses it. The test is the map: it says when GL may show a surface, and when no longer. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp-mdpi")
class GlassExitGroupTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var glass: GlassRegistry

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        host.pause().stop().destroy()
    }

    private fun show(enabled: Boolean = true, content: @Composable () -> Unit) {
        host.get().setContent {
            GlassHost {
                glass = LocalGlassRegistry.current!!
                CompositionLocalProvider(LocalLiquidGlassEnabled provides enabled, content = content)
            }
        }
        ui.waitForIdle()
    }

    @Composable
    private fun Control(kind: GlassKind) {
        val registration = rememberGlassRegistration(kind, 20.dp)
        Spacer(Modifier.size(200.dp, 48.dp).then(registration.modifier))
    }

    @Test
    fun theCompositionWithoutTheControlsAlreadyKnowsAndTheLastOneLeavesAFrameLater() {
        val group = GlassExitGroup()
        var shown by mutableStateOf(true)
        val gone = ArrayList<Boolean>()
        show {
            if (shown) {
                CompositionLocalProvider(LocalGlassExitGroup provides group) {
                    Column {
                        Control(GlassKind.BAR)
                        Control(GlassKind.PILL)
                    }
                }
            } else {
                gone += group.pending
            }
        }
        val (bar, locate) = glass.registered.toList()
        assertFalse("no map draws them", group.pending)
        for (entry in listOf(bar, locate)) entry.hold()
        glass.showLive(setOf(bar.id))
        assertTrue(group.pending)

        shown = false
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
        assertFalse(bar.live.value)
        assertEquals("the first frame without them", listOf(true), gone)

        bar.release()
        ui.waitForIdle()
        assertTrue("the other one is still on the map", group.pending)
        locate.release()
        ui.waitForIdle()
        assertEquals("composed again once, to let go", listOf(true, false), gone)
    }

    @Test
    fun liveGlassAloneCountsUntilTheMapIsDetached() {
        val group = GlassExitGroup()
        show { CompositionLocalProvider(LocalGlassExitGroup provides group) { Control(GlassKind.BAR) } }
        val map = GlassRegistry.Listener { }
        glass.attach(map)
        glass.showLive(setOf(glass.registered.single().id))
        assertTrue(group.pending)
        glass.detach(map)
        assertFalse(group.pending)
    }

    @Test
    fun surfacesOutsideAGroupOrInAnotherOneAreNotCounted() {
        val group = GlassExitGroup()
        val other = GlassExitGroup()
        show {
            Column {
                Control(GlassKind.CARD)
                CompositionLocalProvider(LocalGlassExitGroup provides other) { Control(GlassKind.PILL) }
                CompositionLocalProvider(LocalGlassExitGroup provides group) { Control(GlassKind.BAR) }
            }
        }
        glass.registered.single { it.kind == GlassKind.CARD }.hold()
        assertFalse(group.pending)
        assertFalse(other.pending)
        glass.registered.single { it.kind == GlassKind.PILL }.hold()
        assertFalse(group.pending)
        assertTrue(other.pending)
    }

    @Test
    fun aSurfaceTakesItsGlassToTheGroupItIsGiven() {
        val first = GlassExitGroup()
        val second = GlassExitGroup()
        var group by mutableStateOf<GlassExitGroup?>(first)
        show { CompositionLocalProvider(LocalGlassExitGroup provides group) { Control(GlassKind.BAR) } }
        val entry = glass.registered.single()
        entry.hold()
        assertTrue(first.pending)

        group = second
        ui.waitForIdle()
        assertSame("a new group is no new surface", entry, glass.registered.single())
        assertFalse(first.pending)
        assertTrue(second.pending)
        group = null
        ui.waitForIdle()
        assertFalse(second.pending)
    }

    @Test
    fun withoutTheSettingThereIsNothingToWaitFor() {
        val group = GlassExitGroup()
        show(enabled = false) {
            CompositionLocalProvider(LocalGlassExitGroup provides group) { Control(GlassKind.BAR) }
        }
        assertTrue(glass.registered.isEmpty())
        assertFalse(group.pending)
    }
}
