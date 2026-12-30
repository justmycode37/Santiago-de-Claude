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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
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

    private val worstBackdrops =
        listOf(
            Color(0xFF000000),
            Color(0xFFFFFFFF),
            Color(0xFFFF0000),
            Color(0xFF00FF00),
            Color(0xFF0000FF),
            Color(0xFFFFFF00),
            Color(0xFF00FFFF),
            Color(0xFFFF00FF),
        )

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

    private fun contrast(fg: Color, bg: Color): Float {
        val la = fg.luminance()
        val lb = bg.luminance()
        return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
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
        glassEnabled: Boolean,
        glassLight: Boolean,
        backdrop: Color,
        topInset: Int,
        bottomInset: Int,
    ): Bitmap {
        host.get().setContent {
            SantiagoTheme("en", dark = dark) {
                CompositionLocalProvider(
                    LocalLiquidGlassEnabled provides glassEnabled,
                    LocalGlassLight provides glassLight,
                ) {
                    Box(Modifier.fillMaxSize().background(backdrop).testTag("scene")) {
                        MapSystemBars()
                    }
                }
            }
        }
        ui.runOnIdle { dispatchInsets(host.get().window, topInset, bottomInset) }
        ui.waitForIdle()
        return ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()
    }

    @Test
    fun fadeCurveMaintainsDenseLegibleCoverageAndSmoothTail() {
        assertTrue(MAP_SYSTEM_BAR_FADE_TAIL in 12.dp..22.dp)
        assertTrue(MAP_SYSTEM_BAR_EDGE_ALPHA < 1f)
        assertTrue(MAP_SYSTEM_BAR_INSET_ALPHA >= 0.90f)
        assertEquals(0f, mapSystemBarFadeAlpha(distanceFromEdgePx = 0f, insetPx = 0f, tailPx = 18f), 0f)
        assertEquals(0f, mapSystemBarFadeAlpha(distanceFromEdgePx = 12f, insetPx = 0f, tailPx = 18f), 0f)

        val insetPx = 24f
        val tailPx = MAP_SYSTEM_BAR_FADE_TAIL.value
        val total = (insetPx + tailPx).toInt()
        var previous = mapSystemBarFadeAlpha(0f, insetPx, tailPx)
        assertEquals(MAP_SYSTEM_BAR_EDGE_ALPHA, previous, 0.0001f)
        for (d in 1..total) {
            val current = mapSystemBarFadeAlpha(d.toFloat(), insetPx, tailPx)
            assertTrue(
                "Expected monotonic non-increasing alpha at $d ($current > $previous)",
                current <= previous + 0.0001f,
            )
            assertTrue("Expected no abrupt drop at $d (step=${previous - current})", previous - current <= 0.10f)
            previous = current
        }
        assertEquals(0f, mapSystemBarFadeAlpha(insetPx + tailPx, insetPx, tailPx), 0.0001f)
        assertEquals(0f, mapSystemBarFadeAlpha(insetPx + tailPx + 5f, insetPx, tailPx), 0.0001f)

        val insetSamples = floatArrayOf(0f, 0.25f, 0.5f, 0.75f, 1f)
        for (bg in worstBackdrops) {
            for (fraction in insetSamples) {
                val alpha = mapSystemBarFadeAlpha(insetPx * fraction, insetPx, tailPx)
                val lightComposite = LightSantiagoColors.pageBg.copy(alpha = alpha).compositeOver(bg)
                assertTrue(
                    "Light clock contrast low over $bg at $fraction",
                    contrast(Color.Black, lightComposite) >= 15f,
                )
                // Measured light gesture handle tone from candidate01-light/map.png (#656565).
                assertTrue(
                    "Light handle contrast low over $bg at $fraction",
                    contrast(Color(0xFF656565), lightComposite) >= 4.5f,
                )

                val darkComposite = DarkSantiagoColors.pageBg.copy(alpha = alpha).compositeOver(bg)
                assertTrue(
                    "Dark clock contrast low over $bg at $fraction",
                    contrast(Color.White, darkComposite) >= 12f,
                )
                // Measured dark gesture handle tone from candidate01-dark/map.png (#EDEDEE).
                assertTrue(
                    "Dark handle contrast low over $bg at $fraction",
                    contrast(Color(0xFFEDEDEE), darkComposite) >= 10f,
                )
            }
        }
    }

    @Test
    fun glassFadeWorksInLightAndDarkAppThemesRegardlessOfGlassTone() {
        val inset = 24
        val tail = MAP_SYSTEM_BAR_FADE_TAIL.value.toInt()
        val sampleX = 200

        // Light app theme with mismatched dark glass tone over pure black (worst satellite case).
        val lightBmp =
            renderMain(
                dark = false,
                glassEnabled = true,
                glassLight = false,
                backdrop = Color.Black,
                topInset = inset,
                bottomInset = inset,
            )
        val h = lightBmp.height
        val lightOpaque = 252
        assertTrue(
            "Light top edge should stay dense yet translucent: ${lightBmp.luma(sampleX, 0)}",
            lightBmp.luma(sampleX, 0) in 230 until lightOpaque,
        )
        assertTrue(
            "Light top inset end should stay high: ${lightBmp.luma(sampleX, inset - 1)}",
            lightBmp.luma(sampleX, inset - 1) >= 220,
        )
        assertTrue(
            "Light bottom edge should stay dense yet translucent: ${lightBmp.luma(sampleX, h - 1)}",
            lightBmp.luma(sampleX, h - 1) in 230 until lightOpaque,
        )
        assertTrue(
            "Light bottom inset end should stay high: ${lightBmp.luma(sampleX, h - inset)}",
            lightBmp.luma(sampleX, h - inset) >= 220,
        )
        for (y in 0 until inset + tail) {
            assertTrue(
                "Light top cutoff too sharp at y=$y: ${lightBmp.luma(sampleX, y)} -> ${lightBmp.luma(sampleX, y + 1)}",
                abs(lightBmp.luma(sampleX, y) - lightBmp.luma(sampleX, y + 1)) <= 24,
            )
            assertTrue(
                "Light top should not rise at y=$y",
                lightBmp.luma(sampleX, y + 1) <= lightBmp.luma(sampleX, y) + 1,
            )
            val by = h - 1 - y
            assertTrue(
                "Light bottom cutoff too sharp at y=$by: ${lightBmp.luma(sampleX, by)} -> ${lightBmp.luma(sampleX, by - 1)}",
                abs(lightBmp.luma(sampleX, by) - lightBmp.luma(sampleX, by - 1)) <= 24,
            )
            assertTrue(
                "Light bottom should not rise at y=$by",
                lightBmp.luma(sampleX, by - 1) <= lightBmp.luma(sampleX, by) + 1,
            )
        }
        assertEquals("Light top past tail should be bare map", 0, lightBmp.luma(sampleX, inset + tail + 1))
        assertEquals("Light bottom past tail should be bare map", 0, lightBmp.luma(sampleX, h - inset - tail - 2))

        // Dark app theme with mismatched light glass tone over pure white (worst bright case).
        val darkBmp =
            renderMain(
                dark = true,
                glassEnabled = true,
                glassLight = true,
                backdrop = Color.White,
                topInset = inset,
                bottomInset = inset,
            )
        val darkOpaque = (0x1C + 0x1F + 0x24) / 3
        assertTrue(
            "Dark top edge should stay dense yet translucent: ${darkBmp.luma(sampleX, 0)}",
            darkBmp.luma(sampleX, 0) in (darkOpaque + 1)..55,
        )
        assertTrue(
            "Dark top inset end should stay dark: ${darkBmp.luma(sampleX, inset - 1)}",
            darkBmp.luma(sampleX, inset - 1) <= 65,
        )
        assertTrue(
            "Dark bottom edge should stay dense yet translucent: ${darkBmp.luma(sampleX, h - 1)}",
            darkBmp.luma(sampleX, h - 1) in (darkOpaque + 1)..55,
        )
        assertTrue(
            "Dark bottom inset end should stay dark: ${darkBmp.luma(sampleX, h - inset)}",
            darkBmp.luma(sampleX, h - inset) <= 65,
        )
        for (y in 0 until inset + tail) {
            assertTrue(
                "Dark top cutoff too sharp at y=$y: ${darkBmp.luma(sampleX, y)} -> ${darkBmp.luma(sampleX, y + 1)}",
                abs(darkBmp.luma(sampleX, y) - darkBmp.luma(sampleX, y + 1)) <= 24,
            )
            assertTrue("Dark top should not dip at y=$y", darkBmp.luma(sampleX, y + 1) + 1 >= darkBmp.luma(sampleX, y))
            val by = h - 1 - y
            assertTrue(
                "Dark bottom cutoff too sharp at y=$by: ${darkBmp.luma(sampleX, by)} -> ${darkBmp.luma(sampleX, by - 1)}",
                abs(darkBmp.luma(sampleX, by) - darkBmp.luma(sampleX, by - 1)) <= 24,
            )
            assertTrue(
                "Dark bottom should not dip at y=$by",
                darkBmp.luma(sampleX, by - 1) + 1 >= darkBmp.luma(sampleX, by),
            )
        }
        assertEquals("Dark top past tail should be bare map", 255, darkBmp.luma(sampleX, inset + tail + 1))
        assertEquals("Dark bottom past tail should be bare map", 255, darkBmp.luma(sampleX, h - inset - tail - 2))
    }

    @Test
    fun nonGlassAndHighContrastKeepOpaqueBarsWithoutTail() {
        val inset = 24
        val sampleX = 200
        val offBmp =
            renderMain(
                dark = false,
                glassEnabled = false,
                glassLight = true,
                backdrop = Color.Black,
                topInset = inset,
                bottomInset = inset,
            )
        assertEquals(252, offBmp.luma(sampleX, 0))
        assertEquals(252, offBmp.luma(sampleX, inset - 1))
        assertEquals(0, offBmp.luma(sampleX, inset))
        assertEquals(252, offBmp.luma(sampleX, offBmp.height - 1))
        assertEquals(252, offBmp.luma(sampleX, offBmp.height - inset))
        assertEquals(0, offBmp.luma(sampleX, offBmp.height - inset - 1))

        val activity = host.get()
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        activity.setContent {
            SantiagoTheme("en", dark = true) {
                ProvideLiquidGlassPreference(
                    settings = settings,
                    policyOverride = LiquidGlassPolicy(highContrastActive = true),
                ) {
                    Box(Modifier.fillMaxSize().background(Color.White).testTag("scene")) {
                        MapSystemBars()
                    }
                }
            }
        }
        ui.runOnIdle { dispatchInsets(activity.window, inset, inset) }
        ui.waitForIdle()
        val hcBmp = ui.onNodeWithTag("scene").captureToImage().asAndroidBitmap()
        val darkOpaque = (0x1C + 0x1F + 0x24) / 3
        assertEquals(darkOpaque, hcBmp.luma(sampleX, 0))
        assertEquals(darkOpaque, hcBmp.luma(sampleX, inset - 1))
        assertEquals(255, hcBmp.luma(sampleX, inset))
        assertEquals(darkOpaque, hcBmp.luma(sampleX, hcBmp.height - 1))
        assertEquals(255, hcBmp.luma(sampleX, hcBmp.height - inset - 1))
    }

    @Test
    fun zeroInsetsDrawNothing() {
        val sampleX = 200
        val noBottom =
            renderMain(
                dark = false,
                glassEnabled = true,
                glassLight = true,
                backdrop = Color.Black,
                topInset = 24,
                bottomInset = 0,
            )
        assertTrue("Top should still fade when top inset > 0", noBottom.luma(sampleX, 0) > 200)
        assertEquals("Bottom should draw nothing when nav inset is 0", 0, noBottom.luma(sampleX, noBottom.height - 1))
        assertEquals("Bottom region should stay bare", 0, noBottom.luma(sampleX, noBottom.height - 20))

        val none =
            renderMain(
                dark = true,
                glassEnabled = true,
                glassLight = false,
                backdrop = Color.White,
                topInset = 0,
                bottomInset = 0,
            )
        assertEquals(255, none.luma(sampleX, 0))
        assertEquals(255, none.luma(sampleX, none.height - 1))
    }

    @Test
    fun dialogWindowKeepsOpaqueBarsAndSystemIconFlagsEvenWithGlassOn() {
        val inset = 24
        val sampleX = 200
        for (dark in listOf(false, true)) {
            var dialogWindow: Window? = null
            val backdrop = if (dark) Color.White else Color.Black
            val expectedOpaque = if (dark) (0x1C + 0x1F + 0x24) / 3 else 252
            val expectedBackdrop = if (dark) 255 else 0
            host.get().setContent {
                SantiagoTheme("en", dark = dark) {
                    CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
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
