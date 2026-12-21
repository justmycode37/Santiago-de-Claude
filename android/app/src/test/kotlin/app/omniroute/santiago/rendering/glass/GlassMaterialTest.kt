package app.omniroute.santiago.rendering.glass

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.exp

class GlassMaterialTest {
    @Test fun darkMixMatchesTheSpecTable() {
        val bar = GlassMaterial.DARK_BAR
        val sheet = GlassMaterial.DARK_SHEET
        assertEquals(3.5f, bar.blur, 0f)
        assertEquals(8f, sheet.blur, 0f)
        assertEquals(0x30333A, bar.tint)
        assertEquals(0.24f, bar.tintAlpha, 0f)
        assertEquals(0.34f, sheet.tintAlpha, 0f)
        assertEquals(1.6f, bar.saturation, 0f)
        assertEquals(1.4f, sheet.saturation, 0f)
        assertEquals(0.68f, bar.edgeSharp, 0f)
        assertEquals(0.58f, sheet.edgeSharp, 0f)
        assertEquals(0.085f, bar.lumLimit, 0f)
        assertEquals(0.080f, sheet.lumLimit, 0f)
        assertEquals(0.160f, bar.lumPeak, 0f)
        assertEquals(0.145f, sheet.lumPeak, 0f)
        assertEquals(1f, bar.tone, 0f)
        assertEquals(22f, bar.sheenHeight, 0f)
        assertEquals(48f, sheet.sheenHeight, 0f)
        assertEquals(30f, sheet.shadowBlur, 0f)
        assertFalse(bar.sheet)
        assertTrue(sheet.sheet)
    }

    @Test fun everyPresetKeepsTheAntiBarcodeSlope() {
        for (m in listOf(GlassMaterial.DARK_BAR, GlassMaterial.DARK_SHEET, GlassMaterial.LIGHT_BAR, GlassMaterial.LIGHT_SHEET)) {
            assertTrue(m.antiBarcode >= 3f)
        }
        assertEquals(4.67f, GlassMaterial.DARK_BAR.antiBarcode, 0.01f)
        assertEquals(5.0f, GlassMaterial.DARK_SHEET.antiBarcode, 0.01f)
    }

    @Test fun clearDarkScalesAsTheSpecSays() {
        val bar = GlassMaterial.of(GlassKind.BAR, GlassStyle.CLEAR_DARK)
        assertEquals(1.4f, bar.blur, 1e-5f)
        assertEquals(0.18f, bar.tintAlpha, 0.002f)
        assertEquals(0.75f, bar.tone, 1e-6f)
        assertEquals(1.45f, bar.saturation, 1e-5f)
        val sheet = GlassMaterial.of(GlassKind.CARD, GlassStyle.CLEAR_DARK)
        assertEquals(3.2f, sheet.blur, 1e-5f)
        assertEquals(0.255f, sheet.tintAlpha, 0.002f)
        assertEquals(1.30f, sheet.saturation, 1e-5f)
        // Lens, light and shadows never change with blur or tint.
        val base = GlassMaterial.DARK_BAR
        assertEquals(base.bevel, bar.bevel, 0f)
        assertEquals(base.refraction, bar.refraction, 0f)
        assertEquals(base.dispersion, bar.dispersion, 0f)
        assertEquals(base.rimLit, bar.rimLit, 0f)
        assertEquals(base.edgeAlpha, bar.edgeAlpha, 0f)
        assertEquals(base.shadowAlpha, bar.shadowAlpha, 0f)
        assertEquals(base.lumLimit, bar.lumLimit, 0f)
    }

    @Test fun liveIsClearDarkWithItsFullAdaptiveToning() {
        for (kind in GlassKind.values()) {
            val base = GlassMaterial.base(kind, light = false)
            val live = GlassMaterial.of(kind, GlassStyle.LIVE)
            assertEquals(GlassMaterial.of(kind, GlassStyle.CLEAR_DARK).copy(tone = base.tone), live)
            assertEquals(1f, live.tone, 0f)
        }
        assertEquals(1.4f, GlassMaterial.of(GlassKind.PILL, GlassStyle.LIVE).blur, 1e-5f)
        assertEquals(3.2f, GlassMaterial.of(GlassKind.CARD, GlassStyle.LIVE).blur, 1e-5f)
        assertEquals(0.18f, GlassMaterial.of(GlassKind.BAR, GlassStyle.LIVE).tintAlpha, 0.002f)
        assertEquals(1.45f, GlassMaterial.of(GlassKind.BAR, GlassStyle.LIVE).saturation, 1e-5f)
        // Keeping the tone changes nothing where the tint is not scaled down, and never lowers a tone.
        assertEquals(GlassMaterial.of(GlassKind.BAR, GlassStyle.DARK), GlassMaterial.of(GlassKind.BAR, GlassStyle.DARK.copy(keepTone = true)))
        assertEquals(0f, GlassMaterial.of(GlassKind.BAR, GlassStyle(blurScale = 0f, tintScale = 0f)).tone, 0f)
        assertEquals(GlassStyle(blurScale = 0.4f, tintScale = 0.75f, keepTone = true), GlassStyle.LIVE)
        assertFalse(GlassStyle().keepTone)
    }

