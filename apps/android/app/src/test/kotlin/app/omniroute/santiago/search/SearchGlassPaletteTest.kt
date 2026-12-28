package app.omniroute.santiago.search

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SearchGlassPaletteTest {
    private fun contrast(fg: Color, bg: Color): Float {
        val la = fg.compositeOver(bg).luminance()
        val lb = bg.luminance()
        return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
    }

    private fun glassSurface(mapHex: Int, kind: GlassKind, light: Boolean): Color {
        val linear =
            floatArrayOf(
                GlassOptics.toLinear(((mapHex shr 16) and 0xFF) / 255f),
                GlassOptics.toLinear(((mapHex shr 8) and 0xFF) / 255f),
                GlassOptics.toLinear((mapHex and 0xFF) / 255f),
            )
        val out = FloatArray(3)
        GlassOptics.interiorSrgb(linear, GlassMaterial.of(kind, GlassStyle.LIVE.copy(light = light)), out)
        return Color(out[0].coerceIn(0f, 1f), out[1].coerceIn(0f, 1f), out[2].coerceIn(0f, 1f), 1f)
    }

    @Test
    fun noArgDefaultMatchesDarkGlassAndSettingsToneOverrideIgnoresBaseTheme() {
        val lightBase = searchPalette(dark = false)
        val darkBase = searchPalette(dark = true)

        // Non-glass palettes stay unchanged.
        assertFalse(lightBase.dark)
        assertEquals(Color(0xFF1C1C1E), lightBase.barText)
        assertEquals(Color(0xFF6C6C70), lightBase.barSecondary)
        assertTrue(darkBase.dark)
        assertEquals(Color.White, darkBase.barText)
        assertEquals(Color(0xFFAEAEB2), darkBase.barSecondary)

        // No-arg default preserves dark glass regardless of base theme.
        assertEquals(liquidGlassSearchPalette(lightBase, light = false), liquidGlassSearchPalette(lightBase))
        assertEquals(liquidGlassSearchPalette(darkBase, light = false), liquidGlassSearchPalette(darkBase))

        // Light tone override over dark app theme still supplies crisp light glass ink and dark=false pin flag.
        val lightOverDark = liquidGlassSearchPalette(darkBase, light = true)
        val lightOverLight = liquidGlassSearchPalette(lightBase, light = true)
        for (p in listOf(lightOverDark, lightOverLight)) {
            assertFalse(p.dark)
            assertEquals(Color(0xFF1A1D21), p.barText)
            assertEquals(Color(0xFF31353D), p.barSecondary)
            assertEquals(Color(0xFFF6F8FB), p.barBg)
        }

        // Dark tone override over light app theme still supplies white ink and dark=true pin flag.
        val darkOverLight = liquidGlassSearchPalette(lightBase, light = false)
        assertTrue(darkOverLight.dark)
        assertEquals(Color.White, darkOverLight.barText)
    }

    @Test
    fun dayAndNightGlassSearchPalettesClearContrastAcrossDarkBusyAndBrightMaps() {
        val lightGlass = liquidGlassSearchPalette(searchPalette(dark = true), light = true)
        val darkGlass = liquidGlassSearchPalette(searchPalette(dark = false), light = false)
        val mapTiles =
            intArrayOf(
                0x000000,
                0x141820,
                0x0B3B17,
                0x0B2D5C,
                0x4A0D12,
                0x7F7F7F,
                0xFFE9A6,
                0xD8EDC9,
                0xF2EFE9,
                0xFFFFFF,
            )

        for (kind in listOf(GlassKind.PILL, GlassKind.CARD)) {
            for (tile in mapTiles) {
                val lBg = glassSurface(tile, kind, light = true)
                for (ink in
                    listOf(
                        lightGlass.barText,
                        lightGlass.barSecondary,
                        lightGlass.accentInk,
                        lightGlass.alert,
                        lightGlass.openGreen,
                    )) {
                    assertTrue(
                        "light $kind tile=#%06X ink=$ink cr=${contrast(ink, lBg)}".format(tile),
                        contrast(ink, lBg) >= 4.5f,
                    )
                }
                val lPressed = lightGlass.pressed.compositeOver(lBg)
                assertTrue(contrast(lightGlass.barText, lPressed) >= 4.5f)
                assertTrue(contrast(lightGlass.barSecondary, lPressed) >= 4.5f)
                assertTrue(contrast(lightGlass.accentInk, lPressed) >= 4.5f)
                assertTrue(contrast(lightGlass.clearBg, lBg) >= 3.0f)
                assertTrue(contrast(lightGlass.barBg, lightGlass.clearBg) >= 4.5f)
                assertTrue(contrast(Color(lightGlass.navy), lBg) >= 3.0f)
                assertTrue(contrast(Color.White, Color(lightGlass.navy)) >= 4.5f)
                assertTrue(contrast(Color(lightGlass.you), lBg) >= 3.0f)

                val dBg = glassSurface(tile, kind, light = false)
                for (ink in listOf(darkGlass.barText, darkGlass.barSecondary, darkGlass.accentInk)) {
                    assertTrue(
                        "dark $kind tile=#%06X ink=$ink cr=${contrast(ink, dBg)}".format(tile),
                        contrast(ink, dBg) >= 4.5f,
                    )
                }
                assertTrue(contrast(darkGlass.clearBg, dBg) >= 3.0f)
                assertTrue(contrast(darkGlass.barBg, darkGlass.clearBg.compositeOver(dBg)) >= 4.5f)
                assertTrue(contrast(Color.White, Color(darkGlass.navy)) >= 4.5f)
                assertTrue(contrast(Color(darkGlass.you), dBg) >= 3.0f)
            }
        }

        // Zero-tint light glass edge backdrop and worst-case dark glass backdrop.
        val zeroTintLight = Color(0xFFC3C3C3)
        for (ink in
            listOf(
                lightGlass.barText,
                lightGlass.barSecondary,
                lightGlass.accentInk,
                lightGlass.alert,
                lightGlass.openGreen,
            )) {
            assertTrue(contrast(ink, zeroTintLight) >= 4.5f)
        }
        assertTrue(contrast(lightGlass.clearBg, zeroTintLight) >= 3.0f)

        val worstDark = Color(0xFF555555)
        assertTrue(contrast(darkGlass.barText, worstDark) >= 7.0f)
        assertTrue(contrast(darkGlass.barSecondary, worstDark) >= 4.75f)
        assertTrue(contrast(darkGlass.accentInk, worstDark) >= 4.5f)
        assertTrue(contrast(darkGlass.clearBg, worstDark) >= 3.0f)
    }
}
