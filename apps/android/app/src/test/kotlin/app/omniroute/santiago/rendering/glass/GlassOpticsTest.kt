package app.omniroute.santiago.rendering.glass

import kotlin.math.sqrt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassOpticsTest {
    private val white = floatArrayOf(1f, 1f, 1f)

    private fun linear(hex: Int) =
        floatArrayOf(
            GlassOptics.toLinear(((hex shr 16) and 0xFF) / 255f),
            GlassOptics.toLinear(((hex shr 8) and 0xFF) / 255f),
            GlassOptics.toLinear((hex and 0xFF) / 255f),
        )

    private fun surface(backdrop: FloatArray, m: GlassMaterial) =
        FloatArray(3).also { GlassOptics.interiorSrgb(backdrop, m, it) }

    @Test
    fun theLimitNeverPassesItsCapAndBendsSmoothlyAtTheKnee() {
        val cap = 0.085f
        val knee = 0.4f
        var last = 0f
        var x = 0f
        while (x <= 1f) {
            val y = GlassOptics.limit(x, cap, knee)
            assertTrue(y <= cap + 1e-6f)
            assertTrue(y >= last - 1e-7f)
            last = y
            x += 0.001f
        }
        // Below the knee nothing changes; just above it the slope is still about 1.
        assertEquals(0.03f, GlassOptics.limit(0.03f, cap, knee), 0f)
        val k = cap * knee
        val slope = (GlassOptics.limit(k + 1e-4f, cap, knee) - GlassOptics.limit(k, cap, knee)) / 1e-4f
        assertEquals(1f, slope, 0.01f)
    }

    @Test
    fun darkMixKeepsSecondaryWhiteTextReadableOverAWhiteMap() {
        for (m in listOf(GlassMaterial.DARK_BAR, GlassMaterial.DARK_SHEET)) {
            val glass = surface(white, m)
            // The spec promises at least 4.75:1 for 78% white over white documents.
            assertTrue(GlassOptics.contrast(white, 0.78f, glass) >= 4.75f)
            assertTrue(GlassOptics.contrast(white, 1f, glass) >= 7f)
        }
    }

    @Test
    fun darkMixKeepsTextReadableOverABrightMapAndItsRoads() {
        // land, a pale park, a yellow road, a light water blue
        for (hex in intArrayOf(0xF2EFE9, 0xD8EDC9, 0xFFE9A6, 0xAAD3DF, 0xFFFFFF)) {
            val glass = surface(linear(hex), GlassMaterial.DARK_BAR)
            assertTrue("over #%06X".format(hex), GlassOptics.contrast(white, 0.78f, glass) >= 4.5f)
        }
    }

    @Test
    fun mixIsTheDarkerChoiceForBrightMaps() {
        val mix = surface(white, GlassMaterial.DARK_BAR)
        val clear = surface(white, GlassMaterial.of(GlassKind.BAR, GlassStyle.CLEAR_DARK))
        assertTrue(GlassOptics.relativeLuminance(mix) < GlassOptics.relativeLuminance(clear))
    }

    @Test
    fun liveKeepsTextReadableOverBrightTilesAndLeavesDarkOnesAlone() {
        for (kind in listOf(GlassKind.PILL, GlassKind.CARD)) {
            val live = GlassMaterial.of(kind, GlassStyle.LIVE)
            for (hex in intArrayOf(0xFFFFFF, 0xF2EFE9, 0xD8EDC9, 0xFFE9A6, 0xAAD3DF)) {
                val glass = surface(linear(hex), live)
                assertTrue("$kind over #%06X".format(hex), GlassOptics.contrast(white, 0.78f, glass) >= 4.75f)
                assertTrue(GlassOptics.contrast(white, 1f, glass) >= 7f)
            }
            // Over a dark map the full toning does nothing: the glass is exactly as clear as its tint makes it.
            val dark = linear(0x202020)
            val toned = surface(dark, live)
            val untoned = surface(dark, live.copy(tone = 0f))
            for (i in 0..2) assertEquals(untoned[i], toned[i], 1e-6f)
            assertTrue(GlassOptics.contrast(white, 0.78f, toned) >= 7f)
        }
    }

    @Test
    fun darkGlassOverADarkMapIsLeftAlone() {
        // Nothing to tone below the knee: only saturation and tint change it.
        val dark = linear(0x202020)
        val glass = surface(dark, GlassMaterial.DARK_BAR)
        assertTrue(GlassOptics.relativeLuminance(glass) < 0.03f)
    }

    @Test
    fun lightGlassKeepsDarkInkReadableOverABlackMap() {
        val ink = floatArrayOf(0x1C / 255f, 0x1C / 255f, 0x1E / 255f)
        for (m in listOf(GlassMaterial.LIGHT_BAR, GlassMaterial.LIGHT_SHEET)) {
            val glass = surface(floatArrayOf(0f, 0f, 0f), m)
            assertTrue(GlassOptics.contrast(ink, 1f, glass) >= 4.5f)
        }
    }

    @Test
    fun pureClearGlassPassesTheBackdropThrough() {
        val m = GlassMaterial.DARK_BAR.scaled(0f, 0f)
        val backdrop = linear(0x3C8DD8)
        val glass = surface(backdrop, m)
        for (i in 0..2) assertEquals(GlassOptics.toSrgb(backdrop[i]), glass[i], 1e-5f)
    }

    @Test
    fun theRoundedBoxDistanceAndNormals() {
        val n = FloatArray(2)
        // A 60 x 20 capsule (half extents 30 x 10, radius 10): inner segment is [-20, 20] x {0},
        // so the left semicircular cap is centered at (-20, 0) with radius 10.
        assertEquals(-10f, GlassOptics.sdBox(0f, 0f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(0f, n[0], 1e-5f)
        assertEquals(1f, n[1], 1e-5f)
        // Inside the flat strip, 3 px below the top edge y = -10.
        assertEquals(-3f, GlassOptics.sdBox(5f, -7f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(0f, n[0], 1e-5f)
        assertEquals(-1f, n[1], 1e-5f)
        // On-edge points on the flat bottom edge and left cap apex.
        assertEquals(0f, GlassOptics.sdBox(0f, 10f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(0f, n[0], 0f)
        assertEquals(1f, n[1], 0f) // the bottom edge faces down (y grows down)
        assertEquals(0f, GlassOptics.sdBox(-30f, 0f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(-1f, n[0], 0f)
        assertEquals(0f, n[1], 0f)

        // Top-left cap (center (-20, 0), radius 10): inside, on-edge, and outside in the cut-off corner.
        // Inside at (-23, -4): offset (-3, -4) -> distance 5 from cap center -> sd = 5 - 10 = -5.
        val insideCorner = GlassOptics.sdBox(-23f, -4f, 30f, 10f, 10f, n)
        assertEquals(-5f, insideCorner, 1e-5f)
        assertEquals(-0.6f, n[0], 1e-5f)
        assertEquals(-0.8f, n[1], 1e-5f)
        assertEquals(1f, n[0] * n[0] + n[1] * n[1], 1e-5f)

        // On-edge at (-26, -8): offset (-6, -8) -> distance 10 from cap center -> sd = 0.
        assertEquals(0f, GlassOptics.sdBox(-26f, -8f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(-0.6f, n[0], 1e-5f)
        assertEquals(-0.8f, n[1], 1e-5f)
        assertEquals(1f, n[0] * n[0] + n[1] * n[1], 1e-5f)

        // Outside the rounded corner at (-29, -9): inside the [-30, 30] x [-10, 10] bounding box,
        // but offset (-9, -9) has distance sqrt(162) > 10 from (-20, 0) -> sd = sqrt(162) - 10 > 0.
        val cutCorner = GlassOptics.sdBox(-29f, -9f, 30f, 10f, 10f, n)
        assertEquals(sqrt(162f) - 10f, cutCorner, 1e-5f)
        assertTrue(cutCorner > 0f)
        val invSqrt2 = 1f / sqrt(2f)
        assertEquals(-invSqrt2, n[0], 1e-5f)
        assertEquals(-invSqrt2, n[1], 1e-5f)
        assertEquals(1f, n[0] * n[0] + n[1] * n[1], 1e-5f)

        // Outside past the right cap and bottom edge.
        assertEquals(10f, GlassOptics.sdBox(40f, 0f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(1f, n[0], 1e-5f)
        assertEquals(0f, n[1], 1e-5f)
        assertEquals(4f, GlassOptics.sdBox(5f, 14f, 30f, 10f, 10f, n), 1e-5f)
        assertEquals(0f, n[0], 1e-5f)
        assertEquals(1f, n[1], 1e-5f)

        // Non-capsule rounded box (half extents 30 x 20, radius 10): inner box is [-20, 20] x [-10, 10].
        // Deep interior closer to x = -30 exercises the min(max(qx, qy), 0) < 0 branch.
        assertEquals(-12f, GlassOptics.sdBox(-18f, -2f, 30f, 20f, 10f, n), 1e-5f)
        assertEquals(-1f, n[0], 1e-5f)
        assertEquals(0f, n[1], 1e-5f)
        // Bottom-right corner (center (20, 10), radius 10): inside, on-edge, and outside.
        assertEquals(-5f, GlassOptics.sdBox(23f, 14f, 30f, 20f, 10f, n), 1e-5f)
        assertEquals(0.6f, n[0], 1e-5f)
        assertEquals(0.8f, n[1], 1e-5f)
        assertEquals(0f, GlassOptics.sdBox(26f, 18f, 30f, 20f, 10f, n), 1e-5f)
        assertEquals(0.6f, n[0], 1e-5f)
        assertEquals(0.8f, n[1], 1e-5f)
        assertEquals(5f, GlassOptics.sdBox(29f, 22f, 30f, 20f, 10f, n), 1e-5f)
        assertEquals(0.6f, n[0], 1e-5f)
        assertEquals(0.8f, n[1], 1e-5f)
    }

    @Test
    fun aPressIsASoftConvexDomeThatNeverFolds() {
        val n = 1000
        for (press in floatArrayOf(0.1f, 0.5f, 1f)) {
            var lastRead = 0f
            var lastTouch = press
            for (i in 1..2 * n) {
                val t = i / n.toFloat()
                val read = GlassOptics.pressRead(t, press)
                val touch = GlassOptics.pressTouch(t, press)
                // Convex: it never reads past the point itself. One way: magnified at the contact by a fifth at most,
                // squeezed
                // less than that around it, so nothing shows twice and nothing is crushed.
                assertTrue(read in 0f..t)
                val slope = (read - lastRead) * n
                assertTrue("$slope at $t", slope >= 1f - GlassOptics.PRESS_BULGE - 1e-3f && slope <= 1.15f)
                // The light only falls, in small steps: no ring, no edge.
                assertTrue(touch <= lastTouch && lastTouch - touch <= 1.6f * press / n)
                lastRead = read
                lastTouch = touch
            }
            assertEquals(press, GlassOptics.pressTouch(0f, press), 0f)
            // At its rim the dome is flush with the glass around it, in height and in slope.
            assertEquals(1f, GlassOptics.pressRead(1f, press), 0f)
            assertEquals(0f, GlassOptics.pressTouch(1f, press), 0f)
            assertEquals(0f, GlassOptics.pressTouch(0.99f, press), 5e-4f)
        }
    }

    @Test
    fun aReleasedPressFlattensEvenlyToNothing() {
        for (t in floatArrayOf(0f, 0.2f, 0.45f, 0.8f, 1f, 3f)) {
            assertEquals(t, GlassOptics.pressRead(t, 0f), 0f)
            assertEquals(0f, GlassOptics.pressTouch(t, 0f), 0f)
            val most = t - GlassOptics.pressRead(t, 1f)
            for (i in 0..20) assertEquals(most * i / 20f, t - GlassOptics.pressRead(t, i / 20f), 1e-6f)
        }
    }

    @Test
    fun theErfApproximationIsCloseEnoughForShadows() {
        assertEquals(0f, GlassOptics.erf(0f), 1e-6f)
        assertEquals(0.8427f, GlassOptics.erf(1f), 0.002f)
        assertEquals(-0.8427f, GlassOptics.erf(-1f), 0.002f)
        assertEquals(0.9953f, GlassOptics.erf(2f), 0.002f)
        assertEquals(1f, GlassOptics.erf(4f), 1e-4f)
    }

    @Test
    fun theFastDecodeTracksTheSrgbCurve() {
        var x = 0f
        while (x <= 1f) {
            assertEquals(GlassOptics.toLinear(x), GlassOptics.fastLinear(x), 0.0035f)
            x += 0.01f
        }
        assertEquals(1f, GlassOptics.fastLinear(1f), 1e-4f)
        assertEquals(0f, GlassOptics.fastLinear(0f), 0f)
    }
}
