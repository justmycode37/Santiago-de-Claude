package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import kotlin.math.abs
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

private const val SWITCH_TAG = "switch-under-test"

/** An off switch has to be seen as a control, with its thumb, on pale and dark surfaces alike. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
class SettingsSwitchContrastTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun settingsSwitchOffIsOutlinedOnEverySurfaceInBothThemes() {
        for (palette in listOf(LightSantiagoColors, DarkSantiagoColors)) {
            val tones = santiagoSwitchColors(palette)
            val pressedRow = palette.settingsFill.compositeOver(palette.settingsCard)
            for (surface in listOf(palette.settingsCard, palette.settingsBg, pressedRow, palette.rowBg)) {
                val ratio = chromeContrastRatio(tones.offOutline, surface)
                assertTrue("outline on $surface (dark=${palette.isDark}) $ratio", ratio >= 3f)
            }
            // Why the outline exists: the off track alone does not set the control apart from its card.
            assertTrue(chromeContrastRatio(tones.offTrack, palette.settingsCard) < 2f)

            val offTrack = tones.offTrack.compositeOver(palette.settingsCard)
            if (palette.isDark) {
                assertTrue(chromeContrastRatio(tones.thumb, offTrack) >= 4.5f)
                assertEquals(0f, tones.offThumbEdge.alpha, 0f)
            } else {
                assertTrue(chromeContrastRatio(tones.offThumbEdge, offTrack) >= 3f)
                assertTrue(chromeContrastRatio(tones.offThumbEdge, tones.thumb) >= 3f)
            }
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun settingsSwitchDrawsTheOutlineAndThumbEdgeOnlyWhileOff() {
        var dark by mutableStateOf(false)
        var checked by mutableStateOf(false)
        host.get().setContent {
            SantiagoTheme("en", dark) {
                Box(Modifier.background(santiagoColors.settingsCard)) {
                    key(dark, checked) {
                        SantiagoSwitch(
                            checked = checked,
                            onCheckedChange = null,
                            modifier = Modifier.testTag(SWITCH_TAG),
                        )
                    }
                }
            }
        }
        for (palette in listOf(LightSantiagoColors, DarkSantiagoColors)) {
            val tones = santiagoSwitchColors(palette)
            ui.runOnIdle {
                dark = palette.isDark
                checked = false
            }
            ui.waitForIdle()
            val off = pixels()
            assertPixel(tones.offOutline, off(18, 0))
            assertPixel(tones.thumb, off(15, 15))
            if (!palette.isDark) {
                // The top of the smaller off thumb is its edge, not white on pale.
                val edge = chromeContrastRatio(off(15, 3), Color.White)
                assertTrue("off thumb edge $edge", edge >= 2.5f)
            }

            ui.runOnIdle { checked = true }
            ui.waitForIdle()
            val on = pixels()
            assertPixel(tones.onTrack, on(18, 0))
            assertPixel(tones.onTrack, on(10, 15))
            assertPixel(tones.thumb, on(35, 15))
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun dayGlassSwitchIsPaleAndOutlinedWhileOffAndItsThumbTravels() {
        val palette = liquidGlassChromePalette(light = true)
        val tones = liquidGlassSwitchColors(palette, light = true)
        var checked by mutableStateOf(false)
        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalGlassLight provides true) {
                    Box(Modifier.background(Color.White)) {
                        key(checked) {
                            ChromeSwitch(
                                checked = checked,
                                palette = palette,
                                reducedMotion = true,
                                modifier = Modifier.testTag(SWITCH_TAG),
                                liquidGlass = true,
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        val off = pixels()
        assertPixel(tones.offHairline, off(20, 0))
        assertPixel(tones.thumb, off(13, 12))
        assertPixel(tones.offTrack, off(31, 12))

        ui.runOnIdle { checked = true }
        ui.waitForIdle()
        val on = pixels()
        assertPixel(tones.onTrack, on(10, 12))
        assertPixel(tones.thumb, on(29, 12))
    }

    private fun pixels(): (Int, Int) -> Color {
        val bitmap = ui.onNodeWithTag(SWITCH_TAG).captureToImage().asAndroidBitmap()
        return { x, y -> Color(bitmap.getPixel(x, y)) }
    }

    private fun assertPixel(expected: Color, actual: Color) {
        val off =
            maxOf(abs(expected.red - actual.red), abs(expected.green - actual.green), abs(expected.blue - actual.blue))
        assertTrue("expected $expected, drew $actual", off <= 4f / 255f)
    }
}
