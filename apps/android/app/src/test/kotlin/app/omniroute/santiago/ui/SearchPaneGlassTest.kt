package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassExitGroup
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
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
 * The results' card over glass that the map is slow to take away. The test is the map ([GlassEntry.hold] and
 * [GlassEntry.release]) and decides what is in the card. One pixel is one dp.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchPaneGlassTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var glass: GlassRegistry
    private lateinit var shell: SearchShellState
    private lateinit var scope: CoroutineScope

    /** Nothing is typed: the card claims glass. */
    private var resting by mutableStateOf(true)
    private var rows by mutableIntStateOf(240)
    private var room by mutableIntStateOf(600)

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true, LocalLiquidGlassEnabled provides true) {
                GlassHost {
                    glass = LocalGlassRegistry.current!!
                    shell = rememberSearchShell(open = true)
                    scope = rememberCoroutineScope()
                    CompositionLocalProvider(LocalGlassExitGroup provides shell.paneGlass) {
                        Box(
                            Modifier.heightIn(max = room.dp)
                                .searchShellPane(shell)
                                .coverPaneGlass(shell, live = resting)
                                .searchPaneSurface(shell, live = resting, minBody = 0.62f, dense = !resting)
                                .size(300.dp, rows.dp),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        host.pause().stop().destroy()
    }

    private val height: Float
        get() = requireNotNull(shell.pane).height

    private fun change(what: () -> Unit) {
        ui.runOnUiThread(what)
        ui.waitForIdle()
    }

    /** The map draws the card's glass from now on. */
    private fun drawn(): GlassEntry = glass.registered.single().also { change { it.hold() } }

    @Test
    fun theFirstLetterShrinksTheCardOnlyOnceNoGlassWouldBeLeftBelowIt() {
        val old = drawn()
        change {
            resting = false
            rows = 100
        }
        assertTrue("Typed rows claim no glass", glass.registered.isEmpty())
        assertEquals("The map still shows it", 240f, height, 0f)

        change { rows = 300 }
        assertEquals("More rows get their room at once", 300f, height, 0f)
        change { rows = 100 }
        assertEquals(240f, height, 0f)

        change { old.release() }
        assertEquals("Now nothing is under the card any more", 100f, height, 0f)
        change { rows = 60 }
        assertEquals("And nothing holds it later", 60f, height, 0f)
    }

    @Test
    fun aCardWhoseGlassWasNeverDrawnFollowsItsRowsAtOnce() {
        change {
            resting = false
            rows = 100
        }
        assertEquals(100f, height, 0f)
    }

    @Test
    fun typingAndClearingFasterThanTheMapKeepsTheCardInPlace() {
        val first = drawn()
        change {
            resting = false
            rows = 100
        }
        change {
            resting = true
            rows = 240
        }
        assertEquals(240f, height, 0f)
        val second = drawn()
        assertNotSame(first, second)
        change { first.release() }
        change {
            resting = false
            rows = 100
        }
        assertEquals("The glass of the second time is still there", 240f, height, 0f)
        change { second.release() }
        assertEquals(100f, height, 0f)
    }

    @Test
    fun aWaitingCardStillFitsAboveTheKeyboard() {
        val old = drawn()
        change {
            resting = false
            rows = 100
            room = 200
        }
        assertEquals(200f, height, 0f)
        change { old.release() }
        assertEquals(100f, height, 0f)
    }

    @Test
    fun withoutMotionTheCardGoesInOneStepButStillNotBeforeTheGlass() {
        val old = drawn()
        change { shell.aim(open = false, animate = false, scope = scope) }
        assertEquals("The plate changes places at once", 0f, shell.progress, 0f)
        assertEquals("The card covers the glass", 1f, shell.paneProgress, 0f)
        assertTrue(shell.visible)
        change { resting = false }
        assertEquals(1f, shell.paneProgress, 0f)
        change { old.release() }
        assertEquals(0f, shell.paneProgress, 0f)
        assertFalse(shell.visible)
    }
}
