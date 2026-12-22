package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassShaders
import app.omniroute.santiago.rendering.glass.GlassStyle
import java.io.File
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Where a page covers part of the lower bar, the bar shows its dense veil next to the map's live glass. The two meet in
 * a seam, so the veil's edge must be the glass's edge: the bright line on the outline, no dark line outside it, the
 * same falloff inwards. The glass's edge is restated here from GlassShaders.COMPOSITE_FRAGMENT (pinned below).
 *
 * The bar is MapChromeBar's, 324 x 60 dp with 30 dp corners on whole pixels, at the S25 Ultra's densities. With
 * `-PsantiagoScreens` every crop is also written to `build/reports/screens/seam/` for the offline GL comparison.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GlassVeilSeamTest {

    private class Bar(d: Float) {
        val w = (324 * d).roundToInt()
        val h = (60 * d).roundToInt()
        val l = (43 * d).roundToInt()
        val t = 60
        val width = l + w + l
        val height = t + h + 80
    }

    private fun render(d: Float, light: Boolean, depth: Float, back: Color, dense: Boolean): Bitmap {
        val bar = Bar(d)
        val style = GlassStyle.adjusted(light, depth = depth)
        val image = ImageBitmap(bar.width, bar.height)
        CanvasDrawScope().draw(Density(d), LayoutDirection.Ltr, Canvas(image), Size(bar.width.toFloat(), bar.height.toFloat())) {
            drawRect(back)
            // The painter fills its own size: the scope must be the bar's, as in the app.
            inset(bar.l.toFloat(), bar.t.toFloat(), (bar.width - bar.l - bar.w).toFloat(), (bar.height - bar.t - bar.h).toFloat()) {
                paint(this, bar.w, bar.h, d, style, dense)
            }
        }
        return image.asAndroidBitmap()
    }

    private fun paint(scope: DrawScope, w: Int, h: Int, d: Float, style: GlassStyle, dense: Boolean) {
        GlassVeilPainter(
            size = Size(w.toFloat(), h.toFloat()),
            density = d,
            radius = 30.dp,
            spec = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = false, style),
            dense = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = true, style),
        ).draw(scope, level = 1f, thickness = if (dense) 1f else 0f, shadow = true, press = 0f)
    }

    private fun Bitmap.luma(x: Int, y: Int): Float {
        val p = getPixel(x, y)
        return 0.2126f * AndroidColor.red(p) + 0.7152f * AndroidColor.green(p) + 0.0722f * AndroidColor.blue(p)
    }

    /** The glass's light zone at depth [u] (px), outline position [sweep] and normal [ndl]: darken, then glint. */
    private fun glassEdge(m: GlassMaterial, d: Float, u: Float, sweep: Float, ndl: Float): Pair<Float, Float> {
        fun smooth(a: Float, b: Float, x: Float): Float {
            val t = ((x - a) / (b - a)).coerceIn(0f, 1f)
            return t * t * (3f - 2f * t)
        }
        val e = 1f - (u / (m.glowWidth * d)).coerceIn(0f, 1f)
        if (e <= 0f) return 0f to 0f
        val e2 = e * e
        val lit = smooth(0.25f, 1.35f, sweep) * max(ndl, 0f)
        val back = smooth(0.25f, 1.35f, -sweep) * max(-ndl, 0f)
        val shade = m.innerShadow * e2 * (0.45f + 0.55f * (-ndl).coerceIn(0f, 1f))
        val contour = m.edgeAlpha * (1f - smooth(0f, 2.5f * m.hairline * d, u)) * (1f - 0.7f * lit)
        val gl = m.rimLit * lit.pow(m.rimFocus) + m.rimBack * back.pow(m.rimFocus)
        val rw = m.rimWidth * d
        val line = 1f - smooth(0.35f * rw, rw * (1.1f + 0.9f * max(lit, back)), u)
        return (shade + contour) to (line * (m.rimBase + gl) + 0.30f * gl * e2 * e).coerceIn(0f, 1f)
    }

    /** The dense body at [y] px of a bar [h] px tall, over [back]: what the edge lies on. */
    private fun body(dense: LiquidGlassSurfaceSpec, d: Float, y: Float, h: Float, back: Color): Color {
        val sheen = (dense.sheenHeight.value * d).coerceIn(1f, h)
        val share = y / h
        val stop = sheen / h
        val c = if (share >= stop) {
            androidx.compose.ui.graphics.lerp(dense.bodyAt(stop, 1f), dense.bodyAt(1f, 1f), (share - stop) / (1f - stop))
        } else {
            dense.bodyAt(share, share / stop)
        }
        return c.compositeOver(back)
    }

    private class Edge(val name: String, val rows: FloatArray, val expected: FloatArray)

    /** Rows 0..[n] in from the straight top and bottom edges at shares [at] of the width, rendered and expected. */
    private fun edges(d: Float, light: Boolean, depth: Float, back: Color, at: List<Float>, n: Int = 8): List<Edge> {
        val bar = Bar(d)
        val shot = render(d, light, depth, back, dense = true)
        val style = GlassStyle.adjusted(light, depth = depth)
        val m = GlassMaterial.of(GlassKind.BAR, style)
        val dense = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = true, style)
        val out = ArrayList<Edge>()
        for (s in at) for (top in listOf(true, false)) {
            val x = (bar.l + bar.w * s).toInt()
            val rows = FloatArray(n)
            val expected = FloatArray(n)
            for (r in 0 until n) {
                val y = if (top) bar.t + r else bar.t + bar.h - 1 - r
                rows[r] = shot.luma(x, y)
                val px = x + 0.5f - bar.l - bar.w / 2f
                val py = y + 0.5f - bar.t - bar.h / 2f
                val sweep = -0.70710678f * (px / (bar.w / 2f) + py / (bar.h / 2f))
                val (darken, glint) = glassEdge(m, d, r + 0.5f, sweep, if (top) 0.70710678f else -0.70710678f)
                val b = body(dense, d, (y - bar.t + 0.5f), bar.h.toFloat(), back)
                val tint = floatArrayOf(1f, 0.94f, 0.84f)
                val ch = floatArrayOf(b.red, b.green, b.blue)
                for (i in 0..2) ch[i] = ch[i] * (1f - darken * tint[i]) * (1f - glint) + glint
                expected[r] = 255f * (0.2126f * ch[0] + 0.7152f * ch[1] + 0.0722f * ch[2])
            }
            out += Edge("d=$d light=$light depth=$depth s=$s ${if (top) "top" else "bottom"} over $back", rows, expected)
        }
        return out
    }

    private fun FloatArray.show() = joinToString(" ") { "%.0f".format(it) }

    /** Where a bright line lies across [rows] (px from the outline, to the middle of its row): the centre of its light. */
    private fun centre(rows: FloatArray): Float {
        var sum = 0f
        var weight = 0f
        for (r in rows.indices) {
            val light = max(rows[r] - rows.last(), 0f)
            sum += light * (r + 0.5f)
            weight += light
        }
        return sum / max(weight, 1e-3f)
    }

    @Test
    fun theVeilsRimLiesOnTheOutlineWithTheGlasssFalloff() {
        val at = listOf(0.2f, 0.35f, 0.5f, 0.65f, 0.8f)
        for (d in DENSITIES) for (light in listOf(false, true)) for (depth in listOf(0f, 0.5f, 1f)) {
            for (back in listOf(DARK_MAP, LIGHT_MAP)) for (edge in edges(d, light, depth, back, at)) {
                val tag = "${edge.name}: veil ${edge.rows.show()} | glass ${edge.expected.show()}"
                // Where the glass has a bright line, the veil's lies at the same depth: its centre within half a pixel.
                val e = edge.expected
                if (e[0] - e.last() > 20f) {
                    val glass = centre(e)
                    val veil = centre(edge.rows)
                    assertTrue("line centre $veil px, the glass's $glass px. $tag", abs(veil - glass) <= 0.5f)
                }
                // No dark line outside the rim, and the same light and falloff over the line's own rows.
                for (r in 0..2) assertTrue("row $r. $tag", abs(edge.rows[r] - e[r]) <= TOLERANCE)
            }
        }
    }

    @Test
    fun theVeilDrawsNoDarkLineTheGlassDoesNotHave() {
        for (d in DENSITIES) for (light in listOf(false, true)) {
            for (edge in edges(d, light, 0.5f, DARK_MAP, listOf(0.1f, 0.3f, 0.5f, 0.7f, 0.9f))) {
                val tag = "${edge.name}: veil ${edge.rows.show()} | glass ${edge.expected.show()}"
                // The outermost row is never darker than the glass's, nor than the row the glass lights inside it.
                assertTrue(tag, edge.rows[0] >= edge.expected[0] - TOLERANCE)
                assertTrue(tag, edge.rows[0] >= edge.rows[1] - 3f || edge.expected[0] < edge.expected[1])
            }
        }
    }

    /** The light zone restated above is the shader's; a change there must be made here too. */
    @Test
    fun noHairlineAtCornerToStraightJointForFractionalRadii() {
        data class SurfaceCase(val label: String, val kind: GlassKind, val wDp: Float, val hDp: Float, val rDp: Float, val d: Float)
        val cases = listOf(
            // Exact emulator bar (30 dp * 2.625 = 78.75 px) and half-integer card (28 dp * 2.625 = 73.5 px).
            SurfaceCase("bar-2.625", GlassKind.BAR, 324f, 60f, 30f, 2.625f),
            SurfaceCase("card-2.625", GlassKind.CARD, 400f, 220f, 28f, 2.625f),
            // Fractional radii at 3.5 density: 29 dp * 3.5 = 101.5 px and 28.5 dp * 3.5 = 99.75 px.
            SurfaceCase("bar-3.5-half", GlassKind.BAR, 324f, 60f, 29f, 3.5f),
            SurfaceCase("bar-3.5-quarter", GlassKind.BAR, 324f, 60f, 28.5f, 3.5f),
            SurfaceCase("card-3.5-frac", GlassKind.CARD, 400f, 220f, 28.1f, 3.5f),
        )
        for (c in cases) for (light in listOf(false, true)) for (dense in listOf(true, false)) {
            val d = c.d
            val w = (c.wDp * d).roundToInt()
            val h = (c.hDp * d).roundToInt()
            val pad = 40
            val bw = w + pad * 2
            val bh = h + pad * 2
            val style = GlassStyle.adjusted(light)
            val back = if (light) LIGHT_MAP else DARK_MAP
            val image = ImageBitmap(bw, bh)
            CanvasDrawScope().draw(Density(d), LayoutDirection.Ltr, Canvas(image), Size(bw.toFloat(), bh.toFloat())) {
                drawRect(back)
                inset(pad.toFloat(), pad.toFloat(), pad.toFloat(), pad.toFloat()) {
                    GlassVeilPainter(
                        size = Size(w.toFloat(), h.toFloat()),
                        density = d,
                        radius = c.rDp.dp,
                        spec = LiquidGlassTokens.specFor(c.kind, opaqueBackdrop = false, style),
                        dense = LiquidGlassTokens.specFor(c.kind, opaqueBackdrop = true, style),
                    ).draw(this, level = 1f, thickness = if (dense) 1f else 0f, shadow = true, press = 0f)
                }
            }
            val bmp = image.asAndroidBitmap()
            val cornerPx = min(c.rDp * d, min(w, h) * 0.5f)
            val zonePx = kotlin.math.ceil(6f * d).toInt()

            // Estimate Skia's 4-column periodic Bayer dither offset from 8 flat straight-edge pixels away from the
            // joint, so immediate 1-px neighbours (x-1, x, x+1) can be compared cleanly at every depth without
            // dither noise or wide-stencil curvature while any 1-px hairline at the joint stands out at full strength.
            fun ditherOffsets(sample: (Int) -> Int, base: Int): FloatArray {
                val p = FloatArray(8) { sample(base + it).toFloat() }
                val slope = ((p[4] + p[5] + p[6] + p[7]) - (p[0] + p[1] + p[2] + p[3])) / 16f
                val phase = FloatArray(4)
                var mean = 0f
                for (k in 0 until 4) {
                    val v = 0.5f * ((p[k] - slope * k) + (p[k + 4] - slope * (k + 4)))
                    phase[(base + k) and 3] = v
                    mean += v
                }
                mean *= 0.25f
                for (k in 0 until 4) phase[k] -= mean
                return phase
            }

            fun chSpike(va: Float, vm: Float, vb: Float): Float = when {
                vm > va && vm > vb -> min(vm - va, vm - vb)
                vm < va && vm < vb -> min(va - vm, vb - vm)
                else -> 0f
            }

            fun checkEdge(
                edgeName: String,
                span: Int,
                sample: (pos: Int, r: Int) -> Int,
            ) {
                val cutA = kotlin.math.ceil(cornerPx).toInt()
                val cutB = kotlin.math.floor(span - cornerPx).toInt()
                val rangeA = kotlin.math.floor(cornerPx).toInt()..(cutA + 2)
                val rangeB = (cutB - 2)..kotlin.math.ceil(span - cornerPx).toInt()
                val refA = cutA + 4
                val refB = cutB - 12
                if (refA + 8 >= span || refB <= 0) return
                for (r in 0 until zonePx) {
                    for ((positions, ref) in listOf(rangeA to refA, rangeB to refB)) {
                        val dR = ditherOffsets({ AndroidColor.red(sample(it, r)) }, ref)
                        val dG = ditherOffsets({ AndroidColor.green(sample(it, r)) }, ref)
                        val dB = ditherOffsets({ AndroidColor.blue(sample(it, r)) }, ref)
                        for (pos in positions) {
                            if (pos <= 1 || pos >= span - 2) continue
                            val a = sample(pos - 1, r)
                            val m = sample(pos, r)
                            val b = sample(pos + 1, r)
                            val ma = (pos - 1) and 3
                            val mm = pos and 3
                            val mb = (pos + 1) and 3
                            val s = maxOf(
                                chSpike(AndroidColor.red(a) - dR[ma], AndroidColor.red(m) - dR[mm], AndroidColor.red(b) - dR[mb]),
                                chSpike(AndroidColor.green(a) - dG[ma], AndroidColor.green(m) - dG[mm], AndroidColor.green(b) - dG[mb]),
                                chSpike(AndroidColor.blue(a) - dB[ma], AndroidColor.blue(m) - dB[mm], AndroidColor.blue(b) - dB[mb]),
                            )
                            assertTrue(
                                "${c.label} light=$light dense=$dense $edgeName pos=$pos (corner=$cornerPx) depth=$r spike=$s",
                                s <= 2.0f,
                            )
                        }
                    }
                }
            }

            checkEdge("top", w) { x, r -> bmp.getPixel(pad + x, pad + r) }
            checkEdge("bottom", w) { x, r -> bmp.getPixel(pad + x, pad + h - 1 - r) }
            if (h > 2f * cornerPx + 24f) {
                checkEdge("left", h) { y, r -> bmp.getPixel(pad + r, pad + y) }
                checkEdge("right", h) { y, r -> bmp.getPixel(pad + w - 1 - r, pad + y) }
            }
        }
    }

    @Test
    fun theRestatedEdgeIsTheShaders() {
        for (line in listOf(
            "float lit = smoothstep(0.25, 1.35, sweep) * max(ndl, 0.0);",
            "float back = smoothstep(0.25, 1.35, -sweep) * max(-ndl, 0.0);",
            "float shade = uGlow.z * e2 * (0.45 + 0.55 * clamp(-ndl, 0.0, 1.0));",
            "float contour = uRim2.z * (1.0 - smoothstep(0.0, 2.5 * hair, u)) * (1.0 - 0.7 * lit);",
            "acc *= 1.0 - (shade + contour) * vec3(1.0, 0.94, 0.84);",
            "float gl = uRim.x * pow(lit, uRim2.x) + uRim.y * pow(back, uRim2.x);",
            "float line = 1.0 - smoothstep(0.35 * rw, rw * (1.1 + 0.9 * max(lit, back)), u);",
            "float glint = line * (uRim.z + gl) + 0.30 * gl * e2 * e;",
            "acc = mix(acc, vec3(1.0), clamp(glint, 0.0, 1.0));",
            "float sweep = dot(p / max(hs, vec2(1.0)), LIGHT);",
            "float e = 1.0 - clamp(u / max(uGlow.y, 1e-3), 0.0, 1.0);",
        )) assertTrue(line, GlassShaders.COMPOSITE_FRAGMENT.contains(line))
    }

    /** With `-PsantiagoScreens`: every crop for the offline comparison against the shader on ANGLE. */
    @Test
    fun writesTheCropsForTheOfflineComparison() {
        val dir = System.getProperty("santiago.uiDir")?.let { File(it, "seam") } ?: return
        dir.mkdirs()
        for (d in DENSITIES) for (light in listOf(false, true)) for (depth in listOf(0f, 0.5f, 1f)) {
            for ((name, back) in listOf("dark" to DARK_MAP, "light" to LIGHT_MAP)) for (dense in listOf(true, false)) {
                val tone = if (light) "d" else "n"
                val file = File(dir, "${tone}_${d}_${depth}_${name}_${if (dense) "veil" else "open"}.png")
                file.outputStream().use { render(d, light, depth, back, dense).compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
        }
    }

    private companion object {
        val DENSITIES = listOf(2.625f, 3.0f, 3.5f)
        val DARK_MAP = Color(0xFF242830)
        val LIGHT_MAP = Color(0xFFE4E1DA)
        const val TOLERANCE = 8f
    }
}
