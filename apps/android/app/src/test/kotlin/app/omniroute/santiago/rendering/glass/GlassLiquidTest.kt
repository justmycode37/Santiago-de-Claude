package app.omniroute.santiago.rendering.glass

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The live glass: what its three sliders do, and what holds at every setting of them. */
class GlassLiquidTest {
    private val steps = floatArrayOf(0f, 0.25f, 0.5f, 0.75f, 1f)
    private val white = floatArrayOf(1f, 1f, 1f)
    private val dayInk = srgb(0x1A1D21)
    private val dayInkSecondary = srgb(0x3F434B)

    private fun srgb(hex: Int) =
        floatArrayOf(((hex shr 16) and 0xFF) / 255f, ((hex shr 8) and 0xFF) / 255f, (hex and 0xFF) / 255f)

    private fun linear(hex: Int) = srgb(hex).let { c -> FloatArray(3) { GlassOptics.toLinear(c[it]) } }

    private fun of(kind: GlassKind, light: Boolean, frost: Float = 0.5f, tint: Float = 0.5f, depth: Float = 0.5f) =
        GlassMaterial.of(kind, GlassStyle.adjusted(light, frost, tint, depth))

    private fun everyMaterial(check: (GlassMaterial, String) -> Unit) {
        for (light in listOf(false, true)) for (kind in GlassKind.values()) {
            for (f in steps) for (t in steps) for (d in steps) check(
                of(kind, light, f, t, d),
                "$kind light=$light $f/$t/$d",
            )
        }
    }

    @Test
    fun theDefaultsAreTheDesignedLook() {
        assertEquals(GlassStyle.LIVE, GlassStyle.adjusted(light = false, frost = 0.5f, tint = 0.5f, depth = 0.5f))
        assertEquals(GlassStyle.LIVE_LIGHT, GlassStyle.adjusted(light = true, frost = 0.5f, tint = 0.5f, depth = 0.5f))
        assertFalse(GlassStyle.LIVE.light)
        assertTrue(GlassStyle.LIVE_LIGHT.light)
        assertNull(GlassStyle.DARK.tuning)
        assertEquals(2f, of(GlassKind.PILL, light = false).blur, 1e-3f)
        assertEquals(2f, of(GlassKind.BAR, light = true).blur, 1e-3f)
        assertEquals(6f, of(GlassKind.CARD, light = false).blur, 1e-3f)
        assertEquals(6f, of(GlassKind.CARD, light = true).blur, 1e-3f)
        assertEquals(0.16f, of(GlassKind.BAR, light = false).tintAlpha, 1e-4f)
        assertEquals(0.10f, of(GlassKind.BAR, light = true).tintAlpha, 1e-4f)
        assertEquals(0.20f, of(GlassKind.CARD, light = true).tintAlpha, 1e-4f)
        assertEquals(18f, of(GlassKind.BAR, light = false).bevel, 1e-3f)
        for (light in listOf(false, true)) for (kind in listOf(GlassKind.BAR, GlassKind.PILL)) {
            assertEquals(0.25f, of(kind, light).edgeSharp, 1e-3f)
            assertEquals(0.55f, of(kind, light).pressSharp, 1e-3f)
            assertEquals(0.015f, of(kind, light).dispersion, 1e-4f)
        }
        for (light in listOf(false, true)) {
            assertEquals(0.24f, of(GlassKind.CARD, light).edgeSharp, 1e-3f)
            assertEquals(0.035f, of(GlassKind.CARD, light).dispersion, 1e-4f)
        }
        // Day glass shines quietly: no milky top, no bright white lip.
        for (kind in GlassKind.values()) {
            assertEquals(0.08f, of(kind, light = true).sheen, 1e-4f)
            assertEquals(0.08f, of(kind, light = true).glow, 1e-4f)
        }
    }

    @Test
    fun nonsenseSlidersAreMadeSafe() {
        for (bad in floatArrayOf(Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY)) {
            assertEquals(GlassStyle.LIVE, GlassStyle.adjusted(false, bad, bad, bad))
        }
        assertEquals(GlassStyle.adjusted(true, 0f, 1f, 0f), GlassStyle.adjusted(true, -3f, 7f, -0.01f))
        everyMaterial { m, at ->
            for (v in
                floatArrayOf(
                    m.bevel,
                    m.refraction,
                    m.curve,
                    m.blur,
                    m.tintAlpha,
                    m.glow,
                    m.rimLit,
                    m.sheen,
                    m.shadowAlpha,
                )) {
                assertTrue(at, v.isFinite() && v >= 0f)
            }
            assertTrue(at, m.tintAlpha < 1f && m.rimLit <= 1.2f && m.mirrorStrength <= 1f)
        }
    }

