package app.omniroute.santiago.ui.glass

import android.graphics.ComposeShader
import android.graphics.LinearGradient
import android.graphics.PorterDuff
import android.graphics.Shader as PlatformShader
import android.graphics.Shader.TileMode
import android.graphics.SweepGradient
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import app.omniroute.santiago.rendering.glass.GlassMaterial
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** A whole veil clears from glass that has just reached the screen in this long. */
internal const val VEIL_CLEAR_MS = 160
/** A whole veil rises in this long: the map keeps its glass 90 ms and two UI frames after it asked for the veil. */
internal const val VEIL_RISE_MS = 90

/**
 * A fraction (0..1) that eases to a goal and then stops; no frame is asked for at rest. A new goal starts from the
 * value on screen and takes its share of the full time, so a reversal never jumps and never drags. Main thread only;
 * read [value] in the draw phase.
 */
internal class GlassFade(initial: Float) {
    var value by mutableFloatStateOf(initial)
        private set
    private var goal = initial
    private var job: Job? = null

    val running: Boolean get() = job?.isActive == true

    fun snap(to: Float) {
        job?.cancel()
        job = null
        goal = to
        value = to
    }

    fun ease(to: Float, fullMs: Int, scope: CoroutineScope) {
        if (to == goal && (running || value == to)) return
        job?.cancel()
        goal = to
        val from = value
        val nanos = abs(to - from) * fullMs * 1_000_000f
        if (nanos < 1f) {
            snap(to)
            return
        }
        job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val start = withFrameNanos { it }
            var t = 0f
            while (t < 1f) {
                t = withFrameNanos { ((it - start) / nanos).coerceIn(0f, 1f) }
                // Rising: most of the cover comes at once, for the text on it. Clearing: soft at both ends.
                val eased = if (to > from) 1f - (1f - t) * (1f - t) else glassSmoothstep(0f, 1f, t)
                value = if (t >= 1f) to else from + (to - from) * eased
            }
        }
    }
}

/**
 * The matched frosted look of one surface at one size: what a surface shows while the map draws no glass under it,
 * and what fades out over the glass once it does. [spec] is the look over the map, [dense] the one over opaque UI,
 * where sharp text would show through. Both share their light, so they differ only in body and shadow.
 *
 * The edge is the map's own ([GlassVeilEdge]): where a veil meets live glass, or fades over it, the outline runs on.
 * Everything fades by its paint's alpha: no layer, and one body fill, whatever the level.
 */