    @Test fun pureClearSkipsTheBlurAndTheToning() {
        val m = GlassMaterial.DARK_BAR.scaled(0f, 0f)
        assertEquals(0f, m.blur, 0f)
        assertEquals(0f, m.tintAlpha, 0f)
        assertEquals(0f, m.tone, 0f)
        assertEquals(1f, m.saturation, 0f)
        assertFalse(GlassBlur.enabled(m.blur * 2.75f))
        assertEquals(1, GlassBlur.step(m.blur))
    }

    @Test fun nonsenseScalesCountAsZero() {
        val m = GlassMaterial.DARK_BAR.scaled(Float.NaN, -2f)
        assertEquals(0f, m.blur, 0f)
        assertEquals(0f, m.tintAlpha, 0f)
        assertEquals(0f, m.tone, 0f)
    }

    @Test fun pillsBendLikeTheBarAndCardsLikeASheet() {
        assertSame(GlassMaterial.DARK_BAR, GlassMaterial.base(GlassKind.PILL, light = false))
        assertSame(GlassMaterial.DARK_BAR, GlassMaterial.base(GlassKind.BAR, light = false))
        assertSame(GlassMaterial.DARK_SHEET, GlassMaterial.base(GlassKind.CARD, light = false))
        assertSame(GlassMaterial.LIGHT_SHEET, GlassMaterial.base(GlassKind.CARD, light = true))
    }

    @Test fun lightGlassFloorsTheLuminanceForDarkInk() {
        val m = GlassMaterial.LIGHT_BAR
        assertTrue(m.light)
        assertEquals(0.52f, m.lumLimit, 0f)
        assertEquals(0.39f, m.lumPeak, 0f)
        assertEquals(0xF6F8FB, m.tint)
        assertEquals(0xF8FAFC, GlassMaterial.LIGHT_SHEET.tint)
    }

    // --- the blur ---

    @Test fun theStepFollowsTheSigma() {
        assertEquals(7, GlassBlur.step(3.5f * 2.75f))     // dark bar at 440 dpi
        assertEquals(8, GlassBlur.step(8f * 2.75f))       // dark sheet: clamped at 8
        assertEquals(1, GlassBlur.step(1f))
        assertEquals(3, GlassBlur.step(1.4f * 2.75f))     // clear-dark bar
        assertEquals(1, GlassBlur.step(0f))
    }

    @Test fun theKernelLeavesRoomForTheBilinearReconstruction() {
        val sigma = 3.5f * 2.75f
        val k = GlassBlur.kernelSigma(sigma, 7)
        assertEquals(kotlin.math.sqrt(sigma * sigma - 48f / 6f), k, 1e-4f)
        assertEquals(sigma, GlassBlur.kernelSigma(sigma, 1), 0f)
        // Never below half a pixel, whatever the step.
        assertEquals(0.5f, GlassBlur.kernelSigma(1f, 8), 1e-6f)
        assertEquals(2 * GlassBlur.MAX_PAIRS, GlassBlur.radius(100f))
        assertEquals(28, GlassBlur.radius(9.2f))
    }