    @Test
    fun everySliderRunsItsOwnPropertyOneWay() {
        for (light in listOf(false, true)) for (kind in GlassKind.values()) {
            for ((a, b) in steps.toList().zipWithNext()) {
                val f0 = of(kind, light, frost = a)
                val f1 = of(kind, light, frost = b)
                assertTrue(f1.blur > f0.blur && f1.edgeSharp < f0.edgeSharp && f1.pressSharp < f0.pressSharp)
                assertEquals(f0.copy(blur = f1.blur, edgeSharp = f1.edgeSharp, focusSharp = f1.focusSharp), f1)
                val t0 = of(kind, light, tint = a)
                val t1 = of(kind, light, tint = b)
                assertTrue(t1.tintAlpha > t0.tintAlpha)
                assertEquals(t0.copy(tintAlpha = t1.tintAlpha), t1)
                val d0 = of(kind, light, depth = a)
                val d1 = of(kind, light, depth = b)
                assertTrue(d1.bevel > d0.bevel && d1.refraction > d0.refraction && d1.fold > d0.fold)
                assertTrue(
                    d1.glow > d0.glow &&
                        d1.innerShadow > d0.innerShadow &&
                        d1.sheen > d0.sheen &&
                        d1.rimLit >= d0.rimLit,
                )
                assertEquals(d0.blur, d1.blur, 0f)
                assertEquals(d0.tintAlpha, d1.tintAlpha, 0f)
            }
            // Frost always frosts: a crisp map right under the text would make the local average flicker.
            assertTrue(GlassBlur.enabled(of(kind, light, frost = 0f).blur))
        }
    }

    @Test
    fun theLensNeverShowsAnythingTwice() {
        everyMaterial { m, at ->
            assertTrue("$at folds ${m.fold}", m.fold < 1f)
            // Reading further in for every step inwards, for each colour: a map point appears once at most.
            for (channel in floatArrayOf(-1f, 0f, 1f)) {
                val bend = m.refraction * (1f + channel * GlassMaterial.DISPERSION_SPREAD * m.dispersion)
                var last = -1f
                for (i in 0..300) {
                    val read = GlassOptics.lensRead(m.bevel * 1.1f * i / 300f, m.bevel, bend, m.curve)
                    assertTrue(at, read > last)
                    last = read
                }
            }
            // It meets the flat middle without a jump.
            assertEquals(m.bevel, GlassOptics.lensRead(m.bevel, m.bevel, m.refraction, m.curve), 0f)
            assertEquals(m.bevel, GlassOptics.lensRead(m.bevel * 0.9999f, m.bevel, m.refraction, m.curve), 0.01f)
        }
        // The spec's own lens folds: that is what drew labels twice.
        assertTrue(GlassMaterial.DARK_BAR.fold > 1f)
    }

    @Test
    fun aBarIsClearerAndBendsMoreThanACard() {
        for (light in listOf(false, true)) {
            val bar = of(GlassKind.BAR, light)
            val card = of(GlassKind.CARD, light)
            assertEquals(bar, of(GlassKind.PILL, light))
            assertTrue(bar.blur <= card.blur / 2f && bar.fold > card.fold && bar.edgeSharp > card.edgeSharp)
            // The edge shows the map several dp further in, with a quiet quarter of it crisp at the rim, half that
            // midway...
            assertTrue(GlassOptics.lensRead(0f, bar.bevel, bar.refraction, bar.curve) >= 7.5f)
            assertEquals(0.25f, GlassOptics.edgeSharp(0f, bar), 1e-3f)
            assertEquals(0.125f, GlassOptics.edgeSharp(4.5f, bar), 1e-3f)
            for (f in steps) assertTrue(
                of(GlassKind.BAR, light, frost = f).edgeSharp > of(GlassKind.CARD, light, frost = f).edgeSharp,
            )
        }
        // ...and at no setting does any of the crisp map reach the content.
        everyMaterial { m, at ->
            var last = 1f
            for (i in 0..40) {
                val s = GlassOptics.edgeSharp(GlassMaterial.CONTENT_INSET * i / 40f, m)
                assertTrue(at, s in 0f..last)
                last = s
            }
            assertEquals(at, 0f, GlassOptics.edgeSharp(m.glowWidth, m), 0f)
        }
        assertTrue(GlassShaders.COMPOSITE_FRAGMENT.contains("float sharp = uMix.x * mix(e, e2, uShape.w);"))
    }

    @Test
    fun aSmallSurfaceKeepsTheLensFromFolding() {
        val dp = 2.625f
        val plan = GlassPlan()
        for (size in floatArrayOf(6f, 24f, 44f, 60f)) for (d in steps) {
            plan.plan(
                listOf(GlassRegion(200f, 300f, 3f * size * dp, size * dp, size * dp, dp, GlassKind.PILL)),
                0,
                0,
                1080,
                2400,
                GlassStyle.adjusted(false, depth = d),
                false,
            )
            val bevel = plan.composite[GlassPlan.V_SHAPE * 4 + 1]
            val lens = GlassPlan.V_LENS * 4
            val slope = plan.composite[lens] * plan.composite[lens + 1] / bevel
            assertTrue(slope * (1f + GlassMaterial.DISPERSION_SPREAD * plan.composite[lens + 2]) < 1f)
            assertTrue(bevel <= size * dp * 0.5f)
        }
    }

    /** The fringe as it was: dropped at once below 0.2 px. The checks below must reject it. */
    private val hardCutFringe = { bend: Float, dispersion: Float ->
        val full = bend * dispersion * GlassMaterial.DISPERSION_SPREAD
        if (full * full >= 0.04f) full else 0f
    }

