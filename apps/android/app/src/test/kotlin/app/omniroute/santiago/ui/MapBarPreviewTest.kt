package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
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

/** Which map view the bar asks for under a finger. Every change of it loads a map style, so each one is counted. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapBarPreviewTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private val peek = SettingsPeekState()
    private var preview: Boolean? = null

    /** The views the map was in, one after another, as the app works them out. */
    private val views = mutableListOf<Boolean>()
    private var satellite = Offset.Zero
    private var maps = Offset.Zero
    private var settings = Offset.Zero
    private var finger = Offset.Zero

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

    private fun mount(satelliteView: Boolean) {
        model.selectMap(satelliteView)
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true, LocalReducedMotion provides false) {
                SantiagoTheme("en", dark = false) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                        MapBottomBar(
                            model = model,
                            onPreviewMapView = { preview = it },
                            peekState = peek,
                            peekScope = rememberCoroutineScope(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        fun tab(label: String) = ui.onNodeWithContentDescription(label).fetchSemanticsNode().boundsInRoot.center
        satellite = tab("Satellite")
        maps = tab("Maps")
        settings = tab("Settings")
        views += satelliteView
        ui.mainClock.autoAdvance = false
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
        val shown = preview ?: model.satellite
        if (shown != views.last()) views += shown
    }

    private fun press(at: Offset) {
        finger = at
        ui.onRoot().performTouchInput { down(at) }
        frame()
    }

    private fun glide(to: Offset, steps: Int) {
        val from = finger
        for (i in 1..steps) {
            finger = from + (to - from) * (i / steps.toFloat())
            ui.onRoot().performTouchInput { moveTo(finger) }
            frame()
        }
    }

    private fun rest(ms: Long) = repeat((ms / 16L).toInt() + 1) { frame() }

    private fun lift() {
        ui.onRoot().performTouchInput { up() }
        rest(900L)
    }

    @Test
    fun brushingPastSatelliteOnTheWayUpFromMapsLoadsNothing() {
        mount(satelliteView = false)
        // From the Satellite tab into Maps and up into the layers: the plain map all along.
        press(satellite)
        glide(maps, steps = 10)
        glide(maps - Offset(0f, 56f), steps = 12)
        lift()
        assertEquals(listOf(false), views)
        assertFalse(model.satellite)

        // Slowly, too: a finger on the move does not rest there. (The tap puts the layers away.)
        ui.onRoot().performTouchInput {
            down(maps)
            up()
        }
        rest(900L)
        press(satellite)
        glide(maps, steps = 30)
        lift()
        assertEquals(listOf(false), views)
        assertFalse(model.satellite)
    }

    @Test
    fun aSwipeAcrossMapsFromSatelliteToSettingsKeepsTheSatelliteView() {
        mount(satelliteView = true)
        press(satellite)
        glide(settings, steps = 8)
        lift()
        assertEquals(Panel.Settings, model.panel)
        assertEquals(listOf(true), views)
        assertNull(preview)
    }

    @Test
    fun aFingerThatRestsOnSatelliteSeesItAndTheMapComesBackWithoutAChoice() {
        mount(satelliteView = false)
        press(maps)
        glide(satellite, steps = 8)
        assertEquals("not yet", listOf(false), views)
        rest(VIEW_PREVIEW_MS)
        assertEquals("a deliberate look", listOf(false, true), views)
        assertFalse("which chooses nothing", model.satellite)
        glide(maps, steps = 8)
        rest(MAPS_PREVIEW_MS)
        assertEquals(listOf(false, true, false), views)
        lift()
        assertEquals(listOf(false, true, false), views)
        assertFalse(model.satellite)
    }

    @Test
    fun choosingATabChangesTheViewOnce() {
        mount(satelliteView = false)
        ui.onRoot().performTouchInput {
            down(satellite)
            up()
        }
        rest(900L)
        assertTrue(model.satellite)
        assertEquals("a tap", listOf(false, true), views)

        press(satellite)
        glide(maps, steps = 10)
        lift()
        assertFalse(model.satellite)
        assertEquals("a drag back to Maps", listOf(false, true, false), views)

        press(maps)
        glide(satellite, steps = 8)
        rest(VIEW_PREVIEW_MS)
        lift()
        assertTrue(model.satellite)
        assertEquals("previewed, then chosen", listOf(false, true, false, true), views)
        assertNull(preview)
    }

    @Test
    fun aCancelledTouchForgetsWhatItWasWaitingFor() {
        mount(satelliteView = false)
        press(maps)
        glide(satellite, steps = 8)
        ui.onRoot().performTouchInput { cancel() }
        rest(900L)
        assertEquals(listOf(false), views)
        assertNull(preview)
        assertFalse(model.satellite)
    }
}
