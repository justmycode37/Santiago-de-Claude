package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.view.Window
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.kante.SharedRules
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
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
class MapSystemBarsTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        WindowCompat.setDecorFitsSystemWindows(activity.window, false)
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            host.pause().stop().destroy()
        }
    }

    private fun Bitmap.luma(x: Int, y: Int): Int {
        val p = getPixel(x, y)
        return (AndroidColor.red(p) + AndroidColor.green(p) + AndroidColor.blue(p)) / 3
    }

    private fun dispatchInsets(window: Window, top: Int, bottom: Int) {
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.statusBars(), Insets.of(0, top, 0, 0))
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, bottom))
                .build()
        ViewCompat.dispatchApplyWindowInsets(window.decorView, insets)
    }

    private fun renderMain(
        dark: Boolean,
        backdrop: Color,
        topInset: Int,
        bottomInset: Int,
    ): Bitmap {
        host.get().setContent {
            SantiagoTheme("en", dark = dark) {
                Box(Modifier.fillMaxSize().background(backdrop).testTag("scene")) {
                    MapSystemBars()
                }
            }
        }
        ui.runOnIdle { dispatchInsets(host.get().window, topInset, bottomInset) }
        ui.waitForIdle()
        return ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()
    }

    @Test
    fun barsAreOpaqueWithoutTail() {
        val inset = 24
        val sampleX = 200
        val lightBmp =
            renderMain(
                dark = false,
                backdrop = Color.Black,
                topInset = inset,
                bottomInset = inset,
            )
        assertEquals(252, lightBmp.luma(sampleX, 0))
        assertEquals(252, lightBmp.luma(sampleX, inset - 1))
        assertEquals(0, lightBmp.luma(sampleX, inset))
        assertEquals(252, lightBmp.luma(sampleX, lightBmp.height - 1))
        assertEquals(252, lightBmp.luma(sampleX, lightBmp.height - inset))
        assertEquals(0, lightBmp.luma(sampleX, lightBmp.height - inset - 1))

        val darkBmp = renderMain(dark = true, backdrop = Color.White, topInset = inset, bottomInset = inset)
        val darkOpaque = (0x1C + 0x1F + 0x24) / 3
        assertEquals(darkOpaque, darkBmp.luma(sampleX, 0))
        assertEquals(darkOpaque, darkBmp.luma(sampleX, inset - 1))
        assertEquals(255, darkBmp.luma(sampleX, inset))
        assertEquals(darkOpaque, darkBmp.luma(sampleX, darkBmp.height - 1))
        assertEquals(255, darkBmp.luma(sampleX, darkBmp.height - inset - 1))
    }

    @Test
    fun zeroInsetsDrawNothing() {
        val sampleX = 200
        val noBottom =
            renderMain(
                dark = false,
                backdrop = Color.Black,
                topInset = 24,
                bottomInset = 0,
            )
        assertTrue("Top should be drawn when top inset > 0", noBottom.luma(sampleX, 0) > 200)
        assertEquals("Bottom should draw nothing when nav inset is 0", 0, noBottom.luma(sampleX, noBottom.height - 1))
        assertEquals("Bottom region should stay bare", 0, noBottom.luma(sampleX, noBottom.height - 20))

        val none =
            renderMain(
                dark = true,
                backdrop = Color.White,
                topInset = 0,
                bottomInset = 0,
            )
        assertEquals(255, none.luma(sampleX, 0))
        assertEquals(255, none.luma(sampleX, none.height - 1))
    }

    @Test
    fun dialogWindowKeepsOpaqueBarsAndSystemIconFlags() {
        val inset = 24
        val sampleX = 200
        for (dark in listOf(false, true)) {
            var dialogWindow: Window? = null
            val backdrop = if (dark) Color.White else Color.Black
            val expectedOpaque = if (dark) (0x1C + 0x1F + 0x24) / 3 else 252
            val expectedBackdrop = if (dark) 255 else 0
            host.get().setContent {
                SantiagoTheme("en", dark = dark) {
                    Dialog(
                        onDismissRequest = {},
                        properties =
                            DialogProperties(
                                usePlatformDefaultWidth = false,
                                decorFitsSystemWindows = false,
                            ),
                    ) {
                        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
                        SideEffect { dialogWindow = window }
                        Box(Modifier.fillMaxSize().background(backdrop).testTag("dialog-scene")) {
                            MapSystemBars()
                        }
                    }
                }
            }
            ui.waitForIdle()
            val window = dialogWindow
            assertNotNull("Expected dialog window", window)
            ui.runOnIdle { dispatchInsets(window!!, inset, inset) }
            ui.waitForIdle()

            val controller = WindowCompat.getInsetsController(window!!, window.decorView)
            assertEquals("status icon flag dark=$dark", !dark, controller.isAppearanceLightStatusBars)
            assertEquals("nav icon flag dark=$dark", !dark, controller.isAppearanceLightNavigationBars)

            val bmp = ui.onNodeWithTag("dialog-scene").captureToImage().asAndroidBitmap()
            assertEquals("dialog top opaque dark=$dark", expectedOpaque, bmp.luma(sampleX, 0))
            assertEquals("dialog top edge dark=$dark", expectedOpaque, bmp.luma(sampleX, inset - 1))
            assertEquals("dialog top no tail dark=$dark", expectedBackdrop, bmp.luma(sampleX, inset))
            assertEquals("dialog bottom opaque dark=$dark", expectedOpaque, bmp.luma(sampleX, bmp.height - 1))
            assertEquals(
                "dialog bottom no tail dark=$dark",
                expectedBackdrop,
                bmp.luma(sampleX, bmp.height - inset - 1),
            )
        }
    }
}