    /**
     * The shader's whole read of a glass pixel for one colour (-1, 0, 1: blue, green, red): the edge's lens, then the
     * dome of a pressed bar or pill, then the [fringe].
     */
    private fun read(
        p: GlassPlan,
        x: Float,
        y: Float,
        channel: Float,
        n: FloatArray,
        out: FloatArray,
        fringe: (Float, Float) -> Float = GlassOptics::fringe,
    ) {
        val v = p.composite
        val hx = v[GlassPlan.V_RECT * 4 + 2] * 0.5f
        val hy = v[GlassPlan.V_RECT * 4 + 3] * 0.5f
        val px = x - v[GlassPlan.V_RECT * 4] - hx
        val py = y - v[GlassPlan.V_RECT * 4 + 1] - hy
        val radius = v[GlassPlan.V_SHAPE * 4]
        val bevel = v[GlassPlan.V_SHAPE * 4 + 1]
        val press = v[GlassPlan.V_LENS * 4 + 3]
        val u = max(-GlassOptics.sdBox(px, py, hx, hy, radius, n), 0f)
        GlassOptics.sdBox(px, py, hx, hy, min(max(radius, bevel), min(hx, hy)), n)
        val bend =
            if (u < bevel) {
                v[GlassPlan.V_LENS * 4] * (1f - 0.16f * press) * (1f - u / bevel).pow(v[GlassPlan.V_LENS * 4 + 1])
            } else 0f
        val fx = v[GlassPlan.V_PRESS * 4]
        val fy = v[GlassPlan.V_PRESS * 4 + 1]
        val dx = x - n[0] * bend - fx
        val dy = y - n[1] * bend - fy
        val tx = dx * v[GlassPlan.V_PRESS * 4 + 2]
        val ty = dy * v[GlassPlan.V_PRESS * 4 + 3]
        // (a card has no dome: its zero half axes)
        val dome = if (v[GlassPlan.V_PRESS * 4 + 2] > 0f) GlassOptics.pressTouch(sqrt(tx * tx + ty * ty), press) else 0f
        val pull = 1f - GlassOptics.PRESS_BULGE * dome
        val spread = channel * fringe(bend, v[GlassPlan.V_LENS * 4 + 2])
        out[0] = fx + dx * pull + n[0] * spread
        out[1] = fy + dy * pull + n[1] * spread
    }

    @Test
    fun aPressNeverShowsAnythingTwiceEither() {
        val dp = 2.625f
        val shapes =
            listOf(
                GlassRegion(100f, 1900f, 304 * dp, 60 * dp, 30 * dp, dp, GlassKind.BAR),
                GlassRegion(60f, 200f, 330 * dp, 46 * dp, 23 * dp, dp, GlassKind.PILL),
                GlassRegion(800f, 900f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL),
            )
        val focuses = listOf(0.5f to 0.5f, 1f / 6f to 0.5f, 0.05f to 0.1f, 1f to 0f)
        val plan = GlassPlan()
        val n = FloatArray(2)
        val e = FloatArray(2)
        val w = FloatArray(2)
        val s = FloatArray(2)
        val o = FloatArray(2)
        val h = 0.25f
        for (shape in shapes) for (d in floatArrayOf(0f, 0.5f, 1f)) for (press in floatArrayOf(0.3f, 1f)) for ((
            fx, fy) in focuses) {
            val region = shape.copy(press = press, focusX = fx, focusY = fy)
            plan.plan(listOf(region), 0, 0, 1080, 2400, GlassStyle.adjusted(false, depth = d), false)
            val stepX = max(region.width / 40f, 3f)
            val stepY = max(region.height / 20f, 3f)
            var y = region.top + 1f
            while (y < region.top + region.height) {
                var x = region.left + 1f
                while (x < region.left + region.width) {
                    val inside =
                        GlassOptics.sdBox(
                            x - region.left - region.width / 2,
                            y - region.top - region.height / 2,
                            region.width / 2,
                            region.height / 2,
                            region.radius,
                            n,
                        ) < -2f * h
                    if (inside)
                        for (channel in floatArrayOf(-1f, 0f, 1f)) {
                            read(plan, x + h, y, channel, n, e)
                            read(plan, x - h, y, channel, n, w)
                            read(plan, x, y + h, channel, n, s)
                            read(plan, x, y - h, channel, n, o)
                            // A positive determinant everywhere: the picture is stretched and squeezed, never turned
                            // over.
                            val det = ((e[0] - w[0]) * (s[1] - o[1]) - (e[1] - w[1]) * (s[0] - o[0])) / (4f * h * h)
                            assertTrue("${region.kind} depth=$d press=$press focus=$fx,$fy at $x,$y: $det", det > 0.02f)
                        }
                    x += stepX
                }
                y += stepY
            }
        }
    }

    /**
     * A bar, a pill, a round button, a card and a small button (its lens shrinks to fit) at [dp] physical pixels per
     * dp.
     */
    private fun surfaces(dp: Float) =
        listOf(
            GlassRegion(20f, 20f, 304 * dp, 60 * dp, 30 * dp, dp, GlassKind.BAR),
            GlassRegion(20f, 20f, 330 * dp, 46 * dp, 23 * dp, dp, GlassKind.PILL),
            GlassRegion(20f, 20f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL),
            GlassRegion(20f, 20f, 244 * dp, 88 * dp, 22 * dp, dp, GlassKind.CARD),
            GlassRegion(20f, 20f, 24 * dp, 24 * dp, 12 * dp, dp, GlassKind.PILL),
        )

    private fun planned(region: GlassRegion, depth: Float) =
        GlassPlan().also {
            it.plan(listOf(region), 0, 0, 1600, 2400, GlassStyle.adjusted(false, depth = depth), false)
        }

