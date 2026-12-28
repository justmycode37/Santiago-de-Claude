package app.omniroute.santiago.rendering.glass

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassMirrorRimTest {
    private val w = 1080
    private val h = 2400
    private val dp = 2.75f

    private fun planned(
        vararg regions: GlassRegion,
        style: GlassStyle = GlassStyle.DARK,
        msaa: Boolean = false,
        vpW: Int = w,
        vpH: Int = h,
    ) =
        GlassPlan().also {
            it.plan(regions.toList(), 0, 0, vpW, vpH, style, msaa)
            it.bind(maxOf(it.areaWidth, 1), maxOf(it.areaHeight, 1))
        }

    /** Mirrors [GlassShaders.COMPOSITE_FRAGMENT]'s viewport-intersected mirrorRim available-reach calculation. */
    private fun mirrorRimAvailCpu(
        rimX: Float,
        rimY: Float,
        nx: Float,
        ny: Float,
        reach: Float,
        clampBox: FloatArray,
        vpW: Float,
        vpH: Float,
    ): Float {
        val availMinX = max(clampBox[0], 0f)
        val availMinY = max(clampBox[1], 0f)
        val availMaxX = min(clampBox[2], vpW)
        val availMaxY = min(clampBox[3], vpH)
        if (availMinX > availMaxX || availMinY > availMaxY) return 0f
        val tx = (rimX + nx * reach).coerceIn(availMinX, availMaxX)
        val ty = (rimY + ny * reach).coerceIn(availMinY, availMaxY)
        return (tx - rimX) * nx + (ty - rimY) * ny
    }

    private fun vec(p: GlassPlan, k: Int, index: Int) =
        FloatArray(4) { p.composite[(k * GlassPlan.COMPOSITE + index) * 4 + it] }

    private fun linear(hex: Int) =
        floatArrayOf(
            GlassOptics.toLinear(((hex shr 16) and 0xFF) / 255f),
            GlassOptics.toLinear(((hex shr 8) and 0xFF) / 255f),
            GlassOptics.toLinear((hex and 0xFF) / 255f),
        )

    private fun smoothstep(edge0: Float, edge1: Float, x: Float): Float {
        val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
        return t * t * (3f - 2f * t)
    }

    /** Mirrors [GlassShaders.COMPOSITE_FRAGMENT]'s mirrorRim math on the CPU for linear [seenLin]/[underLin]. */
    private fun mirrorRimCpu(
        colSrgb: FloatArray,
        seenLin: FloatArray,
        underLin: FloatArray,
        u: Float,
        bevel: Float,
        hair: Float,
        avail: Float,
        amount: Float = 1f,
    ): FloatArray {
        val out = colSrgb.copyOf()
        if (u >= bevel || amount <= 0f) return out
        val into = (u / max(bevel, 1e-3f)).coerceIn(0f, 1f)
        val hh = max(hair, 1e-3f)
        var env = 0.5f * (1f - into) * (1f - into) * amount
        if (env <= 0.0005f || avail <= 0f) return out
        env *= smoothstep(0f, max(2f * hh, 1f), avail)
        if (env <= 0.0005f) return out

        val seen = FloatArray(3) { GlassOptics.toSrgb(seenLin[it]) }
        val under = FloatArray(3) { GlassOptics.toSrgb(underLin[it]) }
        val delta = FloatArray(3) { (seen[it] - under[it]) * 2.2f }
        val strength = max(abs(delta[0]), max(abs(delta[1]), abs(delta[2])))
        if (strength <= 1e-4f) return out
        val weight = env * min(strength, 1f)
        for (i in 0..2) {
            val hue = delta[i] / strength
            var c = out[i] * (1f - max(-hue, 0f) * (weight * 0.65f))
            c += max((under[i] + hue).coerceIn(0f, 1f) - c, 0f) * weight
            out[i] = c
        }
        return out
    }

    @Test
    fun mirrorStrengthIsEnabledAcrossPresetsAndInvariantToScaling() {
        for (m in
            listOf(
                GlassMaterial.DARK_BAR,
                GlassMaterial.DARK_SHEET,
                GlassMaterial.LIGHT_BAR,
                GlassMaterial.LIGHT_SHEET,
            )) {
            assertEquals(1f, m.mirrorStrength, 0f)
        }
        for (style in
            listOf(
                GlassStyle.DARK,
                GlassStyle.LIGHT,
                GlassStyle.CLEAR_DARK,
                GlassStyle(blurScale = 0f, tintScale = 0f),
            )) {
            assertEquals(1f, GlassMaterial.of(GlassKind.BAR, style).mirrorStrength, 0f)
            assertEquals(1f, GlassMaterial.of(GlassKind.CARD, style).mirrorStrength, 0f)
        }
        val disabled = GlassMaterial.DARK_BAR.copy(mirrorStrength = 0f).scaled(0.4f, 0.75f)
        assertEquals(0f, disabled.mirrorStrength, 0f)
    }

    @Test
    fun mirrorReachMatchesSpecForBarsAndPillsAndCapsTallCards() {
        val bar = GlassRegion(8 * dp, h - 68 * dp, w - 16 * dp, 60 * dp, 30 * dp, dp, GlassKind.BAR)
        val pill = GlassRegion(400f, 800f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL)
        val tiny = GlassRegion(400f, 600f, 20f, 12f, 6f, dp, GlassKind.PILL)
        val card = GlassRegion(16 * dp, 300f, w - 32 * dp, 900f, 22 * dp, dp, GlassKind.CARD)

        val p = planned(bar, pill, tiny, card)
        assertEquals(0.55f * 60f * dp, vec(p, 0, GlassPlan.V_SHEEN)[2], 1e-3f)
        assertEquals(1f, vec(p, 0, GlassPlan.V_SHEEN)[3], 0f)
        assertEquals(0.55f * 44f * dp, vec(p, 1, GlassPlan.V_SHEEN)[2], 1e-3f)
        assertEquals(GlassPlan.MIN_MIRROR_REACH_DP * dp, vec(p, 2, GlassPlan.V_SHEEN)[2], 1e-3f)
        assertEquals(GlassPlan.MAX_MIRROR_REACH_DP * dp, vec(p, 3, GlassPlan.V_SHEEN)[2], 1e-3f)
        assertTrue(GlassPlan.MAX_MIRROR_REACH_DP < 96f)
        assertEquals(0f, GlassPlan.mirrorReach(165f, dp, 0f), 0f)
    }

    @Test
    fun retainedPaddedCropsCoverMirrorReachWithoutWholeViewportExpansion() {
        val pill = GlassRegion(420f, 900f, 44 * dp, 44 * dp, 22 * dp, dp, GlassKind.PILL)
        val frosted = planned(pill, style = GlassStyle.DARK)
        val reach = vec(frosted, 0, GlassPlan.V_SHEEN)[2]
        val blurClamp = vec(frosted, 0, GlassPlan.V_BLUR_CLAMP)
        assertTrue(blurClamp[0] <= pill.left - reach)
        assertTrue(blurClamp[1] <= pill.top - reach)
        assertTrue(blurClamp[2] >= pill.left + pill.width + reach)
        assertTrue(blurClamp[3] >= pill.top + pill.height + reach)
        assertTrue(frosted.areaWidth < w / 2 && frosted.areaHeight < h / 4)

        val clear = planned(pill, style = GlassStyle(blurScale = 0f, tintScale = 0f))
        assertFalse(clear.laneFrosted[0])
        val sharpClamp = vec(clear, 0, GlassPlan.V_SHARP_CLAMP)
        assertTrue(sharpClamp[0] <= pill.left - reach)
        assertTrue(sharpClamp[1] <= pill.top - reach)
        assertTrue(sharpClamp[2] >= pill.left + pill.width + reach)
        assertTrue(sharpClamp[3] >= pill.top + pill.height + reach)

        val flushCard = GlassRegion(0f, h - 400f, w.toFloat(), 400f, 22 * dp, dp, GlassKind.CARD)
        val edgePlan = planned(flushCard, style = GlassStyle.DARK)
        val cardReach = vec(edgePlan, 0, GlassPlan.V_SHEEN)[2]
        val cardClamp = vec(edgePlan, 0, GlassPlan.V_BLUR_CLAMP)
        assertTrue(
            edgePlan.capture[0] >= 0 &&
                edgePlan.capture[1] >= 0 &&
                edgePlan.capture[2] <= w &&
                edgePlan.capture[3] <= h,
        )
        assertTrue(cardClamp[1] <= flushCard.top - cardReach)
    }

    @Test
    fun uniformBackdropCancelsMirrorRimExactly() {
        val bevel = GlassMaterial.DARK_BAR.bevel * dp
        val hair = GlassMaterial.DARK_BAR.hairline * dp
        val depths = floatArrayOf(0f, 1.8f * dp, 5f * dp, 11f * dp, 11.9f * dp)
        for (hex in intArrayOf(0x000000, 0x202020, 0x808080, 0xFFFFFF, 0xFF0000, 0xFFE9A6, 0x3C8DD8)) {
            val uniform = linear(hex)
            val base = FloatArray(3).also { GlassOptics.interiorSrgb(uniform, GlassMaterial.DARK_BAR, it) }
            for (u in depths) {
                val out = mirrorRimCpu(base, uniform, uniform, u, bevel, hair, avail = 90f)
                for (c in 0..2) assertEquals("hex=#%06X u=$u ch=$c".format(hex, u), base[c], out[c], 0f)
            }
        }
    }

    @Test
    fun contrastingEnvironmentReflectsOnRimAndPreservesDarkMixLegibility() {
        val bevel = GlassMaterial.DARK_BAR.bevel * dp
        val hair = GlassMaterial.DARK_BAR.hairline * dp
        val underDark = linear(0x303830)
        val seenRed = linear(0xF24830)
        val baseDark = FloatArray(3).also { GlassOptics.interiorSrgb(underDark, GlassMaterial.DARK_BAR, it) }

        val lifted = mirrorRimCpu(baseDark, seenRed, underDark, 1.8f * dp, bevel, hair, avail = 90f)
        assertTrue(lifted[0] > baseDark[0] + 0.15f)
        for (c in 0..2) assertTrue(lifted[c] in 0f..1f)

        val underBright = linear(0xEAEAEA)
        val seenDark = linear(0x181818)
        val baseBright = FloatArray(3).also { GlassOptics.interiorSrgb(underBright, GlassMaterial.DARK_BAR, it) }
        val dimmed = mirrorRimCpu(baseBright, seenDark, underBright, 1.8f * dp, bevel, hair, avail = 90f)
        assertTrue(dimmed[0] < baseBright[0] - 0.05f)

        // Flush viewport edge (avail <= 0) never self-reflects interior pixels.
        val clipped = mirrorRimCpu(baseDark, seenRed, underDark, 1.8f * dp, bevel, hair, avail = 0f)
        for (c in 0..2) assertEquals(baseDark[c], clipped[c], 0f)

        // Bevel content safe zone (11 dp) and interior (>= 12 dp) preserve Dark Mix readability.
        val white = floatArrayOf(1f, 1f, 1f)
        val atSafeZone = mirrorRimCpu(baseDark, white, underDark, 11f * dp, bevel, hair, avail = 90f)
        for (c in 0..2) assertTrue(abs(atSafeZone[c] - baseDark[c]) < 0.005f)
        assertTrue(GlassOptics.contrast(white, 0.78f, atSafeZone) >= 4.75f)

        val interior = mirrorRimCpu(baseDark, white, underDark, 12f * dp, bevel, hair, avail = 90f)
        for (c in 0..2) assertEquals(baseDark[c], interior[c], 0f)
    }

    @Test
    fun shadersEnforceMirrorRimPlacementGammaAndMobileBudgetInvariants() {
        // With uView 20 vectors, of the 224 every ES 3.0 device gives a fragment shader.
        assertEquals(19, GlassPlan.COMPOSITE)
        assertEquals(19, GlassShaders.COMPOSITE_VECTORS.size)
        assertEquals(listOf("uView", "uSharp", "uBlurred"), GlassShaders.COMPOSITE_OTHERS)

        val comp = GlassShaders.COMPOSITE_FRAGMENT
        assertTrue(comp.contains("vec3 mirrorRim("))
        assertFalse(comp.contains("textureLod"))
        assertTrue(comp.contains("pow(max(c, vec3(0.0031308))"))
        assertTrue(comp.contains("seen = toSrgb(seen);"))
        assertTrue(comp.contains("under = toSrgb(under);"))
        assertTrue(comp.contains("if (strength <= 1e-4) return col;"))
        assertTrue(comp.contains("vec2 availMin = max(clampBox.xy, vec2(0.0));"))
        assertTrue(comp.contains("vec2 availMax = min(clampBox.zw, uView.zw);"))
        assertTrue(comp.contains("if (availMin.x > availMax.x || availMin.y > availMax.y) return col;"))
        assertTrue(comp.contains("float avail = dot(clamp(rim + n * reach, availMin, availMax) - rim, n);"))
        assertTrue(
            comp.indexOf("if (availMin.x > availMax.x || availMin.y > availMax.y) return col;") in
                0 until comp.indexOf("float avail = dot(clamp(rim + n * reach, availMin, availMax) - rim, n);"),
        )
        assertTrue(comp.contains("if (avail <= 0.0) return col;"))
        val zoneIdx = comp.indexOf("if (e > 0.0) {")
        val mirrorCallIdx = comp.indexOf("acc = mirrorRim(acc, s, n, u, uGlow.y,")
        val clampIdx = comp.indexOf("acc = clamp(acc + dither, 0.0, 1.0);")
        assertTrue(zoneIdx in 0 until mirrorCallIdx && mirrorCallIdx < clampIdx)

        val blur = GlassShaders.BLUR_FRAGMENT
        assertTrue(blur.indexOf("if (uDecode > 0.5)") in 0 until blur.indexOf("for (int k = 0; k < uTaps; ++k)"))
        assertTrue(blur.contains("min(uv + d, uClamp.zw)"))
        assertTrue(blur.contains("max(uv - d, uClamp.xy)"))
    }

    @Test
    fun oddAndTinyViewportsIntersectMirrorBoundsWithoutOverhangOrInvertedClamp() {
        val oddW = 1081
        val oddH = 2401
        val bevel = GlassMaterial.DARK_SHEET.bevel * dp
        val hair = GlassMaterial.DARK_SHEET.hairline * dp
        val underDark = linear(0x303830)
        val seenRed = linear(0xF24830)
        val baseDark = FloatArray(3).also { GlassOptics.interiorSrgb(underDark, GlassMaterial.DARK_SHEET, it) }

        // On 1081x2401 with step=8, raw V_BLUR_CLAMP overhangs right (+3px) and top (-3px).
        // Intersecting mirrorRim available bounds with [0, uView.zw] prevents bogus reflection on flush edges.
        for (style in listOf(GlassStyle.DARK, GlassStyle.LIVE)) {
            val fullCard = GlassRegion(0f, 0f, oddW.toFloat(), oddH.toFloat(), 22 * dp, dp, GlassKind.CARD)
            val p = planned(fullCard, style = style, vpW = oddW, vpH = oddH)
            assertEquals(8, p.laneStep[1])
            val blurClamp = vec(p, 0, GlassPlan.V_BLUR_CLAMP)
            val reach = vec(p, 0, GlassPlan.V_SHEEN)[2]
            assertTrue("Expected raw blur clamp overhang on odd width", blurClamp[2] > oddW.toFloat())
            assertTrue("Expected raw blur clamp overhang on odd height", blurClamp[1] < 0f)

            val flushCases =
                listOf(
                    floatArrayOf(oddW.toFloat(), 500f, 1f, 0f), // right edge flush
                    floatArrayOf(500f, 0f, 0f, -1f), // top edge flush
                    floatArrayOf(0f, 500f, -1f, 0f), // left edge flush
                    floatArrayOf(500f, oddH.toFloat(), 0f, 1f), // bottom edge flush
                    floatArrayOf(oddW.toFloat(), 0f, 0.70710678f, -0.70710678f), // top-right flush corner
                )
            for (c in flushCases) {
                val avail = mirrorRimAvailCpu(c[0], c[1], c[2], c[3], reach, blurClamp, oddW.toFloat(), oddH.toFloat())
                assertTrue("Flush edge (${c[0]},${c[1]}) n=(${c[2]},${c[3]}) must not overhang: $avail", avail <= 0f)
                val out = mirrorRimCpu(baseDark, seenRed, underDark, 1.8f * dp, bevel, hair, avail = avail)
                for (ch in 0..2) assertEquals(baseDark[ch], out[ch], 0f)
            }
        }

        // Top-right flush pill at LIVE 420dpi (step=4 overhang): flush edges stay 0, open sides reflect normally.
        val liveDp = 2.625f
        val topRightPill =
            GlassRegion(oddW - 44 * liveDp, 0f, 44 * liveDp, 44 * liveDp, 22 * liveDp, liveDp, GlassKind.PILL)
        val pillPlan = planned(topRightPill, style = GlassStyle.LIVE, vpW = oddW, vpH = oddH)
        assertEquals(4, pillPlan.laneStep[0])
        val pillClamp = vec(pillPlan, 0, GlassPlan.V_BLUR_CLAMP)
        val pillReach = vec(pillPlan, 0, GlassPlan.V_SHEEN)[2]
        assertTrue(pillClamp[2] > oddW.toFloat() && pillClamp[1] < 0f)
        assertTrue(
            mirrorRimAvailCpu(oddW.toFloat(), 40f, 1f, 0f, pillReach, pillClamp, oddW.toFloat(), oddH.toFloat()) <= 0f,
        )
        assertTrue(
            mirrorRimAvailCpu(oddW - 40f, 0f, 0f, -1f, pillReach, pillClamp, oddW.toFloat(), oddH.toFloat()) <= 0f,
        )
        assertEquals(
            pillReach,
            mirrorRimAvailCpu(topRightPill.left, 40f, -1f, 0f, pillReach, pillClamp, oddW.toFloat(), oddH.toFloat()),
            1e-3f,
        )
        assertEquals(
            pillReach,
            mirrorRimAvailCpu(
                oddW - 40f,
                topRightPill.height,
                0f,
                1f,
                pillReach,
                pillClamp,
                oddW.toFloat(),
                oddH.toFloat(),
            ),
            1e-3f,
        )

        // 1px and tiny viewports (including narrow/short combinations): never invert clamp or produce bogus reflection.
        val clearStyle = GlassStyle(blurScale = 0f, tintScale = 0f)
        for ((vw, vh) in listOf(1 to 1, 2 to 2, 3 to 3, 4 to 4, 1 to oddH, oddW to 1)) {
            for (style in listOf(GlassStyle.LIVE, GlassStyle.DARK, clearStyle)) {
                val region = GlassRegion(0f, 0f, vw.toFloat(), vh.toFloat(), 0f, dp, GlassKind.CARD)
                val p = planned(region, style = style, vpW = vw, vpH = vh)
                assertEquals(1, p.count)
                val sharpClamp = vec(p, 0, GlassPlan.V_SHARP_CLAMP)
                val blurClamp = vec(p, 0, GlassPlan.V_BLUR_CLAMP)
                assertTrue(sharpClamp[2] >= sharpClamp[0] && sharpClamp[3] >= sharpClamp[1])
                assertTrue(blurClamp[2] >= blurClamp[0] && blurClamp[3] >= blurClamp[1])
                val clampBox = if (p.laneFrosted[1]) blurClamp else sharpClamp
                val reach = vec(p, 0, GlassPlan.V_SHEEN)[2]
                for (edge in
                    listOf(
                        floatArrayOf(vw.toFloat(), vh * 0.5f, 1f, 0f),
                        floatArrayOf(0f, vh * 0.5f, -1f, 0f),
                        floatArrayOf(vw * 0.5f, 0f, 0f, -1f),
                        floatArrayOf(vw * 0.5f, vh.toFloat(), 0f, 1f),
                    )) {
                    val avail =
                        mirrorRimAvailCpu(
                            edge[0],
                            edge[1],
                            edge[2],
                            edge[3],
                            reach,
                            clampBox,
                            vw.toFloat(),
                            vh.toFloat(),
                        )
                    assertTrue("Tiny ${vw}x$vh ($style) must stay safe: $avail", avail.isFinite() && avail <= 0f)
                }
            }
        }
    }
}