    @Test fun thePreDownsampleKeepsTheSigmaAndTheGaussianShape() {
        var sigma = 0.25f
        while (sigma <= 40f) {
            val pre = GlassBlur.pre(sigma)
            val s = GlassBlur.laneStep(sigma, pre)
            val base = GlassBlur.step(sigma)
            assertTrue(pre == 1 || pre == 2 || pre == 4)
            assertEquals(0, s % pre)
            assertTrue("sigma $sigma", s >= base && s < base + pre && s <= GlassBlur.MAX_STEP)
            if (pre > 1) {
                val k = GlassBlur.kernelSigma(sigma, pre, s)
                assertTrue(k >= GlassBlur.MIN_PRE_KERNEL - 1e-4f)
                assertEquals(sigma * sigma, (pre * pre - 1) / 12f + pre * pre * k * k + (s * s - 1) / 6f, 1e-3f * sigma * sigma)
                assertTrue(GlassBlur.radius(k) <= 2 * GlassBlur.MAX_PAIRS)
                assertTrue(GlassRenderer.preSlot(pre) >= 0)
            } else {
                assertEquals(base, s)
                assertEquals(GlassBlur.kernelSigma(sigma, s), GlassBlur.kernelSigma(sigma, 1, s), 0f)
            }
            sigma += 0.05f
        }
        assertEquals(1, GlassBlur.pre(0f))
        assertEquals(1, GlassBlur.pre(1.4f)) // Clear-Dark pill at 160 dpi: too narrow to reduce
        assertEquals(2, GlassBlur.pre(1.4f * 2.625f))
        assertEquals(4, GlassBlur.laneStep(1.4f * 2.625f, 2))
        assertEquals(4, GlassBlur.pre(3.2f * 2.625f))
        assertEquals(8, GlassBlur.laneStep(3.2f * 2.625f, 4))
        assertEquals(4, GlassBlur.pre(8f * 2.625f))
        assertEquals(-1, GlassRenderer.preSlot(1))
        assertEquals(-1, GlassRenderer.preSlot(3))
        // Even source steps put every output on a texel boundary.
        assertTrue(GlassBlur.halfPhase(8, 4))
        assertTrue(GlassBlur.halfPhase(4, 2))
        assertFalse(GlassBlur.halfPhase(4, 4))
        assertFalse(GlassBlur.halfPhase(7, 1))
        assertTrue(GlassBlur.halfPhase(8, 1))
    }

    @Test fun halfPhaseTapsAreTheGaussianAtHalfIntegerOffsets() {
        for (sigma in floatArrayOf(1.3f, 1.64f, 1.92f, 4f, 9.2f)) {
            val radius = GlassBlur.radius(sigma)
            val out = FloatArray(GlassBlur.MAX_PAIRS * 2)
            assertEquals(0f, GlassBlur.taps(sigma, radius, out, 0, half = true), 0f)
            val pairs = GlassBlur.pairs(radius)
            var raw = 0.0
            for (t in 0 until 2 * pairs) raw += 2 * exp(-0.5 * (t + 0.5) * (t + 0.5) / (sigma * sigma))
            var sum = 0.0
            var variance = 0.0
            for (p in 0 until pairs) {
                val a = 0.5f + 2 * p
                val o = out[2 * p]
                val w = out[2 * p + 1]
                assertTrue(o >= a && o <= a + 1)
                // A bilinear read at o between the texel centres a and a + 1 splits w back into their weights.
                val w1 = w * (a + 1 - o)
                val w2 = w * (o - a)
                assertEquals(exp(-0.5 * a * a / (sigma * sigma)) / raw, w1.toDouble(), 1e-5)
                assertEquals(exp(-0.5 * (a + 1) * (a + 1) / (sigma * sigma)) / raw, w2.toDouble(), 1e-5)
                sum += 2 * w
                variance += 2.0 * (w1 * a * a + w2 * (a + 1) * (a + 1))
            }
            assertEquals(1.0, sum, 1e-5)
            assertEquals(sigma * sigma.toDouble(), variance, 0.035 * sigma * sigma)
        }
    }

    @Test fun pairedTapsAreTheGaussianExactly() {
        val sigma = 9.2f
        val radius = GlassBlur.radius(sigma)
        val out = FloatArray(GlassBlur.MAX_PAIRS * 2)
        val center = GlassBlur.taps(sigma, radius, out, 0)
        val pairs = GlassBlur.pairs(radius)
        var sum = center
        var variance = 0.0
        var raw = 1.0
        for (k in 1..2 * pairs) raw += 2 * exp(-0.5 * k * k / (sigma * sigma))
        for (p in 0 until pairs) {
            val k = 1 + 2 * p
            val o = out[2 * p]
            val w = out[2 * p + 1]
            assertTrue(o >= k && o <= k + 1)
            sum += 2 * w
            // A bilinear read at o splits w back into the two Gaussian weights.
            val w1 = w * (k + 1 - o)
            val w2 = w * (o - k)
            assertEquals(exp(-0.5 * k * k / (sigma * sigma)) / raw, w1.toDouble(), 1e-5)
            assertEquals(exp(-0.5 * (k + 1) * (k + 1) / (sigma * sigma)) / raw, w2.toDouble(), 1e-5)
            variance += 2.0 * (w1 * k * k + w2 * (k + 1) * (k + 1))
        }
        assertEquals(1f, sum, 1e-5f)
        // Cut at three sigmas, the kernel keeps about 97% of the variance.
        assertEquals(sigma * sigma.toDouble(), variance, 0.05 * sigma * sigma)
    }
}