internal class GlassVeilPainter(
    val size: Size,
    val density: Float,
    radius: Dp,
    private val spec: LiquidGlassSurfaceSpec,
    private val dense: LiquidGlassSurfaceSpec,
) {
    private val px = Density(density)
    private val w = size.width
    private val h = size.height
    private val corner = with(px) { min(radius.toPx(), min(w, h) * 0.5f).coerceAtLeast(0f) }
    private val outline = Path().apply { addRoundRect(RoundRect(0f, 0f, w, h, CornerRadius(corner))) }

    private val body = bodyBrush(spec)
    private val denseBody = bodyBrush(dense)

    private val edge = GlassVeilEdge(w, h, corner, density, spec.glass) { y ->
        dense.bodyAt(y, 1f).compositeOver(if (dense.light) Color.White else Color.Black)
    }

    /** One shadow geometry for both looks, built at the stronger alpha and scaled down by the paint. */
    private val dropAlpha = max(spec.shadowAlpha, dense.shadowAlpha)
    private val contactAlpha = max(spec.contactAlpha, dense.contactAlpha)
    private val drop = shadow(dropAlpha, spec.shadowBlur, spec.shadowOffsetY)
    private val contact = shadow(contactAlpha, spec.contactBlur, spec.contactOffsetY)

    /** Everything this painter may touch, shadows included. */
    val reach: Rect = with(px) {
        val spread = 1.5f * max(spec.shadowBlur.toPx(), spec.contactBlur.toPx()) + 2f
        val down = max(spec.shadowOffsetY.toPx(), spec.contactOffsetY.toPx())
        Rect(-spread, -spread + min(down, 0f), w + spread, h + spread + max(down, 0f))
    }

    private fun shadow(alpha: Float, blur: Dp, offsetY: Dp) = with(px) {
        buildAnalyticalShadow(w, h, corner, alpha, blur.toPx(), offsetY.toPx())
    }

    /** Base, tint and sheen in one vertical gradient, so the body is a single fill. */
    private fun bodyBrush(look: LiquidGlassSurfaceSpec): Brush {
        val sheen = with(px) { look.sheenHeight.toPx() }.coerceIn(1f, max(h, 1f))
        val stops = ArrayList<Pair<Float, Color>>(6)
        for (i in 0..4) stops += (sheen * i / 4f / max(h, 1f)) to look.bodyAt(sheen * i / 4f / max(h, 1f), i / 4f)
        if (stops.last().first < 0.999f) stops += 1f to look.bodyAt(1f, 1f)
        return Brush.verticalGradient(*stops.toTypedArray(), startY = 0f, endY = max(h, 1f))
    }

    /**
     * [level] is how much of the veil stands over what is below (1: all of it), [thickness] how far it is the [dense]
     * look, [shadow] whether the surface needs a shadow of its own (the map's glass brings one).
     */
    fun draw(scope: DrawScope, level: Float, thickness: Float, shadow: Boolean, press: Float) = with(scope) {
        if (w <= 0f || h <= 0f) return@with
        val thick = thickness.coerceIn(0f, 1f)
        if (shadow) {
            clipPath(outline, ClipOp.Difference) {
                drawAnalyticalShadow(drop, mix(spec.shadowAlpha, dense.shadowAlpha, thick) / max(dropAlpha, 1e-4f))
                drawAnalyticalShadow(contact, mix(spec.contactAlpha, dense.contactAlpha, thick) / max(contactAlpha, 1e-4f))
            }
        }
        val a = level.coerceIn(0f, 1f)
        if (a <= VEIL_GONE) return@with
        val round = CornerRadius(corner)
        if (thick < 1f) drawRoundRect(body, cornerRadius = round, alpha = a)
        if (thick > 0f) drawRoundRect(denseBody, cornerRadius = round, alpha = a * thick)
        if (press > 0.001f) {
            drawRoundRect(spec.pressColor, cornerRadius = round, alpha = a * press)
        }
        edge.draw(this, a)
        if (press > 0.001f) edge.drawOutermost(this, Color.White, a * press * 0.14f)
    }
}

/** A veil this thin changes no pixel by a full step. */
internal const val VEIL_GONE = 0.002f

/** The body colour at [y] (0 top, 1 bottom), with the sheen falling off over [throughSheen] (0..1) as the map's does. */
internal fun LiquidGlassSurfaceSpec.bodyAt(y: Float, throughSheen: Float): Color {
    val dim = 1f - throughSheen.coerceIn(0f, 1f)
    val tint = tintColor.copy(alpha = mix(tintTopAlpha, tintBottomAlpha, y.coerceIn(0f, 1f)))
    val base = baseColor.copy(alpha = fallbackAlpha)
    return Color.White.copy(alpha = sheenAlpha * dim * dim).compositeOver(tint.compositeOver(base))
}

/** The 135° five-stop specular rim of the spec at [scale]. */
internal fun specularRimBrush(scale: Float, end: Offset): Brush = Brush.linearGradient(
    *Array(LiquidGlassTokens.RimStops.size) { i ->
        LiquidGlassTokens.RimStops[i] to Color.White.copy(alpha = (LiquidGlassTokens.RimAlphas[i] * scale).coerceIn(0f, 1f))
    },
    start = Offset.Zero,
    end = end,
)

internal fun mix(from: Float, to: Float, t: Float) = from + (to - from) * t

