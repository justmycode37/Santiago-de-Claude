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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.search.SearchScreen
import kotlin.math.abs
import kotlin.math.roundToInt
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

/** What is left of Search under a page that opens over it. One pixel is one dp. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchGhostTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private lateinit var shell: SearchShellState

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

    private fun mount(dark: Boolean) {
        // Picking a home keeps the card small.
        model.search(start = false, role = "home")
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = dark) {
                    CompositionLocalProvider(LocalReducedMotion provides false) { Scene() }
                }
            }
        }
        ui.waitForIdle()
    }

    /** Search, or what is left of it, as the app puts them over its map. */
    @Composable
    private fun Scene() {
        val scope = rememberCoroutineScope()
        val search = model.panel as? Panel.Search
        // A page that opens over Search leaves it standing until it covers it.
        val open = search != null || model.panel == Panel.Saved
        val state = rememberSearchShell(open = search != null)
        SideEffect {
            shell = state
            state.aim(open = open, animate = true, scope = scope)
        }
        Box(Modifier.fillMaxSize().background(Color.White).drawBehind { drawMap() }.testTag("scene")) {
            if (search != null) {
                SearchScreen(model, search, Modifier.fillMaxSize(), category = null, shell = state, plated = true)
            } else if (state.visible) {
                SearchGhost(state)
            }
        }
    }

    /** Black and white lines. */
    private fun DrawScope.drawMap() {
        var x = 0f
        while (x < size.width) {
            drawRect(Color.Black, Offset(x, 0f), Size(8f, size.height))
            x += 16f
        }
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

    private fun levels(pixel: Int) = intArrayOf(pixel shr 16 and 0xFF, pixel shr 8 and 0xFF, pixel and 0xFF)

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

    private fun assertPictureKept(dark: Boolean) {
        mount(dark)
        val before = shot()
        ui.runOnIdle { model.push(Panel.Saved) }
        ui.waitForIdle()
        assertEquals("Search stands still under the page", 1f, shell.progress, 0f)
        assertTrue("The results were recorded", shell.panePicture.filled)
        assertTrue("The header was recorded", shell.headerPicture.filled)
        assertTrue("The card is part of the picture", differing(before.card(), shot().card()) <= 0.01f)
    }

    @Test fun thePictureLeftUnderAPageHasTheWholeCard() = assertPictureKept(dark = false)

    @Test fun thePictureLeftUnderAPageHasTheWholeCardInTheDark() = assertPictureKept(dark = true)
}
