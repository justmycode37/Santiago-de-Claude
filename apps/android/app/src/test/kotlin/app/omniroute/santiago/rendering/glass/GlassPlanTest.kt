package app.omniroute.santiago.rendering.glass

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassPlanTest {
    private val w = 1080
    private val h = 2400
    private val dp = 2.75f
    /** The floating bar: 60 dp tall, 8 dp from the sides and the bottom, a full capsule. */
    private val bar =
        GlassRegion(
            left = 8 * dp,
            top = h - 8 * dp - 60 * dp,
            width = w - 16 * dp,
            height = 60 * dp,
            radius = 30 * dp,
            density = dp,
            kind = GlassKind.BAR,
        )
    private val card = GlassRegion(16 * dp, 300f, w - 32 * dp, 900f, 22 * dp, dp, GlassKind.CARD)
    private val pill = GlassRegion(w - 60 * dp, 200f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL)

    private fun planned(vararg regions: GlassRegion, msaa: Boolean = false, style: GlassStyle = GlassStyle.DARK) =
        plannedList(regions.toList(), style, msaa)

    private fun plannedList(regions: List<GlassRegion>, style: GlassStyle, msaa: Boolean = false) =
        GlassPlan().also {
            it.plan(regions, 0, 0, w, h, style, msaa)
            it.bind(maxOf(it.areaWidth, 1), maxOf(it.areaHeight, 1))
        }

    private fun vec(p: GlassPlan, k: Int, index: Int) =
        FloatArray(4) { p.composite[(k * GlassPlan.COMPOSITE + index) * 4 + it] }

    private fun pass(p: GlassPlan, k: Int, which: Int, index: Int) =
        FloatArray(4) { p.passes[(k * 2 + which) * GlassPlan.BLUR * 4 + index * 4 + it] }

    private fun area(a: IntArray, at: Int): Long =
        max(0, a[at + 2] - a[at]).toLong() * max(0, a[at + 3] - a[at + 1]).toLong()

    /** Texture reads of the blur the plan draws: pre² per small texel, then each pass's taps per output texel. */
    private fun blurReads(p: GlassPlan): Long {
        var n = 0L
        for (k in 0 until p.count) {
            if (!p.blurs[k]) continue
            val l = p.lane[k]
            val c = k * 4
            val taps = 2 * p.lanePairs[l] + if (p.laneHalf[l]) 0 else 1
            if (p.lanePre[l] > 1) n += area(p.down, c) * p.lanePre[l] * p.lanePre[l]
            n += (area(p.rows, c) + area(p.frost, c)) * taps
        }
        return n
    }

    /** The same for the former pipeline: no pre-downsample, no shared blurs, a full-height horizontal pass. */
    private fun formerBlurReads(regions: List<GlassRegion>, style: GlassStyle): Long {
        var n = 0L
        for (g in regions) {
            val m = GlassMaterial.of(g.kind, style)
            val sigma = m.blur * g.density
            if (!GlassBlur.enabled(sigma)) continue
            val s = GlassBlur.step(sigma)
            val r = GlassBlur.radius(GlassBlur.kernelSigma(sigma, s))
            val taps = 2 * GlassBlur.pairs(r) + 1
            val mirror = GlassPlan.mirrorReach(g.height, g.density, m.mirrorStrength)
            val margin = max(0.6f * m.adapt * g.density + 2f * s + 2f, if (mirror > 0f) mirror + 0.5f * s + 1f else 0f)
            val bx0 = floor(g.left - margin).toInt().coerceIn(0, w)
            val bx1 = ceil(g.left + g.width + margin).toInt().coerceIn(0, w)
            val by0 = floor(h - (g.top + g.height) - margin).toInt().coerceIn(0, h)
            val by1 = ceil(h - g.top + margin).toInt().coerceIn(0, h)
            val fx0 = bx0 / s
            val fx1 = min(GlassPlan.ceilDiv(bx1, s), GlassPlan.ceilDiv(w, s))
            val fy0 = by0 / s
            val fy1 = min(GlassPlan.ceilDiv(by1, s), GlassPlan.ceilDiv(h, s))
            val rows = (fx1 - fx0).toLong() * (min(h, fy1 * s + r + 2) - max(0, fy0 * s - r - 2))
            n += (rows + (fx1 - fx0).toLong() * (fy1 - fy0)) * taps
        }
        return n
    }

    @Test
    fun anEmptyListPlansNothing() {
        val p = planned()
        assertEquals(0, p.count)
        assertEquals(0, p.areaWidth)
        assertEquals(0, p.areaHeight)
    }

    @Test
    fun invisibleAndOffScreenRegionsAreLeftOut() {
        val p =
            planned(
                bar.copy(alpha = 0f),
                bar.copy(width = 0f),
                bar.copy(top = h + 10f),
                bar.copy(left = -5000f),
                bar.copy(left = Float.NaN),
                pill,
            )
        assertEquals(1, p.count)
        assertEquals(0, p.lane[0])
    }

    @Test
    fun theBudgetIsEightRegions() {
        val p = planned(*Array(20) { pill.copy(top = 100f + it * 10f) })
        assertEquals(GlassPlan.MAX_REGIONS, p.count)
        assertEquals(0xFFL, p.plannedMask()) // the first eight, and nothing past the budget
    }

    @Test
    fun theMaskNamesExactlyTheRegionsThatAreDrawn() {
        // Index 1 is invisible and index 3 off the viewport: the frame draws 0, 2 and 4 and says so.
        val p = planned(bar, pill.copy(alpha = 0f), card, pill.copy(top = h + 10f), pill)
        assertEquals(3, p.count)
        assertEquals(0, p.source[0])
        assertEquals(2, p.source[1])
        assertEquals(4, p.source[2])
        assertEquals(0b10101L, p.plannedMask())
        // A plan with nothing to draw draws nothing.
        assertEquals(0L, planned(pill.copy(alpha = 0f)).plannedMask())
        assertEquals(0L, planned().plannedMask())
    }

    @Test
    fun theGeometryIsTheCallersOwn() {
        val p = planned(bar)
        val rect = vec(p, 0, GlassPlan.V_RECT)
        assertEquals(bar.left, rect[0], 0f)
        assertEquals(bar.top, rect[1], 0f)
        assertEquals(bar.width, rect[2], 0f)
        assertEquals(bar.height, rect[3], 0f)
        // The 60 dp capsule keeps its 30 dp radius; the material's 12 dp bevel is untouched.
        val shape = vec(p, 0, GlassPlan.V_SHAPE)
        assertEquals(30 * dp, shape[0], 1e-4f)
        assertEquals(12 * dp, shape[1], 1e-4f)
        // A preset's press focuses on its own resting edge.
        assertEquals(GlassMaterial.DARK_BAR.edgeSharp, shape[2], 0f)
        assertEquals(0f, shape[3], 0f)
        assertEquals(1f, vec(planned(card), 0, GlassPlan.V_SHAPE)[3], 0f)
    }

    @Test
    fun aRadiusNeverPassesHalfTheShorterSide() {
        val p = planned(pill.copy(radius = 999f))
        assertEquals(22 * dp, vec(p, 0, GlassPlan.V_SHAPE)[0], 1e-4f)
    }

    @Test
    fun aTinySurfaceShrinksBevelAndRefractionTogether() {
        val p = planned(pill.copy(width = 20f, height = 12f, radius = 6f))
        val bevel = vec(p, 0, GlassPlan.V_SHAPE)[1]
        val refraction = vec(p, 0, GlassPlan.V_LENS)[0]
        assertTrue(bevel <= 6f * 0.9f + 1e-4f)
        assertEquals(GlassMaterial.DARK_BAR.antiBarcode, GlassMaterial.DARK_BAR.curve * refraction / bevel, 1e-3f)
    }

    @Test
    fun barsAndPillsShareALaneAndCardsHaveTheirOwn() {
        val p = planned(bar, card, pill)
        assertEquals(0, p.lane[0])
        assertEquals(1, p.lane[1])
        assertEquals(0, p.lane[2])
        // 3.5 dp at 2.75: 9.6 px, spec step 7, pre-downsampled 4 x 4 so the step rounds up to 8.
        assertEquals(4, p.lanePre[0])
        assertEquals(8, p.laneStep[0])
        // 8 dp: 22 px, step clamped at 8, pre-downsampled 4 x 4.
        assertEquals(4, p.lanePre[1])
        assertEquals(8, p.laneStep[1])
        assertTrue(p.laneFrosted[0] && p.laneFrosted[1])
        assertEquals(GlassBlur.pairs(GlassBlur.radius(GlassBlur.kernelSigma(3.5f * dp, 4, 8))), p.lanePairs[0])
        assertEquals(GlassBlur.kernelSigma(8f * dp, 4, 8), p.laneSigma[1], 0f)
        // The taps of every lane sum to one.
        for (l in 0 until GlassPlan.LANES) {
            var sum = p.laneCenter[l]
            for (i in 0 until p.lanePairs[l]) sum += 2f * p.taps[(l * GlassBlur.MAX_PAIRS + i) * 2 + 1]
            assertEquals(1f, sum, 1e-5f)
        }
    }

    @Test
    fun theLiveStyleBlursPreDownsampledLanesAt420Dpi() {
        val d = 2.625f
        val pillBar = GlassRegion(8 * d, h - 68 * d, w - 16 * d, 60 * d, 30 * d, d, GlassKind.PILL)
        val sheet = GlassRegion(16 * d, 300f, w - 32 * d, 900f, 22 * d, d, GlassKind.CARD)
        val p = planned(pillBar, sheet, style = GlassStyle.LIVE)
        // The clear bar's 2 dp (5.25 px) still reduces 4 x 4, at the finer step a narrower blur needs.
        assertEquals(4, p.lanePre[0])
        assertEquals(4, p.laneStep[0])
        assertEquals(4, p.lanePre[1])
        assertEquals(8, p.laneStep[1])
        for (l in 0 until GlassPlan.LANES) {
            val sigma = (if (l == 0) 2f else 6f) * d
            val pre = p.lanePre[l]
            val s = p.laneStep[l]
            val k = p.laneSigma[l]
            // box + kernel + reconstruction = the spec's sigma (full-resolution px²)
            assertEquals(
                sigma * sigma,
                (pre * pre - 1) / 12f + pre * pre * k * k + (s * s - 1) / 6f,
                1e-3f * sigma * sigma,
            )
            assertTrue(k >= GlassBlur.MIN_PRE_KERNEL)
            // step / pre = 2: every output sits on a texel boundary, so the taps have no centre; 1: on a texel's own
            assertEquals(s / pre == 2, p.laneHalf[l])
            assertEquals(p.laneHalf[l], p.laneCenter[l] == 0f)
            assertTrue(2 * p.lanePairs[l] <= 12)
        }
        assertFalse(p.laneHalf[0])
        assertTrue(p.laneHalf[1])
        // At 420 dpi and every denser screen the bar stays on the 4 x 4 path, day and night.
        for (style in listOf(GlassStyle.LIVE, GlassStyle.LIVE_LIGHT)) for (density in
            floatArrayOf(2.625f, 2.75f, 2.8125f, 3f, 3.5f, 4f)) {
            assertEquals(4, GlassBlur.pre(GlassMaterial.of(GlassKind.BAR, style).blur * density))
        }
    }

    @Test
    fun theBlurReadsAFractionOfWhatItUsedTo() {
        val d = 2.625f
        val search = GlassRegion(12 * d, 48 * d, w - 24 * d, 56 * d, 28 * d, d, GlassKind.CARD)
        val fab = GlassRegion(w - 56 * d, 1500f, 44 * d, 44 * d, 22 * d, d, GlassKind.PILL)
        val scene = listOf(search, fab, fab.copy(top = 1500f + 56 * d))
        val former = formerBlurReads(scene, GlassStyle.DARK)
        assertTrue(former > 4_000_000L)
        // The same optics (Dark Mix) for under 30% of the reads, the live style for under 20%.
        assertTrue(blurReads(plannedList(scene, GlassStyle.DARK)) * 10 <= former * 3)
        assertTrue(blurReads(plannedList(scene, GlassStyle.LIVE)) * 5 <= former)
        val medium = GlassRegion(16 * d, 300f, w - 32 * d, 900f, 22 * d, d, GlassKind.CARD)
        val formerMedium = formerBlurReads(listOf(medium), GlassStyle.DARK)
        assertTrue(blurReads(planned(medium, style = GlassStyle.DARK)) * 10 <= formerMedium * 3)
        assertTrue(blurReads(planned(medium, style = GlassStyle.LIVE)) * 5 <= formerMedium)
    }

    @Test
    fun aLaneThatFrostsAgainGetsItsTapsBack() {
        val p = GlassPlan()
        p.plan(listOf(bar), 0, 0, w, h, GlassStyle.DARK, false)
        val center = p.laneCenter[0]
        val taps = p.taps.copyOf()
        p.plan(listOf(bar), 0, 0, w, h, GlassStyle(blurScale = 0f, tintScale = 0f), false)
        assertFalse(p.laneFrosted[0])
        assertEquals(1f, p.laneCenter[0], 0f)
        p.plan(listOf(bar), 0, 0, w, h, GlassStyle.DARK, false)
        assertEquals(center, p.laneCenter[0], 0f)
        for (i in 0 until 2 * p.lanePairs[0]) assertEquals(taps[i], p.taps[i], 0f)
    }

    @Test
    fun overlappingRegionsOfOneLaneBlurOnceAsTheirBoundingRectangle() {
        val a = pill.copy(top = 1500f)
        val b = pill.copy(top = 1500f + 56 * dp)
        val c = pill.copy(top = 1500f + 112 * dp)
        for (style in listOf(GlassStyle.DARK, GlassStyle.LIVE)) {
            val p = planned(a, b, style = style)
            assertEquals(2, p.count)
            assertTrue(p.blurs[0])
            assertFalse(p.blurs[1])
            assertEquals(0, p.group[1])
            for (j in 0 until 4) {
                assertEquals(p.frost[j], p.frost[4 + j])
                assertEquals(p.rows[j], p.rows[4 + j])
                assertEquals(p.down[j], p.down[4 + j])
                assertEquals(p.capture[j], p.capture[4 + j])
            }
            // The shared rectangle costs no more than both apart and covers each one's own.
            val alone = planned(a, style = style)
            val other = planned(b, style = style)
            assertTrue(area(p.frost, 0) <= area(alone.frost, 0) + area(other.frost, 0))
            for (q in listOf(alone, other)) {
                assertTrue(p.frost[0] <= q.frost[0] && p.frost[1] <= q.frost[1])
                assertTrue(p.frost[2] >= q.frost[2] && p.frost[3] >= q.frost[3])
            }
            // Each surface still reads blurred texels only: its frost clamp lies inside the shared rectangle.
            val s = p.laneStep[0].toFloat()
            for (k in 0 until 2) {
                val clamp = vec(p, k, GlassPlan.V_BLUR_CLAMP)
                assertTrue(clamp[0] >= (p.frost[0] + 0.5f) * s - 1e-3f && clamp[2] <= (p.frost[2] - 0.5f) * s + 1e-3f)
                assertTrue(
                    clamp[1] >= h - (p.frost[3] - 0.5f) * s - 1e-3f && clamp[3] <= h - (p.frost[1] + 0.5f) * s + 1e-3f,
                )
            }
            // A chain merges as a whole.
            val chain = planned(a, b, c, style = style)
            assertTrue(chain.blurs[0])
            assertFalse(chain.blurs[1])
            assertFalse(chain.blurs[2])
            assertEquals(0, chain.group[2])
        }
    }

    @Test
    fun distantRegionsAndOtherLanesBlurApart() {
        val p = planned(pill.copy(left = 20f, top = 200f), pill.copy(top = 2000f), card)
        assertTrue(p.blurs[0] && p.blurs[1] && p.blurs[2])
        // A pill on a card overlaps it, but the two blur differently and never share.
        val q = planned(card, pill.copy(left = card.left + 50f, top = card.top + 50f))
        assertTrue(q.blurs[0] && q.blurs[1])
        assertEquals(1, q.lane[0])
        assertEquals(0, q.lane[1])
        // Unfrosted glass draws no blur at all.
        val clear = planned(pill, pill.copy(top = pill.top + 10f), style = GlassStyle(blurScale = 0f, tintScale = 0f))
        assertFalse(clear.blurs[0] || clear.blurs[1])
    }

    @Test
    fun thePreDownsampleAveragesExactlyItsOwnCapturedPixels() {
        for (msaa in listOf(false, true)) {
            for (style in listOf(GlassStyle.DARK, GlassStyle.LIVE)) {
                val edge = pill.copy(left = w - 44 * dp + 3f, top = h - 44 * dp + 5f) // past the right and bottom edges
                val p = planned(card, bar, pill, edge, msaa = msaa, style = style)
                var checked = 0
                for (k in 0 until p.count) {
                    if (!p.blurs[k]) continue
                    val l = p.lane[k]
                    val pre = p.lanePre[l]
                    if (pre == 1) continue
                    val c = k * 4
                    assertEquals(p.capture[c] - p.originX, p.preBox[c])
                    assertEquals(p.capture[c + 1] - p.originY, p.preBox[c + 1])
                    assertEquals(p.capture[c + 2] - p.originX - 1, p.preBox[c + 2])
                    assertEquals(p.capture[c + 3] - p.originY - 1, p.preBox[c + 3])
                    // Small texel (a, b) reads capture texels (a * pre, b * pre) - origin + (0..pre - 1): all captured,
                    // except past the viewport's last row or column, which clamps to it (as the edge does everywhere).
                    for (a in intArrayOf(p.down[c], p.down[c + 2] - 1)) {
                        for (b in intArrayOf(p.down[c + 1], p.down[c + 3] - 1)) {
                            val x0 = a * pre - p.originX
                            val y0 = b * pre - p.originY
                            assertTrue(x0 >= p.preBox[c] && y0 >= p.preBox[c + 1])
                            assertTrue(x0 + pre - 1 <= p.preBox[c + 2] || (a + 1) * pre > w)
                            assertTrue(y0 + pre - 1 <= p.preBox[c + 3] || (b + 1) * pre > h)
                            assertTrue(x0 <= p.preBox[c + 2] && y0 <= p.preBox[c + 3])
                        }
                    }
                    // The quad is the down rectangle of the small texture.
                    val sw = p.smallWidth(l).toFloat()
                    val sh = p.smallHeight(l).toFloat()
                    assertEquals(p.down[c].toFloat(), (p.preQuad[c] + 1f) / 2f * sw, 1e-3f)
                    assertEquals(p.down[c + 1].toFloat(), (p.preQuad[c + 1] + 1f) / 2f * sh, 1e-3f)
                    assertEquals(p.down[c + 2].toFloat(), (p.preQuad[c + 2] + 1f) / 2f * sw, 1e-3f)
                    assertEquals(p.down[c + 3].toFloat(), (p.preQuad[c + 3] + 1f) / 2f * sh, 1e-3f)
                    checked++
                }
                assertTrue(checked >= 2)
            }
        }
    }

    @Test
    fun theBarAtTheBottomOfTheScreenIsAtTheBottomOfTheFramebuffer() {
        val p = planned(bar)
        // GL counts rows from the bottom: the bar's padded backdrop starts at row 0.
        assertEquals(0, p.capture[1])
        val top = h - bar.top // the bar's top edge, in GL rows
        assertTrue(p.capture[3] > top)
        assertTrue(p.capture[3] < top + 200)
        assertEquals(0, p.capture[0])
        assertEquals(w, p.capture[2])
    }

    @Test
    fun eachPassReadsWhatThePreviousOneWrote() {
        val cases =
            listOf(
                card to GlassStyle.DARK,
                bar to GlassStyle.DARK,
                card to GlassStyle.LIVE,
                bar to GlassStyle.LIVE,
                bar.copy(density = 1f) to GlassStyle.CLEAR_DARK, // 1.4 px: no pre-downsample
            )
        var unreduced = 0
        for ((region, style) in cases) {
            val p = planned(region, style = style)
            val l = p.lane[0]
            val s = p.laneStep[l]
            val pre = p.lanePre[l]
            assertEquals(0, s % pre)
            if (pre == 1) unreduced++
            val ratio = s / pre
            // The farthest source texel a pass reads from its output, in its source's texels.
            val tap = 2 * p.lanePairs[l]
            // frost (downsampled) inside rows (x downsampled, y by pre) inside down (small) inside capture (full)
            assertEquals(p.frost[0], p.rows[0])
            assertEquals(p.frost[2], p.rows[2])
            assertTrue(p.rows[1] <= p.frost[1] * ratio - tap || p.rows[1] == 0)
            assertTrue(p.rows[3] >= p.frost[3] * ratio + tap || p.rows[3] == p.tmpHeight(l))
            assertTrue(p.down[0] <= p.frost[0] * ratio - tap || p.down[0] == 0)
            assertTrue(p.down[2] >= p.frost[2] * ratio + tap || p.down[2] == p.smallWidth(l))
            assertEquals(p.rows[1], p.down[1])
            assertEquals(p.rows[3], p.down[3])
            assertEquals(p.down[0] * pre, p.capture[0])
            assertEquals(p.down[1] * pre, p.capture[1])
            assertEquals(min(w, p.down[2] * pre), p.capture[2])
            assertEquals(min(h, p.down[3] * pre), p.capture[3])
            assertTrue(p.rows[3] <= p.tmpHeight(l) && p.down[2] <= p.smallWidth(l) && p.frost[2] <= p.frostWidth(l))
            // The frosted rectangle covers the region itself.
            assertTrue(p.frost[0] * s <= region.left)
            assertTrue(p.frost[2] * s >= region.left + region.width)
            assertTrue(p.frost[1] * s <= h - (region.top + region.height))
            assertTrue(p.frost[3] * s >= h - region.top)
        }
        assertEquals(1, unreduced)
    }

    @Test
    fun aScreenPointReadsItsOwnFramebufferPixel() {
        val p = planned(card, bar)
        val out = FloatArray(2)
        for (k in 0 until p.count) {
            for ((sx, sy) in listOf(500.5f to 700.5f, 100.25f to 1100.75f, 540f to (h - 100f))) {
                p.captureTexel(k, sx, sy, p.areaWidth, p.areaHeight, out)
                // capture texel + origin = the framebuffer pixel (GL, y up) under the screen point
                assertEquals(sx, out[0] + p.originX, 1e-2f)
                assertEquals(h - sy, out[1] + p.originY, 1e-2f)
            }
        }
        // The top-left pixel's centre is the framebuffer's top row.
        p.captureTexel(0, 0.5f, 0.5f, p.areaWidth, p.areaHeight, out)
        assertEquals(h - 0.5f, out[1] + p.originY, 1e-2f)
    }

    @Test
    fun theCaptureAreaIsTheUnionOfTheCopies() {
        val p = planned(bar, pill)
        var x0 = Int.MAX_VALUE
        var y0 = Int.MAX_VALUE
        var x1 = 0
        var y1 = 0
        for (k in 0 until p.count) {
            x0 = minOf(x0, p.capture[k * 4])
            y0 = minOf(y0, p.capture[k * 4 + 1])
            x1 = maxOf(x1, p.capture[k * 4 + 2])
            y1 = maxOf(y1, p.capture[k * 4 + 3])
        }
        assertEquals(x0, p.originX)
        assertEquals(y0, p.originY)
        assertEquals(x1 - x0, p.areaWidth)
        assertEquals(y1 - y0, p.areaHeight)
        assertTrue(p.areaWidth <= w && p.areaHeight <= h)
    }

    @Test
    fun aMultisampledFramebufferKeepsEveryCopyInPlace() {
        val p = planned(pill, msaa = true)
        // ES 3.0 resolves only between identical rectangles: capture texel = framebuffer pixel.
        assertEquals(0, p.originX)
        assertEquals(0, p.originY)
        assertEquals(p.capture[2], p.areaWidth)
        assertEquals(p.capture[3], p.areaHeight)
    }

    @Test
    fun theQuadCoversTheSurfaceAndEveryVisibleShadowPixel() {
        val n = FloatArray(2)
        val cutoff = GlassPlan.SHADOW_CUTOFF
        for (style in listOf(GlassStyle.DARK, GlassStyle.LIVE, GlassStyle.LIGHT, GlassStyle.LIVE_LIGHT)) {
            for (region in listOf(bar, card, pill, pill.copy(alpha = 0.5f), pill.copy(alpha = 0.01f))) {
                val p = planned(region, style = style)
                val q = vec(p, 0, GlassPlan.V_QUAD)
                val left = (q[0] + 1f) / 2f * w
                val bottom = (1f - q[1]) / 2f * h
                val right = (q[2] + 1f) / 2f * w
                val top = (1f - q[3]) / 2f * h
                // The surface and its 1 px edge.
                assertTrue(left <= region.left - 1f + 1e-2f && right >= region.left + region.width + 1f - 1e-2f)
                assertTrue(top <= region.top - 1f + 1e-2f && bottom >= region.top + region.height + 1f - 1e-2f)
                val shape = vec(p, 0, GlassPlan.V_SHAPE)
                val shadow = vec(p, 0, GlassPlan.V_SHADOW)
                val contact = vec(p, 0, GlassPlan.V_CONTACT)
                val hx = region.width * 0.5f
                val hy = region.height * 0.5f
                val cx = region.left + hx
                val cy = region.top + hy
                // The composite shader's shadow alpha at a screen point (shadowAlpha, faded).
                fun alphaAt(x: Float, y: Float): Float {
                    fun cover(v: FloatArray): Float {
                        if (v[0] <= 0f) return 0f
                        val sigma = max(v[1], 0.3f)
                        val d = GlassOptics.sdBox(x - cx, y - cy - v[2], hx, hy, shape[0], n)
                        if (d >= 3.5f * sigma) return 0f
                        return v[0] * 0.5f * (1f - GlassOptics.erf(d / (sigma * 1.41421356f)))
                    }
                    return (1f - (1f - cover(shadow)) * (1f - cover(contact))) * region.alpha
                }
                // Outside the quad no shadow pixel reaches the cut-off (half an 8-bit step).
                for (t in 0..64) {
                    val fx = left + (right - left) * t / 64f
                    val fy = top + (bottom - top) * t / 64f
                    for ((x, y) in listOf(fx to top, fx to bottom, left to fy, right to fy)) {
                        assertTrue("$style ${region.kind} at $x, $y", alphaAt(x, y) < cutoff)
                    }
                }
                // ...and the quad is tight: 3 px inside its sides and bottom there is still shadow to draw.
                if (region.alpha == 1f) {
                    assertTrue(alphaAt(left + 3f, cy) >= cutoff)
                    assertTrue(alphaAt(right - 3f, cy) >= cutoff)
                    assertTrue(alphaAt(cx, bottom - 3f) >= cutoff)
                }
            }
        }
    }

    @Test
    fun aFabsQuadNoLongerDrawsItsInvisibleShadowTail() {
        val p = planned(pill)
        val q = vec(p, 0, GlassPlan.V_QUAD)
        val quad = (q[2] - q[0]) / 2f * w * ((q[3] - q[1]) / 2f * h)
        // The former quad: 3 sigmas plus the offset on every side.
        val m = GlassMaterial.DARK_BAR
        val reach =
            max(
                3f * 0.5f * m.shadowBlur * dp + m.shadowOffset * dp,
                3f * 0.5f * m.contactBlur * dp + m.contactOffset * dp,
            ) + 1f
        val former = (pill.width + 2f * reach) * (pill.height + 2f * reach)
        assertTrue(quad <= 0.65f * former)
        // A shadow pushed down needs less room above the surface than below it.
        val above = pill.top - (1f - q[3]) / 2f * h
        val below = (1f - q[1]) / 2f * h - (pill.top + pill.height)
        assertEquals(2f * m.shadowOffset * dp, below - above, 1e-2f)
        // An almost faded surface draws no shadow tail at all.
        val faded = vec(planned(pill.copy(alpha = 0.01f)), 0, GlassPlan.V_QUAD)
        assertEquals(pill.left - 1f, (faded[0] + 1f) / 2f * w, 1e-2f)
        assertEquals(0f, GlassPlan.shadowReach(0f, 10f), 0f)
        assertEquals(0f, GlassPlan.shadowReach(0.2f, Float.NaN), 0f)
    }

    @Test
    fun clampBoxesStayOrderedAtTheScreensEdges() {
        val corner = pill.copy(left = -30f, top = -30f, width = 40f, height = 40f, radius = 20f)
        val p = planned(corner)
        assertEquals(1, p.count)
        for (index in intArrayOf(GlassPlan.V_SHARP_CLAMP, GlassPlan.V_BLUR_CLAMP)) {
            val c = vec(p, 0, index)
            assertTrue(c[2] >= c[0])
            assertTrue(c[3] >= c[1])
        }
        assertTrue(p.capture[0] >= 0 && p.capture[3] <= h)
    }

    @Test
    fun pureClearGlassReadsOnlyTheCapture() {
        val p = planned(bar, style = GlassStyle(blurScale = 0f, tintScale = 0f))
        assertTrue(!p.laneFrosted[0])
        assertEquals(0f, vec(p, 0, GlassPlan.V_MIX)[3], 0f)
        val sharp = vec(p, 0, GlassPlan.V_SHARP_MAP)
        val frost = vec(p, 0, GlassPlan.V_BLUR_MAP)
        for (i in 0..3) assertEquals(sharp[i], frost[i], 0f)
        assertEquals(0f, vec(p, 0, GlassPlan.V_TINT)[3], 0f)
        assertEquals(0f, vec(p, 0, GlassPlan.V_TONE2)[3], 0f)
    }

    @Test
    fun theStyleReachesTheShader() {
        val p = planned(bar, style = GlassStyle.LIGHT)
        assertEquals(1f, vec(p, 0, GlassPlan.V_TONE)[3], 0f)
        val dark = planned(bar.copy(alpha = 0.5f, press = 2f))
        assertEquals(0f, vec(dark, 0, GlassPlan.V_TONE)[3], 0f)
        assertEquals(0.5f, vec(dark, 0, GlassPlan.V_MIX)[2], 0f)
        assertEquals(1f, vec(dark, 0, GlassPlan.V_LENS)[3], 0f) // press is clamped to 0..1
    }

    @Test
    fun aPressOnTheBarRaisesOneTabAndLeavesTheNextAlone() {
        val d = 2.625f
        val tabs =
            GlassRegion(
                100f,
                2000f,
                304 * d,
                60 * d,
                30 * d,
                d,
                GlassKind.BAR,
                press = 1f,
                focusX = 1f / 6f,
                focusY = 0.25f,
            )
        val press = vec(planned(tabs, style = GlassStyle.LIVE), 0, GlassPlan.V_PRESS)
        assertEquals(tabs.left + tabs.width / 6f, press[0], 1e-2f)
        assertEquals(tabs.top + tabs.height / 4f, press[1], 1e-2f)
        fun touch(x: Float) = GlassOptics.pressTouch((x - press[0]) * press[2], 1f)
        // Under the whole droplet (87 dp wide), fading out past its ends, and nothing at the neighbour's middle.
        assertTrue(touch(press[0] + 43.5f * d) in 0.15f..0.4f)
        assertEquals(0f, touch(press[0] + tabs.width / 3f), 0f)
        // Touched in the middle, the dome still reaches the rim above and below, so the edge gives way with it.
        assertTrue(GlassOptics.pressTouch(30f * d * press[3], 1f) in 0.2f..0.5f)
    }

    @Test
    fun aPressOnAPillKeepsItsSizeAsThePillGrows() {
        val d = 2.625f
        val search = GlassRegion(40f, 200f, 330 * d, 46 * d, 23 * d, d, GlassKind.PILL, press = 1f)
        val small = vec(planned(search, style = GlassStyle.LIVE), 0, GlassPlan.V_PRESS)
        assertEquals(1.4f * 46f * d, 1f / small[2], 0.01f)
        assertEquals(0.8f * 46f * d, 1f / small[3], 0.01f)
        val panel = vec(planned(search.copy(height = 600 * d), style = GlassStyle.LIVE), 0, GlassPlan.V_PRESS)
        assertEquals(84f * d, 1f / panel[2], 0.01f)
        assertEquals(48f * d, 1f / panel[3], 0.01f)
        // The farthest any read moves: a few dp, enough to see and too little to carry a label away.
        for (v in listOf(small, panel)) {
            val most = (0..100).maxOf { it / 100f - GlassOptics.pressRead(it / 100f, 1f) } / v[2] / d
            assertTrue("$most dp", most in 2.5f..4.5f)
        }
    }

    @Test
    fun onlyBarsAndPillsHaveAFocus() {
        val p = planned(card.copy(press = 1f, focusX = 0.1f), style = GlassStyle.LIVE)
        assertEquals(0f, vec(p, 0, GlassPlan.V_PRESS)[2], 0f)
        assertEquals(0f, vec(p, 0, GlassPlan.V_PRESS)[3], 0f)
        assertEquals(1f, vec(p, 0, GlassPlan.V_LENS)[3], 0f)
        // A card's light is the one it had: faint over a wide surface.
        val wide = 0.5f * max(card.width, card.height)
        assertEquals(0.16f + 0.14f * min(48f * dp / wide, 1f), vec(p, 0, GlassPlan.V_RIM2)[3], 1e-5f)
        // Nonsense aims at the middle or the nearest edge, and no light passes what the ink was checked against.
        for (region in listOf(bar, pill, pill.copy(width = 1f, height = 1f))) {
            val q = planned(region.copy(press = 1f, focusX = Float.NaN, focusY = 7f), style = GlassStyle.LIVE_LIGHT)
            val press = vec(q, 0, GlassPlan.V_PRESS)
            assertEquals(region.left + region.width / 2f, press[0], 1e-2f)
            assertEquals(region.top + region.height, press[1], 1e-2f)
            assertTrue(press.all { it.isFinite() } && press[2] > 0f && press[3] > 0f)
            assertTrue(vec(q, 0, GlassPlan.V_RIM2)[3] in 0.16f..0.3001f)
        }
    }

    @Test
    fun aPressAsksForNoMoreOfTheMapThanTheGlassAtRest() {
        for (region in listOf(bar, pill)) {
            val rest = planned(region, style = GlassStyle.LIVE)
            val pressed = planned(region.copy(press = 1f, focusX = 0f, focusY = 1f), style = GlassStyle.LIVE)
            for (rects in listOf(GlassPlan::capture, GlassPlan::down, GlassPlan::rows, GlassPlan::frost)) {
                assertTrue(rects(rest).contentEquals(rects(pressed)))
            }
            assertTrue(rest.passes.contentEquals(pressed.passes))
            // Of the material nothing changes but the press itself.
            for (index in 0 until GlassPlan.COMPOSITE) {
                if (index == GlassPlan.V_PRESS) continue
                for (i in 0..3) {
                    if (index == GlassPlan.V_LENS && i == 3) continue
                    assertEquals(vec(rest, 0, index)[i], vec(pressed, 0, index)[i], 0f)
                }
            }
        }
    }

    @Test
    fun theHorizontalPassSamplesTheCentreOfItsDownsampledTexel() {
        val i = 30
        val j = 40
        // Pre-downsampled: tmp texel (i, r) -> small point ((i + 0.5) * step / pre, r + 0.5), whose centre is the
        // full-resolution point ((i + 0.5) * step, (r + 0.5) * pre).
        val p = planned(bar)
        val s = p.laneStep[0]
        val pre = p.lanePre[0]
        assertTrue(pre > 1)
        val m = pass(p, 0, 0, GlassPlan.P_MAP)
        assertEquals((i + 0.5f) * s / pre, ((i + 0.5f) * m[0] + m[2]) * p.smallWidth(0), 1e-2f)
        assertEquals(j + 0.5f, ((j + 0.5f) * m[1] + m[3]) * p.smallHeight(0), 1e-2f)
        assertEquals(p.smallWidth(0).toFloat(), 1f / pass(p, 0, 0, GlassPlan.P_DIR)[0], 1e-2f)
        // Vertical: frosted texel (i, j) -> tmp column i at the small row (j + 0.5) * step / pre.
        val v = pass(p, 0, 1, GlassPlan.P_MAP)
        assertEquals(i + 0.5f, ((i + 0.5f) * v[0] + v[2]) * p.tmpWidth(0), 1e-2f)
        assertEquals((j + 0.5f) * s / pre, ((j + 0.5f) * v[1] + v[3]) * p.tmpHeight(0), 1e-2f)
        assertEquals(p.tmpHeight(0).toFloat(), 1f / pass(p, 0, 1, GlassPlan.P_DIR)[1], 1e-2f)
        // Without a pre-downsample: tmp texel (i, j) -> full-resolution ((i + 0.5) * step, j + 0.5) -> capture texel
        // minus the origin.
        val q = planned(bar.copy(density = 1f), style = GlassStyle.CLEAR_DARK)
        assertEquals(1, q.lanePre[0])
        val mq = pass(q, 0, 0, GlassPlan.P_MAP)
        assertEquals((i + 0.5f) * q.laneStep[0] - q.originX, ((i + 0.5f) * mq[0] + mq[2]) * q.areaWidth, 1e-2f)
        assertEquals(j + 0.5f - q.originY, ((j + 0.5f) * mq[1] + mq[3]) * q.areaHeight, 1e-2f)
    }

    @Test
    fun identicalFramesSkipReplanningAndRebindingAndInvalidationIsExact() {
        val p = GlassPlan()
        val list = listOf(bar, pill)
        p.plan(list, 0, 0, w, h, GlassStyle.LIVE, false)
        val gen1 = p.planGeneration
        assertEquals(1, gen1)
        // Same list instance and a fresh list with equal elements both skip planning.
        p.plan(list, 0, 0, w, h, GlassStyle.LIVE, false)
        assertEquals(gen1, p.planGeneration)
        p.plan(listOf(bar.copy(), pill.copy()), 0, 0, w, h, GlassStyle.LIVE, false)
        assertEquals(gen1, p.planGeneration)
        // Even a list containing a NaN region hits the cache cleanly.
        val nanList = listOf(bar.copy(left = Float.NaN), pill)
        p.plan(nanList, 0, 0, w, h, GlassStyle.LIVE, false)
        val genNan = p.planGeneration
        assertTrue(genNan > gen1)
        p.plan(listOf(bar.copy(left = Float.NaN), pill.copy()), 0, 0, w, h, GlassStyle.LIVE, false)
        assertEquals(genNan, p.planGeneration)

        // Every input change invalidates the plan.
        p.plan(list, 0, 0, w, h, GlassStyle.LIVE, false)
        var gen = p.planGeneration
        fun assertReplan(why: String, block: () -> Unit) {
            block()
            assertTrue(why, p.planGeneration > gen)
            gen = p.planGeneration
        }
        assertReplan("press") { p.plan(listOf(bar.copy(press = 0.5f), pill), 0, 0, w, h, GlassStyle.LIVE, false) }
        assertReplan("style") { p.plan(listOf(bar.copy(press = 0.5f), pill), 0, 0, w, h, GlassStyle.LIVE_LIGHT, false) }
        assertReplan("viewport origin") {
            p.plan(listOf(bar.copy(press = 0.5f), pill), 4, 0, w, h, GlassStyle.LIVE_LIGHT, false)
        }
        assertReplan("viewport size") {
            p.plan(listOf(bar.copy(press = 0.5f), pill), 4, 0, w - 10, h, GlassStyle.LIVE_LIGHT, false)
        }
        assertReplan("msaa") {
            p.plan(listOf(bar.copy(press = 0.5f), pill), 4, 0, w - 10, h, GlassStyle.LIVE_LIGHT, true)
        }
        assertReplan("empty viewport") { p.plan(list, 0, 0, 0, h, GlassStyle.LIVE, false) }
        assertEquals(0, p.count)
        assertEquals(0, p.blitCount)
        assertReplan("back to valid viewport") { p.plan(list, 0, 0, w, h, GlassStyle.LIVE, false) }
        assertEquals(2, p.count)

        // bind() supports an explicit capture origin and stays consistent with captureTexel().
        p.bind(w, h)
        val outDefault = FloatArray(2)
        p.captureTexel(0, 500f, h - 100f, w, h, outDefault)
        assertEquals(500f - p.originX, outDefault[0], 1e-2f)
        p.bind(w, h, ox = 0, oy = 0)
        val outShifted = FloatArray(2)
        p.captureTexel(0, 500f, h - 100f, w, h, outShifted)
        assertEquals(500f, outShifted[0], 1e-2f)
        assertEquals(100f, outShifted[1], 1e-2f)
    }

    @Test
    fun cachedShadowReachMatchesFreshPlanAcrossPressAlphaAndStyleChanges() {
        val reused = GlassPlan()
        val cases =
            listOf(
                listOf(bar, pill) to GlassStyle.LIVE,
                listOf(bar.copy(press = 1f), pill.copy(alpha = 0.4f)) to GlassStyle.LIVE,
                listOf(bar.copy(alpha = 0.4f), pill.copy(alpha = 1f), card) to GlassStyle.LIVE,
                listOf(bar, card) to GlassStyle.LIVE_LIGHT,
                listOf(bar.copy(density = 3.5f), card.copy(density = 3.5f)) to GlassStyle.DARK,
            )
        for ((regs, st) in cases) {
            reused.plan(regs, 0, 0, w, h, st, false)
            val fresh = GlassPlan().also { it.plan(regs, 0, 0, w, h, st, false) }
            assertEquals(fresh.count, reused.count)
            for (k in 0 until fresh.count) {
                val qFresh = vec(fresh, k, GlassPlan.V_QUAD)
                val qReused = vec(reused, k, GlassPlan.V_QUAD)
                for (j in 0 until 4) assertEquals("k=$k j=$j $st", qFresh[j], qReused[j], 0f)
            }
        }
    }

    @Test
    fun overlappingCrossLaneCapturesMergeWithoutAddingPixels() {
        // BAR (lane 0) at bottom + CARD (lane 1) right above it: different blur lanes, overlapping capture pads.
        val lowCard = GlassRegion(16 * dp, h - 396 * dp, w - 32 * dp, 320 * dp, 22 * dp, dp, GlassKind.CARD)
        val p = planned(bar, lowCard, style = GlassStyle.LIVE)
        assertEquals(2, p.count)
        assertEquals(0, p.lane[0])
        assertEquals(1, p.lane[1])
        assertEquals(1, p.blitCount)
        assertTrue(area(p.blits, 0) < area(p.capture, 0) + area(p.capture, 4))
        // Every region's capture is completely covered by a merged blit.
        for (k in 0 until p.count) {
            val c = k * 4
            var covered = false
            for (i in 0 until p.blitCount) {
                val b = i * 4
                if (
                    p.blits[b] <= p.capture[c] &&
                        p.blits[b + 1] <= p.capture[c + 1] &&
                        p.blits[b + 2] >= p.capture[c + 2] &&
                        p.blits[b + 3] >= p.capture[c + 3]
                )
                    covered = true
            }
            assertTrue("region $k covered by blits", covered)
        }
        // Distant regions stay separate blits.
        val distant = planned(bar, pill.copy(left = 20f, top = 40f), style = GlassStyle.LIVE)
        assertEquals(2, distant.blitCount)
    }

    @Test
    fun shadowInnerHoleStaysStrictlyInsideTheOpaqueSurfaceAndOverlapIsTracked() {
        val n = FloatArray(2)
        for (region in listOf(bar, card, pill, pill.copy(width = 16f, height = 16f, radius = 8f))) {
            val p = planned(region, style = GlassStyle.LIVE)
            assertTrue(p.hasShadow[0])
            val sqL = (p.surfaceQuad[0] + 1f) * 0.5f * w
            val sqB = (1f - p.surfaceQuad[1]) * 0.5f * h
            val sqR = (p.surfaceQuad[2] + 1f) * 0.5f * w
            val sqT = (1f - p.surfaceQuad[3]) * 0.5f * h
            assertEquals(region.left - 1f, sqL, 1e-2f)
            assertEquals(region.top - 1f, sqT, 1e-2f)
            assertEquals(region.left + region.width + 1f, sqR, 1e-2f)
            assertEquals(region.top + region.height + 1f, sqB, 1e-2f)

            val il = (p.shadowInner[0] + 1f) * 0.5f * w
            val ib = (1f - p.shadowInner[1]) * 0.5f * h
            val ir = (p.shadowInner[2] + 1f) * 0.5f * w
            val it = (1f - p.shadowInner[3]) * 0.5f * h
            assertTrue(il <= ir + 1e-3f && it <= ib + 1e-3f)
            val hx = region.width * 0.5f
            val hy = region.height * 0.5f
            val cx = region.left + hx
            val cy = region.top + hy
            val r = min(region.radius, min(hx, hy))
            for ((x, y) in listOf(il to it, ir to it, il to ib, ir to ib)) {
                val d = GlassOptics.sdBox(x - cx, y - cy, hx, hy, r, n)
                assertTrue("shadowInner corner ($x,$y) must stay strictly inside opaque surface: d=$d", d <= -1.0f)
            }
        }
        // Almost-transparent surface skips shadow completely.
        assertFalse(planned(pill.copy(alpha = 0.005f), style = GlassStyle.LIVE).hasShadow[0])
    }

    /** How far (px) the shadow of [k] reaches past its right side. */
    private fun shadowReach(p: GlassPlan, k: Int, region: GlassRegion) =
        (vec(p, k, GlassPlan.V_QUAD)[2] + 1f) * 0.5f * w - (region.left + region.width)

    @Test
    fun shadowsGoAheadOfTheSurfacesUntilOneFallsOnASurface() {
        val button = GlassRegion(40f, 1200f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL)
        val reach = shadowReach(planned(button, style = GlassStyle.LIVE), 0, button)
        assertTrue("$reach", reach > 4f)
        fun beside(gap: Float) =
            planned(button, button.copy(left = button.left + button.width + gap), style = GlassStyle.LIVE)
        // Far apart, and shadows that only meet each other: one run.
        assertEquals(2, beside(3 * reach).runEnd(0))
        assertEquals(2, beside(1.5f * reach).runEnd(0))
        // Near enough for the second one's shadow to fall on the first.
        val near = beside(0.5f * reach)
        assertEquals(1, near.runEnd(0))
        assertEquals(2, near.runEnd(1))
        // Something on top of a card casts its shadow on it, so the card has to be drawn first.
        val onCard = pill.copy(left = card.left + 20f, top = card.top + 20f)
        val stacked = planned(pill.copy(top = 40f), card, onCard, bar, style = GlassStyle.LIVE)
        assertEquals(4, stacked.count)
        assertEquals(2, stacked.runEnd(0))
        assertEquals(4, stacked.runEnd(2))
        // One without a shadow never waits.
        val faint = planned(card, onCard.copy(alpha = 0.005f), style = GlassStyle.LIVE)
        assertEquals(2, faint.count)
        assertFalse(faint.hasShadow[1])
        assertEquals(2, faint.runEnd(0))
    }
}