/**
 * The light zone of the map's glass at one pixel, number for number as GlassShaders.COMPOSITE_FRAGMENT draws it
 * (`if (e > 0.0)`): [u] px in from the outline, [sweep] where on the outline (1.41 at the corner nearest the light),
 * [ndl] the normal against the light. The colour there is darkened by [darken] (times [SHADE_TINT]), lit by the caustic
 * [pool] (times its flare), then mixed towards white by [glint]. The map's reflection in the edge is left out: over a
 * flat backdrop it is nothing.
 */
internal class GlassEdgeLight(private val m: GlassMaterial, density: Float) {
    private val rw = m.rimWidth * density
    private val hair = m.hairline * density
    /** How far in the light zone reaches (px). */
    val zone = m.glowWidth * density
    var darken = 0f
        private set
    var glint = 0f
        private set
    var pool = 0f
        private set

    fun at(u: Float, sweep: Float, ndl: Float) {
        val e = 1f - (u / max(zone, 1e-3f)).coerceIn(0f, 1f)
        if (e <= 0f) {
            darken = 0f; glint = 0f; pool = 0f
            return
        }
        val e2 = e * e
        val lit = glassSmoothstep(0.25f, 1.35f, sweep) * max(ndl, 0f)
        val back = glassSmoothstep(0.25f, 1.35f, -sweep) * max(-ndl, 0f)
        val shade = m.innerShadow * e2 * (0.45f + 0.55f * (-ndl).coerceIn(0f, 1f))
        val contour = m.edgeAlpha * (1f - glassSmoothstep(0f, 2.5f * hair, u)) * (1f - 0.7f * lit)
        darken = shade + contour
        val gl = m.rimLit * lit.pow(m.rimFocus) + m.rimBack * back.pow(m.rimFocus)
        val line = 1f - glassSmoothstep(0.35f * rw, rw * (1.1f + 0.9f * max(lit, back)), u)
        glint = (line * (m.rimBase + gl) + 0.30f * gl * e2 * e).coerceIn(0f, 1f)
        val x = (1f - e - 0.40f) / 0.30f
        pool = m.glow * back * exp(-x * x) * min(4f * e, 1f)
    }

    companion object {
        /** The shader darkens light glass towards a cool slate: blue least. */
        val SHADE_TINT = floatArrayOf(1f, 0.94f, 0.84f)
    }
}

/**
 * The edge of the map's glass ([GlassEdgeLight]) in nested strokes from the outline inwards, one per band of depth, so
 * a veil and the live glass beside it draw the same outline: the bright line on the outermost row, the same falloff and
 * contour shade, nothing outside it. Each band ends up at the shader's darkening and glint averaged over its depth,
 * whatever lies underneath, so it holds over the denser body too. Only the caustic and the slate of the shade depend on
 * the colour below, and take the [body]'s at that height (0 top, 1 bottom).
 *
 * Along the outline the light follows the shader's sweep, a linear gradient on the diagonal that is exact on straight
 * edges. In a corner the shader's light follows the normal instead, so there a sweep gradient about the corner's centre
 * takes over (from Android 9: before that hardware rendering cannot nest shaders, and corners keep the diagonal).
 */
