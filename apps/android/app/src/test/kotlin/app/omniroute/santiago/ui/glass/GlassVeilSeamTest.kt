package app.omniroute.santiago.ui.glass

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.graphics.HardwareRenderer
import android.graphics.PixelFormat
import android.graphics.RenderNode
import android.media.ImageReader
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.DrawStyle
import androidx.compose.ui.graphics.drawscope.Stroke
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
import org.junit.After
import org.junit.Assert.assertEquals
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

    @After
    fun tearDown() {
        veilEdgeShader = true
    }

    /** Phones from Android 13 on draw the edge with a shader, older ones with strokes. Both have to match the glass. */
    private fun bothEdges(check: (name: String) -> Unit) =
        listOf(true, false).forEach {
            veilEdgeShader = it
            check(if (it) "shader" else "strokes")
        }

    private class Bar(d: Float) {
        val w = (324 * d).roundToInt()
        val h = (60 * d).roundToInt()
        val l = (43 * d).roundToInt()
        val t = 60
        val width = l + w + l
        val height = t + h + 80
    }

    /** [draw] as the phone's window draws it. A canvas on a bitmap would refuse the edge's shader. */
    private fun hardware(width: Int, height: Int, d: Float, draw: DrawScope.() -> Unit): Bitmap {
        val node = RenderNode("veil").apply { setPosition(0, 0, width, height) }
        val canvas = Canvas(node.beginRecording())
        CanvasDrawScope().draw(Density(d), LayoutDirection.Ltr, canvas, Size(width.toFloat(), height.toFloat()), draw)
        node.endRecording()
        return ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 1).use { reader ->
            val renderer = HardwareRenderer()
            renderer.setSurface(reader.surface)
            renderer.setContentRoot(node)
            renderer.createRenderRequest().setWaitForPresent(true).syncAndDraw()
            val plane = reader.acquireNextImage().planes[0]
            val wide = Bitmap.createBitmap(plane.rowStride / plane.pixelStride, height, Bitmap.Config.ARGB_8888)
            wide.copyPixelsFromBuffer(plane.buffer)
            renderer.destroy()
            Bitmap.createBitmap(wide, 0, 0, width, height)
        }
    }

    private fun render(d: Float, light: Boolean, depth: Float, back: Color, dense: Boolean): Bitmap {
        val bar = Bar(d)
        val style = GlassStyle.adjusted(light, depth = depth)
        return hardware(bar.width, bar.height, d) {
            drawRect(back)
            // The painter fills its own size: the scope must be the bar's, as in the app.
            inset(
                bar.l.toFloat(),
                bar.t.toFloat(),
                (bar.width - bar.l - bar.w).toFloat(),
                (bar.height - bar.t - bar.h).toFloat(),
            ) {
                paint(this, bar.w, bar.h, d, style, dense)
            }
        }
    }

    private fun paint(scope: DrawScope, w: Int, h: Int, d: Float, style: GlassStyle, dense: Boolean) {
        GlassVeilPainter(
                size = Size(w.toFloat(), h.toFloat()),
                density = d,
                radius = 30.dp,
                spec = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = false, style),
                dense = LiquidGlassTokens.specFor(GlassKind.BAR, opaqueBackdrop = true, style),
            )
            .draw(scope, level = 1f, thickness = if (dense) 1f else 0f, shadow = true, press = 0f)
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
        val c =
            if (share >= stop) {
                androidx.compose.ui.graphics.lerp(
                    dense.bodyAt(stop, 1f),
                    dense.bodyAt(1f, 1f),
                    (share - stop) / (1f - stop),
                )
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
            out +=
                Edge("d=$d light=$light depth=$depth s=$s ${if (top) "top" else "bottom"} over $back", rows, expected)
        }
        return out
    }

    private fun FloatArray.show() = joinToString(" ") { "%.0f".format(it) }

    /**
     * Where a bright line lies across [rows] (px from the outline, to the middle of its row): the centre of its light.
     */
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
    fun theVeilsRimLiesOnTheOutlineWithTheGlasssFalloff() = bothEdges { drawn ->
        val at = listOf(0.2f, 0.35f, 0.5f, 0.65f, 0.8f)
        for (d in DENSITIES) for (light in listOf(false, true)) for (depth in listOf(0f, 0.5f, 1f)) {
            for (back in listOf(DARK_MAP, LIGHT_MAP)) for (edge in edges(d, light, depth, back, at)) {
                val tag = "$drawn, ${edge.name}: veil ${edge.rows.show()} | glass ${edge.expected.show()}"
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
    fun theVeilDrawsNoDarkLineTheGlassDoesNotHave() = bothEdges { drawn ->
        for (d in DENSITIES) for (light in listOf(false, true)) {
            for (edge in edges(d, light, 0.5f, DARK_MAP, listOf(0.1f, 0.3f, 0.5f, 0.7f, 0.9f))) {
                val tag = "$drawn, ${edge.name}: veil ${edge.rows.show()} | glass ${edge.expected.show()}"
                // The outermost row is never darker than the glass's, nor than the row the glass lights inside it.
                assertTrue(tag, edge.rows[0] >= edge.expected[0] - TOLERANCE)
                assertTrue(tag, edge.rows[0] >= edge.rows[1] - 3f || edge.expected[0] < edge.expected[1])
            }
        }
    }

    /**
     * Corner pieces and straight pieces meet on a whole pixel. Where they met on a fraction of one (a 30 dp radius at
     * density 2.625 is 78.75 px), both covered that column in part and it stood out as a line across the edge.
     */
    @Test
    fun theCornersMeetTheStraightEdgesWithoutALine() = bothEdges { drawn ->
        data class Case(val kind: GlassKind, val w: Float, val h: Float, val radius: Float, val density: Float)
        var worst = 0
        var where = ""
        for (c in
            listOf(
                Case(GlassKind.BAR, 324f, 60f, 30f, 2.625f),
                Case(GlassKind.CARD, 400f, 220f, 28f, 2.625f),
                Case(GlassKind.BAR, 324f, 60f, 28.5f, 3.5f),
                Case(GlassKind.CARD, 400f, 220f, 28.1f, 3.5f),
            )) for (light in listOf(false, true)) for (dense in listOf(true, false)) {
            val w = (c.w * c.density).roundToInt()
            val h = (c.h * c.density).roundToInt()
            val style = GlassStyle.adjusted(light)
            val pixels =
                hardware(w, h, c.density) {
                    drawRect(if (light) LIGHT_MAP else DARK_MAP)
                    GlassVeilPainter(
                            size = size,
                            density = c.density,
                            radius = c.radius.dp,
                            spec = LiquidGlassTokens.specFor(c.kind, opaqueBackdrop = false, style),
                            dense = LiquidGlassTokens.specFor(c.kind, opaqueBackdrop = true, style),
                        )
                        .draw(this, level = 1f, thickness = if (dense) 1f else 0f, shadow = false, press = 0f)
                }
            val corner = c.radius * c.density

            /** Pixels from the joint on, along an edge [span] long, against what the ones 4 and 8 further predict. */
            fun check(edge: String, span: Int, pixel: (along: Int, deep: Int) -> Int) {
                // Skia's dither repeats every 4 pixels, so in steps of 4 it is no difference.
                if (span < 2 * corner + 24) return
                for (deep in 0 until (6 * c.density).toInt()) for (fromEnd in listOf(false, true)) for (i in 0..3) {
                    fun at(step: Int): Int {
                        val along = corner.toInt() + i + step
                        return pixel(if (fromEnd) span - 1 - along else along, deep)
                    }
                    for (shift in listOf(0, 8, 16)) {
                        fun level(step: Int) = at(step) shr shift and 0xFF
                        val off = abs(level(0) - 2 * level(4) + level(8))
                        if (off > worst) {
                            worst = off
                            where = "$c light=$light dense=$dense $edge, $i px past the corner, $deep px deep"
                        }
                    }
                }
            }
            check("top", w) { along, deep -> pixels.getPixel(along, deep) }
            check("bottom", w) { along, deep -> pixels.getPixel(along, h - 1 - deep) }
            check("left", h) { along, deep -> pixels.getPixel(deep, along) }
            check("right", h) { along, deep -> pixels.getPixel(w - 1 - deep, along) }
        }
        println("SEAM $drawn worst=$worst at $where")
        assertTrue("$drawn, $worst levels: $where", worst <= LINE_LIMIT)
    }

    /**
     * The pieces split on whole pixels. The old split on the corner radius itself left 0.75 px of a column to both
     * pieces at 30 dp and density 2.625 (and 0.5 or 0.25 at other radii); the drawn crops above cannot show that, since
     * Robolectric clips without anti-aliasing (both splits measure 6 there), while the phone's clips blend it into a
     * line.
     */
    @Test
    fun thePiecesSplitOnWholePixels() {
        for (d in listOf(2.625f, 3f, 3.5f)) for (radius in listOf(20f, 22f, 23f, 28f, 28.1f, 28.5f, 30f)) {
            for ((w, h) in listOf(324f to 60f, 400f to 220f, 44f to 44f)) {
                val width = (w * d).roundToInt().toFloat()
                val height = (h * d).roundToInt().toFloat()
                val corner = min(radius * d, min(width, height) * 0.5f)
                val cuts = veilJointCuts(width, height, corner)
                for (cut in cuts) assertTrue("d=$d r=$radius $w x $h: ${cuts.toList()}", cut == kotlin.math.floor(cut))
                assertTrue(cuts[0] >= corner && cuts[1] <= width - corner || cuts[0] == cuts[1])
                assertTrue(cuts[2] >= corner && cuts[3] <= height - corner || cuts[2] == cuts[3])
            }
        }
    }

    /**
     * The strokes need a gradient each, more than the platform keeps for two surfaces: it then builds them every frame.
     */
    @Test
    fun theShaderDrawsTheEdgeInOneStroke() {
        var strokes = 0
        hardware(972, 180, 3f) {
            val counting =
                object : DrawScope by this {
                    override fun drawRoundRect(
                        brush: Brush,
                        topLeft: Offset,
                        size: Size,
                        cornerRadius: CornerRadius,
                        alpha: Float,
                        style: DrawStyle,
                        colorFilter: ColorFilter?,
                        blendMode: BlendMode,
                    ) {
                        if (style is Stroke) strokes++
                    }
                }
            paint(counting, 972, 180, 3f, GlassStyle.adjusted(false), dense = true)
        }
        assertEquals(1, strokes)
    }

    /** Whoever draws the interface into a bitmap gets the strokes: Android throws at a shader there. */
    @Test
    fun onABitmapTheStrokesTakeOver() {
        val image = ImageBitmap(972, 180)
        CanvasDrawScope().draw(Density(3f), LayoutDirection.Ltr, Canvas(image), Size(972f, 180f)) {
            paint(this, 972, 180, 3f, GlassStyle.adjusted(false), dense = true)
        }
        assertTrue(AndroidColor.alpha(image.asAndroidBitmap().getPixel(486, 1)) > 0)
    }

    /** The light zone restated above is the shader's; a change there must be made here too. */
    @Test
    fun theRestatedEdgeIsTheShaders() {
        for (line in
            listOf(
                "float lit = smoothstep(0.25, 1.35, sweep) * max(ndl, 0.0);",
                "float back = smoothstep(0.25, 1.35, -sweep) * max(-ndl, 0.0);",
                "float shade = uGlow.z * e2 * (0.45 + 0.55 * clamp(-ndl, 0.0, 1.0));",
                "float contour = uRim2.z * (1.0 - smoothstep(0.0, 2.5 * hair, u)) * (1.0 - 0.7 * lit);",
                "acc *= 1.0 - (shade + contour) * vec3(1.0, 0.94, 0.84);",
                // (only one of the two is above 0: the light and its caustic lie on opposite sides)
                "if (lit > 0.0) gl = uRim.x * pow(lit, uRim2.x);",
                "else if (back > 0.0) gl = uRim.y * pow(back, uRim2.x);",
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
                file.outputStream().use {
                    render(d, light, depth, back, dense).compress(Bitmap.CompressFormat.PNG, 100, it)
                }
            }
        }
    }

    private companion object {
        val DENSITIES = listOf(2.625f, 3.0f, 3.5f)
        val DARK_MAP = Color(0xFF242830)
        val LIGHT_MAP = Color(0xFFE4E1DA)
        const val TOLERANCE = 8f
        /**
         * The map's own glass gives 2 at the joint, cb7aba0c4 3 to 5, these pieces 6: the rim's falloff, not a line.
         */
        const val LINE_LIMIT = 8
    }
}
