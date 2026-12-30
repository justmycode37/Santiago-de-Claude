package app.omniroute.santiago.map

import android.graphics.Color
import kante.v1.Mode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleGlyphTest {
    @get:org.junit.Rule val lineRules = app.omniroute.santiago.kante.SharedRules.use()

    @Before
    fun clearCache() {
        VehicleGlyphCache.configure(lowMemory = false)
        VehicleGlyphCache.trim()
    }

    @Test
    fun modeToGlyphMappingMatchesWebSprites() {
        assertEquals(VehicleGlyph.RAIL, vehicleGlyph(Mode.MODE_RAIL))
        assertEquals(VehicleGlyph.RAIL, vehicleGlyph(Mode.MODE_RACK))
        assertEquals(VehicleGlyph.TRAM, vehicleGlyph(Mode.MODE_TRAM))
        assertEquals(VehicleGlyph.TRAM, vehicleGlyph(Mode.MODE_METRO))
        assertEquals(VehicleGlyph.BOAT, vehicleGlyph(Mode.MODE_BOAT))
        assertEquals(VehicleGlyph.CABLE, vehicleGlyph(Mode.MODE_CABLEWAY))
        assertEquals(VehicleGlyph.CABLE, vehicleGlyph(Mode.MODE_LIFT))
        assertEquals(VehicleGlyph.FUNICULAR, vehicleGlyph(Mode.MODE_FUNICULAR))
        assertEquals(VehicleGlyph.BUS, vehicleGlyph(Mode.MODE_BUS))
        assertEquals(VehicleGlyph.BUS, vehicleGlyph(Mode.MODE_ON_DEMAND))
        assertEquals(VehicleGlyph.BUS, vehicleGlyph(Mode.MODE_OTHER))
        assertEquals(VehicleGlyph.BUS, vehicleGlyph(Mode.MODE_UNSPECIFIED))
    }

    @Test
    fun wcagContrastAndRimFallbackMatchWebRules() {
        val white = 0xffffffff.toInt()
        val ink = 0xff14161a.toInt()
        val red = 0xffeb0000.toInt()
        val nearBlack = 0xff101216.toInt()

        assertEquals(21.0, VehicleGlyphMetrics.contrast(white, 0xff000000.toInt()), 0.05)
        assertEquals(1.0, VehicleGlyphMetrics.contrast(red, red), 1e-6)

        // Normal line uses white rim on light map and #0B0D10 rim on dark map.
        assertEquals(
            0xffffffff.toInt(),
            VehicleGlyphMetrics.rimColor(red, white, extra = false, dark = false),
        )
        assertEquals(
            0xff0b0d10.toInt(),
            VehicleGlyphMetrics.rimColor(red, white, extra = false, dark = true),
        )

        // White Zürich bus on light map falls back to foreground ink rim; near-black on dark falls back to white fg
        // rim.
        assertEquals(ink, VehicleGlyphMetrics.rimColor(white, ink, extra = false, dark = false))
        assertEquals(white, VehicleGlyphMetrics.rimColor(nearBlack, white, extra = false, dark = true))

        // Extra journey always uses WALK yellow rim and wider 2.2 dp border.
        assertEquals(
            0xffffd34b.toInt(),
            VehicleGlyphMetrics.rimColor(red, white, extra = true, dark = true),
        )
        assertEquals(2.2f, VehicleGlyphMetrics.rimWidthDp(extra = true), 0f)
        assertEquals(1.5f, VehicleGlyphMetrics.rimWidthDp(extra = false), 0f)
    }

    @Test
    fun zoomScaleCurvesAndMinWidthsMatchWeb() {
        assertEquals(0.5f, VehicleGlyphMetrics.iconScaleBelowBody(8.0), 1e-4f)
        assertEquals(0.62f, VehicleGlyphMetrics.iconScaleBelowBody(14.0), 1e-4f)
        assertTrue(VehicleGlyphMetrics.iconScaleBelowBody(14.9) > 0.68f)
        assertEquals(0.8f, VehicleGlyphMetrics.badgeScaleAboveBody(15.0), 0f)
        assertEquals(0.8f, VehicleGlyphMetrics.badgeScaleAboveBody(17.9), 0f)
        assertEquals(0.95f, VehicleGlyphMetrics.badgeScaleAboveBody(18.0), 0f)

        assertEquals(5.0f, VehicleGlyphMetrics.minBodyWidthDp(15.0), 1e-4f)
        assertEquals(6.5f, VehicleGlyphMetrics.minBodyWidthDp(16.0), 1e-4f)
        assertEquals(8.0f, VehicleGlyphMetrics.minBodyWidthDp(17.0), 1e-4f)
        assertEquals(8.0f, VehicleGlyphMetrics.minBodyWidthDp(19.0), 1e-4f)
    }

    @Test
    fun allSixModeGlyphsRenderDistinctlyWithTransparentCorners() {
        val bg = 0xffeb0000.toInt()
        val fg = 0xffffffff.toInt()
        val signatures = HashMap<VehicleGlyph, Int>()
        for (glyph in VehicleGlyph.entries) {
            val key = VehicleBadgeKey(glyph, bg, fg, "", extra = false, dark = true)
            val sprite = checkNotNull(VehicleGlyphCache.badge(key, density = 2f))
            assertEquals(34f, sprite.widthDp, 0.6f)
            assertEquals(34f, sprite.heightDp, 0.6f)
            val bmp = sprite.bitmap
            // Corners outside circle remain transparent.
            assertEquals(0, Color.alpha(bmp.getPixel(0, 0)))
            assertEquals(0, Color.alpha(bmp.getPixel(bmp.width - 1, 0)))
            val pixels = IntArray(bmp.width * bmp.height)
            bmp.getPixels(pixels, 0, bmp.width, 0, 0, bmp.width, bmp.height)
            // Contains both badge background red and crisp white glyph pixels.
            val redPx = pixels.count { Color.alpha(it) > 200 && Color.red(it) > 200 && Color.green(it) < 60 }
            val whitePx = pixels.count {
                Color.alpha(it) > 200 && Color.red(it) > 220 && Color.green(it) > 220 && Color.blue(it) > 220
            }
            assertTrue("$glyph should have red disc pixels", redPx > 400)
            assertTrue("$glyph should have white glyph strokes", whitePx > 80)
            signatures[glyph] = pixels.contentHashCode()
        }
        assertEquals(
            "all 6 mode glyphs must render distinct pictograms",
            VehicleGlyph.entries.size,
            signatures.values.toSet().size,
        )
    }

    @Test
    fun pillBadgeIsWiderThanIconReusesCacheAndRespectsTrim() {
        val bg = 0xffffcc00.toInt()
        val fg = 0xff14161a.toInt()
        val iconKey = VehicleBadgeKey(VehicleGlyph.TRAM, bg, fg, "", extra = false, dark = true)
        val pillKey = VehicleBadgeKey(VehicleGlyph.TRAM, bg, fg, "9", extra = false, dark = true)
        val longPillKey =
            VehicleBadgeKey(
                VehicleGlyph.RAIL,
                0xffeb0000.toInt(),
                0xffffffff.toInt(),
                "IC 61",
                extra = false,
                dark = true,
            )

        assertNull(VehicleGlyphCache.peekBadge(pillKey, 2f))
        assertNull(VehicleGlyphCache.badge(pillKey, 2f, allowCreate = false))

        val icon = checkNotNull(VehicleGlyphCache.badge(iconKey, 2f))
        val pill = checkNotNull(VehicleGlyphCache.badge(pillKey, 2f))
        val longPill = checkNotNull(VehicleGlyphCache.badge(longPillKey, 2f))

        assertTrue("pill should be wider than circular icon", pill.widthDp > icon.widthDp)
        assertTrue("IC 61 pill should be wider than single-digit pill", longPill.widthDp > pill.widthDp)
        assertSame(pill, VehicleGlyphCache.peekBadge(pillKey, 2f))
        assertSame(pill, VehicleGlyphCache.badge(pillKey, 2f))

        VehicleGlyphCache.configure(lowMemory = true)
        VehicleGlyphCache.trim()
        assertNull(VehicleGlyphCache.peekBadge(pillKey, 2f))
    }

    @Test
    fun headsignSpriteRendersReadableHaloInLightAndDarkThemes() {
        for (dark in listOf(false, true)) {
            val key = VehicleHeadsignKey("→ Bern Bahnhof", dark)
            val sprite = checkNotNull(VehicleGlyphCache.headsign(key, 2f))
            assertEquals(16f, sprite.heightDp, 0.6f)
            assertTrue(sprite.widthDp > 40f)
            val pixels = IntArray(sprite.bitmap.width * sprite.bitmap.height)
            sprite.bitmap.getPixels(pixels, 0, sprite.bitmap.width, 0, 0, sprite.bitmap.width, sprite.bitmap.height)
            assertTrue(pixels.count { Color.alpha(it) > 150 } > 100)
        }
    }
}