private class GlassVeilEdge(
    private val w: Float,
    private val h: Float,
    private val corner: Float,
    density: Float,
    glass: GlassMaterial,
    private val body: (Float) -> Color,
) {
    private val light = GlassEdgeLight(glass, density)
    private val hsx = max(w * 0.5f, 1f)
    private val hsy = max(h * 0.5f, 1f)
    /** The radius the shader turns its normals with: at least the lens's width, at most half the shorter side. */
    private val normalRadius = min(max(corner, min(glass.bevel * density, min(w, h) * 0.45f)), min(hsx, hsy))

    /**
     * Outer edges of the bands in px from the outline, widest first; band b reaches in from widths[b + 1] (0 for the
     * last) to widths[b], and its stroke from the outline to widths[b]. A band that ends inside a row shares that row
     * with the next by coverage, as the shader's falloff runs through it.
     */
    private val widths: FloatArray = run {
        val most = min(w, h) * 0.5f
        val out = ArrayList<Float>()
        for (dp in (if (glass.light) DAY_BANDS else NIGHT_BANDS).reversed()) {
            val px = min(dp * density, most)
            if (px > (out.lastOrNull() ?: 0f) + 0.25f) out += px
        }
        out.reversed().toFloatArray()
    }
    private val bands = widths.size
    private val strokes = Array(bands) { Band(widths[it]) }

    private inner class Band(width: Float) {
        private val middle = width * 0.5f
        private val topLeft = Offset(middle, middle)
        private val box = Size((w - 2f * middle).coerceAtLeast(0f), (h - 2f * middle).coerceAtLeast(0f))
        private val round = CornerRadius((corner - middle).coerceAtLeast(0f))
        private val stroke = Stroke(width)
        var brush: Brush? = null

        fun draw(scope: DrawScope, alpha: Float) {
            scope.drawRoundRect(brush ?: return, topLeft, box, round, alpha, stroke)
        }

        fun draw(scope: DrawScope, color: Color, alpha: Float) =
            scope.drawRoundRect(color, topLeft, box, round, stroke, alpha)
    }

    // One place on the outline: where each band's middle is (sweep, normal, height), its target, its stroke colour.
    private val sweepAt = FloatArray(bands)
    private val normalAt = FloatArray(bands)
    private val heightAt = FloatArray(bands)
    private val scale = FloatArray(bands)
    private val offset = FloatArray(bands * 3)
    private val colors = IntArray(bands)

    init {
        if (w > 0f && h > 0f && bands > 0) build()
    }

    private fun build() {
        val positions = FloatArray(SWEEP_STOPS) { it / (SWEEP_STOPS - 1f) }
        val linear = Array(bands) { IntArray(SWEEP_STOPS) }
        val depths = FloatArray(bands) { 0.5f * (widths[it] + if (it + 1 < bands) widths[it + 1] else 0f) }
        for (i in 0 until SWEEP_STOPS) {
            val sweep = SQRT2 * (1f - 2f * positions[i])
            // A straight edge has its own normal: up or left above the anti-diagonal, down or right below it.
            sweepAt.fill(sweep)
            normalAt.fill(HALF_SQRT2 * (sweep / 0.1f).coerceIn(-1f, 1f))
            for (b in 0 until bands) heightAt[b] = if (sweep >= 0f) depths[b] / h else 1f - depths[b] / h
            compose()
            for (b in 0 until bands) linear[b][i] = colors[b]
        }
        val end = specularDiagonalEnd(w, h)
        val diagonals = Array(bands) { LinearGradient(0f, 0f, end.x, end.y, linear[it], positions, TileMode.CLAMP) }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P || corner < 0.5f) {
            for (b in 0 until bands) strokes[b].brush = ShaderBrush(diagonals[b])
            return
        }
        val quadrants = Array(bands) { arrayOfNulls<PlatformShader>(CORNERS.size) }
        for ((k, start) in CORNERS.withIndex()) {
            val cx = if (start == 270f || start == 0f) w - corner else corner
            val cy = if (start == 0f || start == 90f) h - corner else corner
            val stops = Array(bands) { IntArray(CORNER_STOPS) }
            for (i in 0 until CORNER_STOPS) {
                val angle = Math.toRadians(start + 90.0 * i / (CORNER_STOPS - 1)).toFloat()
                for (b in 0 until bands) {
                    // The middle of band b on this ray, from the surface's centre as the shader counts.
                    val reach = max(corner - depths[b], 0f)
                    val x = cx + cos(angle) * reach - w * 0.5f
                    val y = cy + sin(angle) * reach - h * 0.5f
                    sweepAt[b] = -HALF_SQRT2 * (x / hsx + y / hsy)
                    normalAt[b] = normalDotLight(x, y)
                    heightAt[b] = (y / h + 0.5f).coerceIn(0f, 1f)
                }
                compose()
                for (b in 0 until bands) stops[b][i] = colors[b]
            }
            for (b in 0 until bands) quadrants[b][k] = quadrant(cx, cy, start, stops[b])
        }
        val mask = cornerMask()
        for (b in 0 until bands) {
            val q = quadrants[b]
            val inCorners = ComposeShader(
                ComposeShader(q[0]!!, q[1]!!, PorterDuff.Mode.ADD),
                ComposeShader(q[2]!!, q[3]!!, PorterDuff.Mode.ADD),
                PorterDuff.Mode.ADD,
            )
            val alongEdges = ComposeShader(mask, diagonals[b], PorterDuff.Mode.SRC_OUT)
            strokes[b].brush = ShaderBrush(ComposeShader(alongEdges, inCorners, PorterDuff.Mode.ADD))
        }
    }

    /**
     * The stroke colours at one place on the outline, into [colors]. Widest first, each stroke takes what lies below it
     * (the bands further in) to its own band's target, so every band ends up at its own, and a row a band ends in mixes
     * the two by coverage, as it should.
     */
    private fun compose() {
        for (b in 0 until bands) target(b)
        var s = 1f
        val o = FloatArray(3)
        val c = FloatArray(3)
        for (b in 0 until bands) {
            val under = body(heightAt[b])
            val ratio = if (s > 1e-4f) scale[b] / s else 1f
            var a = 1f - ratio
            var exact = ratio <= 1f
            for (i in 0..2) {
                val rest = offset[b * 3 + i] - o[i] * ratio
                c[i] = if (a > 1e-6f) rest / a else if (abs(rest) < 0.5f / 255f) 0f else -1f
                if (c[i] < -1e-3f || c[i] > 1f + 1e-3f) exact = false
            }
            if (!exact) {
                // No one paint takes every colour there (the caustic lights a band further in more than this one):
                // take the body's.
                a = 0f
                for (i in 0..2) {
                    val x = under.channel(i) * s + o[i]
                    val t = under.channel(i) * scale[b] + offset[b * 3 + i]
                    a = max(a, if (t > x) (t - x) / max(1f - x, 1e-4f) else (x - t) / max(x, 1e-4f))
                }
                for (i in 0..2) {
                    val x = under.channel(i) * s + o[i]
                    c[i] = if (a > 1e-6f) (under.channel(i) * scale[b] + offset[b * 3 + i] - x * (1f - a)) / a else 0f
                }
            }
            a = a.coerceIn(0f, 1f)
            colors[b] = if (a < 0.5f / 255f) 0 else Color(c[0].coerceIn(0f, 1f), c[1].coerceIn(0f, 1f), c[2].coerceIn(0f, 1f), a).toArgb()
            s *= 1f - a
            for (i in 0..2) o[i] = o[i] * (1f - a) + c[i].coerceIn(0f, 1f) * a
        }
    }

    private fun Color.channel(i: Int) = when (i) {
        0 -> red
        1 -> green
        else -> blue
    }

    /**
     * Band b's target as x -> x * scale + offset, averaged over its depth: darken, caustic and glint, as the shader does
     * them. The caustic adds light in proportion to what is there and the slate shades channels apart; both are set for
     * the body at that height, the rest holds for any colour underneath.
     */
    private fun target(b: Int) {
        val outer = widths[b]
        val inner = if (b + 1 < bands) widths[b + 1] else 0f
        val under = body(heightAt[b])
        val luma = 0.2126f * under.red + 0.7152f * under.green + 0.0722f * under.blue
        val linear = srgbToLinear(luma)
        val flare = 0.55f + 0.9f * (linear / (linear + 0.02f) - 0.4f).coerceIn(0f, 1.5f)
        val samples = max(ceil((outer - inner) * 4f).toInt(), 1)
        var s = 0f
        var r = 0f
        var g = 0f
        var bl = 0f
        for (k in 0 until samples) {
            light.at(inner + (k + 0.5f) * (outer - inner) / samples, sweepAt[b], normalAt[b])
            val d = light.darken
            val shaded = luma * (1f - d)
            val caustic = (light.pool * flare * (0.35f + 0.65f * shaded) / max(1f - shaded, 1e-3f)).coerceIn(0f, 1f)
            val mixed = 1f - (1f - caustic) * (1f - light.glint)
            s += (1f - d) * (1f - mixed)
            val slate = (1f - mixed) * d
            r += mixed + slate * under.red * (1f - GlassEdgeLight.SHADE_TINT[0])
            g += mixed + slate * under.green * (1f - GlassEdgeLight.SHADE_TINT[1])
            bl += mixed + slate * under.blue * (1f - GlassEdgeLight.SHADE_TINT[2])
        }
        val n = samples.toFloat()
        scale[b] = s / n
        offset[b * 3] = r / n
        offset[b * 3 + 1] = g / n
        offset[b * 3 + 2] = bl / n
    }

    /** The shader's normal (GlassShaders boxNormal) against the light, at (x, y) from the surface's centre. */
    private fun normalDotLight(x: Float, y: Float): Float {
        val qx = abs(x) - hsx + normalRadius
        val qy = abs(y) - hsy + normalRadius
        val sx = if (x < 0f) -1f else 1f
        val sy = if (y < 0f) -1f else 1f
        return when {
            qx > 0f && qy > 0f -> -HALF_SQRT2 * (qx * sx + qy * sy) / sqrt(qx * qx + qy * qy)
            qx > qy -> -HALF_SQRT2 * sx
            else -> -HALF_SQRT2 * sy
        }
    }

    /** Opaque in the four corner squares, clear elsewhere. */
    private fun cornerMask(): PlatformShader {
        fun along(length: Float, horizontal: Boolean): PlatformShader {
            val cut = (corner / length).coerceIn(0f, 0.5f)
            val on = android.graphics.Color.BLACK
            return LinearGradient(
                0f, 0f, if (horizontal) length else 0f, if (horizontal) 0f else length,
                intArrayOf(on, on, 0, 0, on, on), floatArrayOf(0f, cut, cut, 1f - cut, 1f - cut, 1f),
                TileMode.CLAMP,
            )
        }
        return ComposeShader(along(w, horizontal = true), along(h, horizontal = false), PorterDuff.Mode.MULTIPLY)
    }

    /** [stops] over the quarter turn from [start] degrees (clockwise from the right) about (cx, cy), clear elsewhere. */
    private fun quadrant(cx: Float, cy: Float, start: Float, stops: IntArray): PlatformShader {
        val from = start / 360f
        val to = (start + 90f) / 360f
        val colors = ArrayList<Int>(stops.size + 4)
        val positions = ArrayList<Float>(stops.size + 4)
        if (from > 0f) {
            colors += 0; positions += 0f
            colors += 0; positions += from
        }
        for (i in stops.indices) {
            colors += stops[i]
            positions += from + (to - from) * i / (stops.size - 1f)
        }
        if (to < 1f) {
            colors += 0; positions += to
            colors += 0; positions += 1f
        }
        return SweepGradient(cx, cy, colors.toIntArray(), positions.toFloatArray())
    }

    fun draw(scope: DrawScope, alpha: Float) {
        for (band in strokes) band.draw(scope, alpha)
    }

    fun drawOutermost(scope: DrawScope, color: Color, alpha: Float) {
        if (bands > 0) strokes[bands - 1].draw(scope, color, alpha)
    }

    private companion object {
        const val SQRT2 = 1.41421356f
        const val HALF_SQRT2 = 0.70710678f
        const val SWEEP_STOPS = 25
        const val CORNER_STOPS = 13
        /** Band edges in dp from the outline, widest first: night glass has its light in the outermost rows, day glass its shade. */
        val NIGHT_BANDS = floatArrayOf(6f, 2.8f, 1.3f, 0.9f, 0.55f)
        val DAY_BANDS = floatArrayOf(6f, 3f, 1.8f, 1.1f, 0.7f)
        /** Where each corner's quarter turn starts, clockwise from the right: top left, top right, bottom right, bottom left. */
        val CORNERS = floatArrayOf(180f, 270f, 0f, 90f)

        fun srgbToLinear(c: Float) = if (c <= 0.04045f) c / 12.92f else ((c + 0.055f) / 1.055f).pow(2.4f)
    }
}
