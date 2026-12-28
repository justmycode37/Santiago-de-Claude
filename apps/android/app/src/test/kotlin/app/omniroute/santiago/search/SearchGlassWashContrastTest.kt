package app.omniroute.santiago.search

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.bodyAt
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Text and touch response on the washes of Search over dark Liquid Glass. */
class SearchGlassWashContrastTest {
    private fun contrast(fg: Color, bg: Color): Float {
        val la = fg.compositeOver(bg).luminance()
        val lb = bg.luminance()
        return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
    }

    /** The brightest measured live glass, the darkest map, and the frosted fallback over a white map. */
    private fun nightSurfaces(): List<Color> = buildList {
        add(Color(0xFF585856))
        add(Color(0xFF55585F))
        add(Color(0xFF101114))
        for (kind in listOf(GlassKind.PILL, GlassKind.CARD)) {
            for (frost in listOf(0f, 0.5f, 1f)) {
                val spec = LiquidGlassTokens.specFor(kind, style = GlassStyle.adjusted(false, frost, 0.5f, 0.5f))
                for (y in listOf(0f, 1f)) add(spec.bodyAt(y, 0f).compositeOver(Color.White))
            }
        }
    }

    private val night = liquidGlassSearchPalette(searchPalette(dark = false), light = false)

    private fun assertClear(label: String, inks: List<Color>, bg: Color, minimum: Float = 4.5f) {
        for (ink in inks) {
            val ratio = contrast(ink, bg)
            assertTrue("$label: $ink on $bg is $ratio", ratio >= minimum)
        }
    }

    @Test
    fun textStaysReadableOnEveryNightGlassWash() {
        for (surface in nightSurfaces()) {
            // Pressed rows, and the resting chips that share the fill.
            assertClear(
                "pressed",
                listOf(night.barText, night.barSecondary, night.accentInk, night.alert, night.openGreen),
                night.pressed.compositeOver(surface),
            )
            assertClear("open chip", listOf(night.openGreen), night.openWash.compositeOver(surface))
            val banner = night.alertWash.compositeOver(surface)
            assertClear("outage banner", listOf(night.barText, night.accentInk), banner)
            assertClear("outage shield", listOf(night.alert), night.alertDiscWash.compositeOver(banner), 3f)
        }
    }

    @Test
    fun aPressedRowStillShowsOnNightGlass() {
        for (surface in nightSurfaces()) {
            val pressed = night.pressed.compositeOver(surface)
            assertTrue("shade on $surface", pressed.luminance() < surface.luminance())
            assertClear("press edge", listOf(NightGlassPressEdge), pressed, 3f)
        }
        // No wash covers more of the map than the white one it replaced.
        assertEquals(LiquidGlassTokens.Pressed.alpha, night.pressed.alpha, 0f)
    }

    @Test
    fun aChipAtRestIsSeenAtNightAndQuietByDay() {
        for (surface in nightSurfaces()) {
            val chip = night.chip.compositeOver(surface)
            assertClear("night chip", listOf(night.barText, night.barSecondary, night.accentInk), chip)
            assertClear("night chip outline", listOf(requireNotNull(night.chipEdge)), chip, 1.4f)
            assertClear("night skeleton", listOf(night.skeleton), surface, 1.4f)
        }
        val day = liquidGlassSearchPalette(searchPalette(dark = false), light = true)
        assertNull(day.chipEdge)
        assertTrue("A pressed chip stands out", day.chip.alpha < day.pressed.alpha * 0.7f)
        for (frost in listOf(0f, 0.5f, 1f)) {
            val spec = LiquidGlassTokens.specFor(GlassKind.CARD, style = GlassStyle.adjusted(true, frost, 0.5f, 0.5f))
            for (y in listOf(0f, 1f)) {
                val chip = day.chip.compositeOver(spec.bodyAt(y, 1f).compositeOver(Color.Black))
                assertClear("day chip", listOf(day.barText, day.barSecondary, day.accentInk), chip)
            }
        }
    }

    @Test
    fun namesOnTheMapCannotBeReadThroughTheDenseCard() {
        for (light in listOf(true, false)) for (frost in listOf(0f, 0.5f, 1f)) {
            val style = GlassStyle.adjusted(light, frost, 0.5f, 0.5f)
            fun through(dense: Boolean): Float {
                val body = LiquidGlassTokens.specFor(GlassKind.CARD, opaqueBackdrop = dense, style).bodyAt(0.5f, 1f)
                return contrast(body.compositeOver(Color.Black), body.compositeOver(Color.White))
            }
            assertTrue("light $light, frost $frost: ${through(true)}", through(true) < 1.1f)
            assertTrue("light $light, frost $frost: denser than the resting card", through(true) < through(false))
        }
    }

    @Test
    fun otherSearchPalettesKeepTheirWashes() {
        val others =
            listOf(
                searchPalette(dark = false),
                searchPalette(dark = true),
                liquidGlassSearchPalette(searchPalette(dark = true), light = true),
                liquidGlassSearchPalette(night, light = true),
            )
        for (p in others) {
            assertFalse(p.nightGlass)
            assertEquals(p.openGreen.copy(alpha = if (p.dark) 0.18f else 0.12f), p.openWash)
            assertEquals(p.alert.copy(alpha = if (p.dark) 0.16f else 0.08f), p.alertWash)
            assertEquals(p.alert.copy(alpha = 0.16f), p.alertDiscWash)
        }
        for (plain in others.take(2)) {
            assertEquals("Without glass a chip looks as it did", plain.pressed, plain.chip)
            assertNull(plain.chipEdge)
            assertEquals(plain.pressed, plain.skeleton)
            assertEquals(plain.hair.copy(alpha = 0.35f), plain.skeletonGlint)
        }
        assertEquals(Color(0xFFF2F2F7), searchPalette(dark = false).pressed)
        assertEquals(Color(0xFF3A3A3C), searchPalette(dark = true).pressed)
    }
}