    /**
     * The least the red or blue read moves on per pixel inwards from the edge, from the packed vectors, in steps far
     * finer than a pixel: what holds here holds for every place the pixel grid may fall on. Negative: it turns back.
     */
    private fun leastAdvance(plan: GlassPlan, fringe: (Float, Float) -> Float): Float {
        val v = plan.composite
        val bevel = v[GlassPlan.V_SHAPE * 4 + 1]
        val refraction = v[GlassPlan.V_LENS * 4] * (1f - 0.16f * v[GlassPlan.V_LENS * 4 + 3])
        val curve = v[GlassPlan.V_LENS * 4 + 1]
        val h = 1f / 16f
        var least = 9f
        for (channel in floatArrayOf(-1f, 1f)) {
            fun at(u: Float): Float {
                val read = GlassOptics.lensRead(u, bevel, refraction, curve)
                return read - channel * fringe(read - u, v[GlassPlan.V_LENS * 4 + 2])
            }
            for (i in 0 until floor(bevel / h).toInt()) least = min(least, (at((i + 1) * h) - at(i * h)) / h)
        }
        return least
    }

    /**
     * The smallest determinant of the red and blue reads between neighbouring pixels of [region]: the picture's local
     * area.
     */
    private fun leastArea(plan: GlassPlan, region: GlassRegion, fringe: (Float, Float) -> Float): Float {
        val n = FloatArray(2)
        val a = FloatArray(2)
        val b = FloatArray(2)
        val c = FloatArray(2)
        fun inside(x: Float, y: Float) =
            GlassOptics.sdBox(
                x - region.left - region.width / 2,
                y - region.top - region.height / 2,
                region.width / 2,
                region.height / 2,
                region.radius,
                n,
            ) < -1.5f
        var least = 9f
        var y = floor(region.top) + 0.5f
        while (y < region.top + region.height) {
            var x = floor(region.left) + 0.5f
            while (x < region.left + region.width) {
                if (inside(x, y) && inside(x + 1f, y) && inside(x, y + 1f))
                    for (channel in floatArrayOf(-1f, 1f)) {
                        read(plan, x, y, channel, n, a, fringe)
                        read(plan, x + 1f, y, channel, n, b, fringe)
                        read(plan, x, y + 1f, channel, n, c, fringe)
                        least = min(least, (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]))
                    }
                x += 1f
            }
            y += 1f
        }
        return least
    }

    @Test
    fun theColourFringeNeverTurnsTheReadBackAtAnyDensity() {
        for (dp in floatArrayOf(0.75f, 1f, 1.5f, 2f, 2.25f, 2.5f, 2.625f, 2.75f, 3f, 3.5f, 4f, 4.5f)) {
            for (shape in surfaces(dp)) for (press in floatArrayOf(0f, 0.5f, 1f)) for (d in 0..20) {
                val least = leastAdvance(planned(shape.copy(press = press), d / 20f), GlassOptics::fringe)
                assertTrue(
                    "${shape.kind} ${shape.height / dp} dp, density=$dp depth=${d / 20f} press=$press: $least",
                    least > 0.018f,
                )
            }
        }
        // Wherever a surface's size and the density put the start of the fringe, even right at the edge, where the lens
        // is
        // steepest: what it adds there still leaves the read going inwards.
        for (kind in GlassKind.values()) for (light in listOf(false, true)) for (i in 0..200) {
            val m = of(kind, light, depth = i / 200f)
            val share = m.dispersion * GlassMaterial.DISPERSION_SPREAD
            val steepest = m.antiBarcode * (1f + share + GlassOptics.FRINGE_FROM / (GlassOptics.FRINGE_GROWTH * share))
            assertTrue("$kind depth=${i / 200f}: $steepest", steepest < 0.98f)
        }
        // The hard cut turns back wherever it falls inside the lens, the designed look on a common screen included.
        for (dp in floatArrayOf(2.5f, 2.625f, 3f, 4f)) for (shape in surfaces(dp).take(4)) {
            val cut = leastAdvance(planned(shape, 0.5f), hardCutFringe)
            assertTrue("${shape.kind} density=$dp: $cut", cut < -1f)
        }
    }

    @Test
    fun neighbouringPixelsOfAButtonNeverSwapTheirRedOrBlueReads() {
        // Density and depth where the hard cut turned the picture over between real pixels, the default depth at 2.5
        // first.
        for ((dp, d) in
            listOf(2.5f to 0.5f, 2.5f to 0.48f, 2f to 0.55f, 2.25f to 0.52f, 2.625f to 0.46f, 2.75f to 0.45f)) {
            val button = surfaces(dp)[2]
            val plan = planned(button, d)
            val cut = leastArea(plan, button, hardCutFringe)
            val now = leastArea(plan, button, GlassOptics::fringe)
            assertTrue("density=$dp depth=$d: the old cut must fail here, $cut", cut <= 0f)
            assertTrue("density=$dp depth=$d: $now", now > 0.1f)
        }
        for ((fx, fy) in listOf(0.5f to 0.5f, 0.05f to 0.1f)) for (d in floatArrayOf(0.5f, 0.6f, 1f)) {
            val button = surfaces(2.5f)[2].copy(press = 1f, focusX = fx, focusY = fy)
            val now = leastArea(planned(button, d), button, GlassOptics::fringe)
            assertTrue("pressed at $fx,$fy depth=$d: $now", now > 0.02f)
        }
    }

    @Test
    fun theColourFringeGrowsFromNothingToTheDesignedEdge() {
        for (dispersion in floatArrayOf(0.01f, 0.015f, 0.035f, 0.06f)) {
            val share = dispersion * GlassMaterial.DISPERSION_SPREAD
            val from = GlassOptics.FRINGE_FROM / share
            // Nothing is read where nothing was read before: no pixel further in pays for the smooth start.
            assertEquals(0f, GlassOptics.fringe(from * 0.999f, dispersion), 0f)
            assertEquals(0f, GlassOptics.fringe(from * 1.0001f, dispersion), 1e-3f)
            var last = 0f
            for (i in 1..800) {
                val bend = from + i * 0.02f
                val fringe = GlassOptics.fringe(bend, dispersion)
                assertTrue("$dispersion at $bend", fringe >= last && fringe <= bend * share + 1e-5f)
                last = fringe
            }
            // Past the growth it is the plain fringe again.
            val full = from + GlassOptics.FRINGE_GROWTH * share * 1.001f
            assertEquals(full * share, GlassOptics.fringe(full, dispersion), 1e-4f)
        }
        // At the very edge of the resting glass the designed fringe stands, on the screens that ever showed one.
        for (dp in floatArrayOf(2.5f, 2.625f, 2.75f, 3f, 3.5f, 4f)) for (kind in GlassKind.values()) {
            val m = of(kind, light = false)
            val designed = m.refraction * dp * m.dispersion * GlassMaterial.DISPERSION_SPREAD
            assertTrue("$kind density=$dp", designed >= GlassOptics.FRINGE_FROM)
            assertEquals("$kind density=$dp", designed, GlassOptics.fringe(m.refraction * dp, m.dispersion), 1e-4f)
        }
    }

    @Test
    fun theShaderGrowsTheFringeInBeforeItReadsIt() {
        val f = GlassShaders.COMPOSITE_FRAGMENT
        val lines =
            listOf(
                "vec2 spread = bend * (uLens.z * ${GlassMaterial.DISPERSION_SPREAD});",
                "if (dot(spread, spread) >= 0.04) {",
                "float share = uLens.z * ${GlassMaterial.DISPERSION_SPREAD};",
                "spread *= min((1.0 - ${GlassOptics.FRINGE_FROM} / length(spread)) * " +
                    "(1.0 + ${GlassOptics.FRINGE_FROM} / (${GlassOptics.FRINGE_GROWTH} * share * share)), 1.0);",
                "c.r = backdrop(at + spread, sharp).r;",
                "c.b = backdrop(at - spread, sharp).b;",
            )
        var last = -1
        for (line in lines) {
            val i = f.indexOf(line)
            assertTrue(line, i > last && f.indexOf(line, i + 1) < 0)
            last = i
        }
        assertEquals(0.04f, GlassOptics.FRINGE_FROM * GlassOptics.FRINGE_FROM, 1e-7f)
        // Those two look-ups (after the function itself) and no other.
        assertEquals(3, Regex("backdrop\\(").findAll(f).count())
    }

    @Test
    fun thePressStaysAroundTheContactInsteadOfWashingTheSurface() {
        val f = GlassShaders.COMPOSITE_FRAGMENT
        for (line in
            listOf(
                "if (press > 0.0 && uPress.z > 0.0) {",
                "vec2 off = at - uPress.xy;",
                "vec2 t = off * uPress.zw;",
                "float dome = max(1.0 - dot(t, t), 0.0);",
                "touch *= dome * dome;",
                "at -= off * (${GlassOptics.PRESS_BULGE} * touch);",
                // Towards the frost's own focus, never past it: a deep frost stays a frost under the finger.
                "sharp += (uShape.z - sharp) * 0.5 * touch;",
            )) assertTrue(line, f.contains(line))
        // The dome moves the reads that follow, it adds none: the surface still samples `at` once per look-up.
        assertTrue(f.indexOf("vec2 at = s - bend;") < f.indexOf("at -= off"))
        assertTrue(f.indexOf("at -= off") < f.indexOf("vec3 soft = softAt(at);"))
        // All of its light goes through `touch`; the plain press only eases the edge's lens.
        assertFalse(f.contains("press * uRim2.w"))
        assertTrue(f.contains("float touch = press;"))
        // Only a night bar or pill trades the light over its map for the lift; a day press and a card (no dome) keep
        // theirs.
        assertTrue(f.contains("float lift = day < 0.5 && uPress.z > 0.0 ? touch : 0.0;"))
    }

    /** The resting edge is quiet; what a press brings into focus follows the frost alone, not that edge. */
    @Test
    fun aPressFocusesAsFarAsEverOverTheQuieterEdge() {
        val dp = 2.625f
        val plan = GlassPlan()
        // Frost, the resting rim's crisp share, the crisp share under a full press in the middle.
        val looks = listOf(Triple(0f, 0.80f, 0.40f), Triple(0.5f, 0.25f, 0.275f), Triple(1f, 0.08f, 0.04f))
        for (light in listOf(false, true)) for (kind in listOf(GlassKind.BAR, GlassKind.PILL)) {
            for ((frost, rest, pressed) in looks) for (d in steps) {
                val m = of(kind, light, frost = frost, depth = d)
                val at = "$kind light=$light frost=$frost depth=$d"
                assertEquals(at, rest, m.edgeSharp, 1e-3f)
                assertEquals(at, pressed, GlassOptics.pressSharp(0f, m, 1f), 1e-3f)
                assertEquals(at, 0f, GlassOptics.pressSharp(0f, m, 0f), 0f)
                assertEquals(at, rest, GlassOptics.pressSharp(m.edgeSharp, m, 0f), 1e-3f)
                val region = GlassRegion(20f, 300f, 600f, 160f, 80f, dp, kind, press = 1f)
                plan.plan(listOf(region), 0, 0, 1080, 2400, GlassStyle.adjusted(light, frost, 0.5f, d), false)
                assertEquals(at, m.edgeSharp, plan.composite[GlassPlan.V_MIX * 4], 0f)
                assertEquals(at, m.pressSharp, plan.composite[GlassPlan.V_SHAPE * 4 + 2], 0f)
            }
            for (f in steps) of(kind, light, frost = f).let {
                assertTrue(it.pressSharp >= it.edgeSharp && it.pressSharp <= 0.8f)
            }
            // The colour fringe is a trace at the designed depth and still spans the old range.
            for ((d, spread) in listOf(0f to 0.01f, 0.5f to 0.015f, 1f to 0.06f)) {
                assertEquals(spread, of(kind, light, depth = d).dispersion, 1e-4f)
            }
        }
        // Cards and the presets have one value for both.
        for (light in listOf(false, true)) for (f in steps) of(GlassKind.CARD, light, frost = f).let {
            assertEquals(it.edgeSharp, it.pressSharp, 0f)
        }
        for (m in
            listOf(
                GlassMaterial.DARK_BAR,
                GlassMaterial.DARK_SHEET,
                GlassMaterial.LIGHT_BAR,
                GlassMaterial.LIGHT_SHEET,
            )) {
            assertEquals(m.edgeSharp, m.pressSharp, 0f)
        }
    }

    /**
     * What a full press leaves between two pixels in one neighbourhood on night glass, in finished 8-bit luma, against
     * rest.
     */
    private fun pressedAgainstRest(
        m: GlassMaterial,
        a: Float,
        b: Float,
        lm: Float,
        press: Float = 1f,
    ): Pair<Float, Float> {
        val x = FloatArray(3)
        val y = FloatArray(3)
        fun apart(lift: Float): Float {
            GlassOptics.interiorSrgb(floatArrayOf(a, a, a), lm, m, 0f, 0f, x, lift)
            GlassOptics.interiorSrgb(floatArrayOf(b, b, b), lm, m, 0f, 0f, y, lift)
            return 255f * GlassOptics.luma(x[0] - y[0], x[1] - y[1], x[2] - y[2])
        }
        return apart(press) to apart(0f)
    }

    @Test
    fun aNightPressBringsTheMapOutInsteadOfWashingIt() {
        for (kind in listOf(GlassKind.BAR, GlassKind.PILL)) for (t in steps) for (press in floatArrayOf(0.3f, 1f)) {
            val m = of(kind, light = false, tint = t)
            // From a black street block to a white one, a fine line 30 % off its surroundings either way stays easier
            // to see.
            for (lm in floatArrayOf(0.005f, 0.01f, 0.03f, 0.05f, 0.08f, 0.15f, 0.25f, 0.5f, 0.75f)) {
                val (pressed, rest) = pressedAgainstRest(m, lm * 1.3f, lm * 0.7f, lm, press)
                assertTrue(
                    "$kind tint=$t press=$press around $lm: $pressed, at rest $rest",
                    pressed > rest * (1f + 0.1f * press),
                )
            }
        }
        // Over the night map's own colours it is well over a tenth.
        val (pressed, rest) = pressedAgainstRest(of(GlassKind.PILL, light = false), 0.045f, 0.015f, 0.03f)
        assertTrue("$pressed, at rest $rest", pressed > rest * 1.25f)
    }

    @Test
    fun aNightPressNeverCrushesOrSwapsTones() {
        val out = FloatArray(3)
        for (d in floatArrayOf(0f, 0.5f, 1f)) for (lift in floatArrayOf(0.2f, 0.6f, 1f)) for (lm in
            floatArrayOf(0f, 0.004f, 0.03f, 0.056f, 0.1f, 0.3f, 1f)) {
            val m = of(GlassKind.PILL, light = false, depth = d)
            val gain = GlassOptics.limitGain(lm, m.lumLimit, m.lumKnee)
            var last = -1f
            for (i in 0..400) {
                val l = (i / 400f).pow(2)
                val lit = l * GlassOptics.pressLift(l, lm, gain, m, lift)
                assertTrue("at $l in $lm", lit > last)
                assertTrue(lit >= l * (1f - GlassOptics.PRESS_DETAIL) - 1e-6f)
                last = lit
                // However far it lifts, a pixel stays under the limit text relies on.
                GlassOptics.interiorSrgb(floatArrayOf(l, l, l), lm, m, 0f, 0f, out, lift)
                assertTrue("at $l in $lm", GlassOptics.relativeLuminance(out) <= m.lumPeak + 1e-4f)
            }
        }
        // Whole neighbourhoods keep their order too: the light a dark one gains fades before the limit does its work.
        val m = of(GlassKind.PILL, light = false)
        var last = -1f
        for (i in 0..500) {
            val lm = (i / 500f).pow(2)
            val gain = GlassOptics.limitGain(lm, m.lumLimit, m.lumKnee)
            val lit = lm * gain * GlassOptics.pressLift(lm, lm, gain, m, 1f)
            assertTrue("around $lm", lit >= last - 1e-6f)
            last = lit
        }
    }

    @Test
    fun aPressAtRestChangesNothingAndItsEdgeLightStaysWithinTheOldOne() {
        val m = of(GlassKind.PILL, light = false)
        for (l in floatArrayOf(0f, 0.01f, 0.2f, 1f)) for (lm in floatArrayOf(0f, 0.03f, 1f)) {
            assertEquals(1f, GlassOptics.pressLift(l, lm, GlassOptics.limitGain(lm, m.lumLimit, m.lumKnee), m, 0f), 0f)
        }
        for (i in 0..20) {
            val touch = i / 20f
            assertEquals(touch, GlassOptics.edgePress(touch, 0f), 0f)
            assertTrue(GlassOptics.edgePress(touch, touch) in touch..1f)
        }
        // No light of a press over a night bar's or pill's map, as much as ever over a card's and by day.
        for (kind in listOf(GlassKind.BAR, GlassKind.PILL)) {
            assertEquals(of(kind, false).sheen * 1.3f, GlassOptics.mostHighlight(of(kind, false), 0.3f), 1e-6f)
        }
        assertEquals(
            of(GlassKind.CARD, false).sheen * 1.3f + 0.036f,
            GlassOptics.mostHighlight(of(GlassKind.CARD, false), 0.3f),
            1e-6f,
        )
        for (kind in GlassKind.values()) {
            assertEquals(of(kind, true).sheen * 1.3f + 0.105f, GlassOptics.mostHighlight(of(kind, true), 0.3f), 1e-6f)
        }
    }

    @Test
    fun lightAndShadeEndBeforeTheContent() {
        everyMaterial { m, at -> assertTrue(at, m.glowWidth < GlassMaterial.CONTENT_INSET) }
        val f = GlassShaders.COMPOSITE_FRAGMENT
        assertTrue(f.contains("float e = 1.0 - clamp(u / max(uGlow.y, 1e-3), 0.0, 1.0);"))
        assertTrue(f.contains("float toned = (1.0 - uTone2.z * e2) * uTone2.w;"))
        // After the glass's own colour only the light zone, the press gathered in it, and the dither follow.
        val tail = f.substring(f.indexOf("acc = mix(acc, body, uTint.a);"))
        assertTrue(tail.indexOf("if (e > 0.0) {") in 0 until tail.indexOf("acc = mirrorRim("))
        assertTrue(tail.contains("acc = mix(acc, vec3(1.0), (touch + lift * (1.0 - touch)) * uRim2.w * e);"))
    }

    /**
     * The promise: secondary text at 4.5:1 or better at every slider setting, over any map pixel in any surroundings,
     * under the brightest highlight and a full press, with the glass's colour leaning either way.
     */
    @Test
    fun textStaysReadableAtEverySettingOverAnyBackdrop() {
        val pixels =
            intArrayOf(
                    0xFFFFFF,
                    0x000000,
                    0x808080,
                    0xFF0000,
                    0x00FF00,
                    0x0000FF,
                    0xFFFF00,
                    0x00FFFF,
                    0xFF00FF,
                    0xF2EFE9,
                    0xC5DFF5,
                    0xE2231A,
                    0x3D4A2A,
                    0x10131A,
                    0x434A66,
                )
                .map { linear(it) }
        val around = floatArrayOf(0f, 0.01f, 0.04f, 0.1f, 0.25f, 0.5f, 0.75f, 1f)
        val out = FloatArray(3)
        for (light in listOf(false, true)) for (kind in GlassKind.values()) for (t in steps) for (d in
            floatArrayOf(0f, 0.5f, 1f)) {
            val m = of(kind, light, tint = t, depth = d)
            for (high in floatArrayOf(0f, GlassOptics.mostHighlight(m, 0.30f))) for (sweep in
                floatArrayOf(-1.4143f, 0f, 1.4143f)) {
                for (rgb in pixels) for (lm in around) for (lift in
                    if (light || m.sheet) floatArrayOf(0f) else floatArrayOf(0f, 0.5f, 1f)) {
                    GlassOptics.interiorSrgb(rgb, lm, m, high, sweep, out, lift)
                    val at = "$kind light=$light tint=$t depth=$d high=$high lift=$lift over ${rgb.toList()} in $lm"
                    if (light) {
                        assertTrue(at, GlassOptics.contrast(dayInkSecondary, 1f, out) >= 4.5f)
                        assertTrue(at, GlassOptics.contrast(dayInk, 1f, out) >= 7f)
                    } else {
                        assertTrue(at, GlassOptics.contrast(white, 0.78f, out) >= 4.5f)
                        assertTrue(at, GlassOptics.contrast(white, 1f, out) >= 6.5f)
                    }
                }
            }
        }
    }

    /** The day bar's thin tint costs no contrast: accent ink on a pressed key over a dark red map is the worst case. */
    @Test
    fun theClearDayBarKeepsItsAccentInkReadable() {
        val out = FloatArray(3)
        val pressed = srgb(0x1A1D21)
        for (hex in intArrayOf(0x000000, 0x141820, 0x0B3B17, 0x0B2D5C, 0x4A0D12, 0x7F7F7F, 0xF2EFE9, 0xFFFFFF)) {
            GlassOptics.interiorSrgb(linear(hex), of(GlassKind.BAR, true), out)
            val key = FloatArray(3) { out[it] + (pressed[it] - out[it]) * 0x24 / 255f }
            assertTrue("#%06X".format(hex), GlassOptics.contrast(srgb(0x1E467A), 1f, key) >= 4.5f)
        }
    }

    @Test
    fun theGlassStaysClearInsteadOfTurningIntoAPlate() {
        // Day glass over the day map is close to the map's own brightness, and never grey.
        for (hex in intArrayOf(0xFFFFFF, 0xF2F4F1, 0xC5DFF5, 0xC3C6D0)) {
            val glass = FloatArray(3).also { GlassOptics.interiorSrgb(linear(hex), of(GlassKind.BAR, true), it) }
            val map = GlassOptics.relativeLuminance(srgb(hex))
            assertTrue("#%06X".format(hex), GlassOptics.relativeLuminance(glass) >= map * 0.95f)
        }
        // Night glass over the night map neither blackens it nor turns it into a grey plate.
        for (hex in intArrayOf(0x10131A, 0x37383B, 0x434A66)) {
            val glass = FloatArray(3).also { GlassOptics.interiorSrgb(linear(hex), of(GlassKind.BAR, false), it) }
            val map = GlassOptics.relativeLuminance(srgb(hex))
            assertTrue(GlassOptics.relativeLuminance(glass) in map * 0.8f..map + 0.02f)
        }
        // A white road and a grey roof in one neighbourhood stay apart, under either glass, even where it tones most.
        fun apart(light: Boolean, a: Int, b: Int, lm: Float): Float {
            val m = of(GlassKind.BAR, light)
            val x = FloatArray(3).also { GlassOptics.interiorSrgb(linear(a), lm, m, 0f, 0f, it) }
            val y = FloatArray(3).also { GlassOptics.interiorSrgb(linear(b), lm, m, 0f, 0f, it) }
            return GlassOptics.luma(x[0], x[1], x[2]) - GlassOptics.luma(y[0], y[1], y[2])
        }
        assertTrue(apart(light = false, a = 0xFFFFFF, b = 0xC3C6D0, lm = 0.7f) >= 0.06f)
        assertTrue(apart(light = true, a = 0x5A5F78, b = 0x10131A, lm = 0.03f) >= 0.08f)
        // Even at full tint the night glass is a blue slate, not black, and the day glass a warm white.
        val night =
            FloatArray(3).also {
                GlassOptics.interiorSrgb(floatArrayOf(0f, 0f, 0f), of(GlassKind.BAR, false, tint = 1f), it)
            }
        assertTrue(night[2] > night[0] && night[2] >= 0.16f)
        val day =
            FloatArray(3).also {
                GlassOptics.interiorSrgb(floatArrayOf(0f, 0f, 0f), of(GlassKind.BAR, true, tint = 1f), it)
            }
        assertTrue(day[0] > day[2] && day[2] >= 0.85f)
    }

    @Test
    fun colourSurvivesTheToning() {
        fun chroma(c: FloatArray) = maxOf(c[0], c[1], c[2]) - minOf(c[0], c[1], c[2])
        for (hex in intArrayOf(0xAAD3DF, 0x3D6A2A, 0xE2231A)) for (light in listOf(false, true)) {
            val live = FloatArray(3).also { GlassOptics.interiorSrgb(linear(hex), of(GlassKind.BAR, light), it) }
            assertTrue("#%06X light=$light".format(hex), chroma(live) >= 0.06f)
        }
    }

    /** The shader's own toning lines, which [GlassOptics.interiorSrgb] repeats. */
    @Test
    fun theCpuMathsIsTheShaders() {
        val f = GlassShaders.COMPOSITE_FRAGMENT
        for (line in
            listOf(
                "bend = n * (uLens.x * (1.0 - 0.16 * press) * pow(1.0 - u / bevel, uLens.y));",
                "vec2 at = s - bend;",
                "vec2 spread = bend * (uLens.z * ${GlassMaterial.DISPERSION_SPREAD});",
                "float srgbLm = (day >= 0.5 || (uSheen.x > 0.0 && q.y < uSheen.y)) ? toSrgb1(lm) : 0.0;",
                "* (0.7 + 0.6 * srgbLm);",
                "high += (touch - lift) * uRim2.w * (day < 0.5 ? 0.12 : 0.35);",
                "vec3 k = max(lm + (c - lm) * (1.0 + uContact.w * (1.0 - gain)), 0.0) * gain;",
                "float room = max(1.0 - lm * gain / uTone.y, 0.0);",
                "k *= 1.0 + lift * (${GlassOptics.PRESS_ROOM} * room * room + ${GlassOptics.PRESS_DETAIL} * (l0 - lm) / (l0 + lm + 1e-4));",
                "k = limitLum(k + high, uTone2.x, uTone2.y);",
                "acc = toSrgb(mix(c, k, toned));",
                "vec3 raw = toSrgb(c);",
                "float im = 1.0 - srgbLm;",
                "vec3 k = max(im + (1.0 - raw - im) * (1.0 + uContact.w * (1.0 - gain)), 0.0) * gain;",
                "k = 1.0 - limitLum(k * (1.0 - high), 1.0 - uTone2.x, uTone2.y);",
                "vec3 body = clamp(uTint.rgb + sweep * vec3(0.012, 0.002, -0.014), 0.0, 1.0);",
            )) assertTrue(line, f.contains(line))
        // No clock: a still map under still glass draws the same picture, so an idle map stays idle.
        assertFalse(Regex("uniform \\w+ u(Time|Clock|Phase)").containsMatchIn(f))
        val plan = GlassPlan()
        val region = GlassRegion(20f, 300f, 600f, 120f, 60f, 2.625f, GlassKind.BAR)
        plan.plan(listOf(region), 0, 0, 1080, 2400, GlassStyle.LIVE_LIGHT, false)
        assertEquals(
            GlassMaterial.of(GlassKind.BAR, GlassStyle.LIVE_LIGHT).detail,
            plan.composite[GlassPlan.V_CONTACT * 4 + 3],
            0f,
        )
    }
}
