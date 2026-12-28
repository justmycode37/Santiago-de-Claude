package app.omniroute.santiago.ui.glass

import android.graphics.LinearGradient
import android.graphics.RuntimeShader
import android.graphics.Shader.TileMode
import android.graphics.SweepGradient
import android.os.Build
import androidx.annotation.RequiresApi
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import app.omniroute.santiago.rendering.glass.GlassMaterial
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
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

/** Test hook: notified when a [GlassVeilPainter] is constructed. Null in production. */
internal var onVeilPainterCreated: (() -> Unit)? = null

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

    val running: Boolean
        get() = job?.isActive == true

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
        job =
            scope.launch(start = CoroutineStart.UNDISPATCHED) {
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

/** Everything a veil of [size] in [spec] may touch at [density], shadows included. */
internal fun veilReach(size: Size, density: Float, spec: LiquidGlassSurfaceSpec): Rect {
    val spread = 1.5f * max(spec.shadowBlur.value, spec.contactBlur.value) * density + 2f
    val down = max(spec.shadowOffsetY.value, spec.contactOffsetY.value) * density
    return Rect(-spread, -spread + min(down, 0f), size.width + spread, size.height + spread + max(down, 0f))
}

/**
 * The matched frosted look of one surface at one size: what a surface shows while the map draws no glass under it, and
 * what fades out over the glass once it does. [spec] is the look over the map, [dense] the one over opaque UI, where
 * sharp text would show through. Both share their light, so they differ only in body and shadow.
 *
 * The edge is the map's own ([VeilEdge]): where a veil meets live glass, or fades over it, the outline runs on.
 * Everything fades by its paint's alpha: no layer, and one body fill, whatever the level.
 */
internal class GlassVeilPainter(
    val size: Size,
    val density: Float,
    radius: Dp,
    private val spec: LiquidGlassSurfaceSpec,
    private val dense: LiquidGlassSurfaceSpec,
) {
    init {
        onVeilPainterCreated?.invoke()
    }

    private val px = Density(density)
    private val w = size.width
    private val h = size.height
    private val corner = with(px) { min(radius.toPx(), min(w, h) * 0.5f).coerceAtLeast(0f) }
    private val outline = Path().apply { addRoundRect(RoundRect(0f, 0f, w, h, CornerRadius(corner))) }

    private val body = bodyBrush(spec)
    private val denseBody = bodyBrush(dense)

    private val edge: VeilEdge = run {
        val back = if (dense.light) Color.White else Color.Black
        val top = dense.bodyAt(0f, 1f).compositeOver(back)
        val bottom = dense.bodyAt(1f, 1f).compositeOver(back)
        if (veilEdgeShader && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            GlassEdgeShader(w, h, corner, density, spec.glass, top, bottom)
        } else {
            GlassVeilEdge(w, h, corner, density, spec.glass, top, bottom)
        }
    }

    /** One shadow geometry for both looks, built at the stronger alpha and scaled down by the paint. */
    private val dropAlpha = max(spec.shadowAlpha, dense.shadowAlpha)
    private val contactAlpha = max(spec.contactAlpha, dense.contactAlpha)
    private val drop = shadow(dropAlpha, spec.shadowBlur, spec.shadowOffsetY)
    private val contact = shadow(contactAlpha, spec.contactBlur, spec.contactOffsetY)

    /** Everything this painter may touch, shadows included. */
    val reach: Rect = veilReach(size, density, spec)

    private fun shadow(alpha: Float, blur: Dp, offsetY: Dp) =
        with(px) {
            buildAnalyticalShadow(w, h, corner, alpha, blur.toPx(), offsetY.toPx())
        }

    /** Base, tint and sheen in one vertical gradient, so the body is a single fill. */
    private fun bodyBrush(look: LiquidGlassSurfaceSpec): Brush {
        val height = max(h, 1f)
        val sheen = with(px) { look.sheenHeight.toPx() }.coerceIn(1f, height)
        val needsEnd = sheen / height < 0.999f
        val count = if (needsEnd) 6 else 5
        val positions = FloatArray(count)
        val colors = IntArray(count)
        for (i in 0..4) {
            val y = sheen * i / 4f / height
            positions[i] = y
            colors[i] = look.bodyAt(y, i / 4f).toArgb()
        }
        if (needsEnd) {
            positions[5] = 1f
            colors[5] = look.bodyAt(1f, 1f).toArgb()
        }
        return ShaderBrush(LinearGradient(0f, 0f, 0f, height, colors, positions, TileMode.CLAMP))
    }

    /**
     * [level] is how much of the veil stands over what is below (1: all of it), [thickness] how far it is the [dense]
     * look, [shadow] whether the surface needs a shadow of its own (the map's glass brings one).
     */
    fun draw(scope: DrawScope, level: Float, thickness: Float, shadow: Boolean, press: Float) =
        with(scope) {
            if (w <= 0f || h <= 0f) return@with
            val thick = thickness.coerceIn(0f, 1f)
            if (shadow) {
                clipPath(outline, ClipOp.Difference) {
                    drawAnalyticalShadow(drop, mix(spec.shadowAlpha, dense.shadowAlpha, thick) / max(dropAlpha, 1e-4f))
                    drawAnalyticalShadow(
                        contact,
                        mix(spec.contactAlpha, dense.contactAlpha, thick) / max(contactAlpha, 1e-4f),
                    )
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

/**
 * The body colour at [y] (0 top, 1 bottom), with the sheen falling off over [throughSheen] (0..1) as the map's does.
 */
internal fun LiquidGlassSurfaceSpec.bodyAt(y: Float, throughSheen: Float): Color {
    val dim = 1f - throughSheen.coerceIn(0f, 1f)
    val tint = tintColor.copy(alpha = mix(tintTopAlpha, tintBottomAlpha, y.coerceIn(0f, 1f)))
    val base = baseColor.copy(alpha = fallbackAlpha)
    return Color.White.copy(alpha = sheenAlpha * dim * dim).compositeOver(tint.compositeOver(base))
}

/** The 135° five-stop specular rim of the spec at [scale]. */
internal fun specularRimBrush(scale: Float, end: Offset): Brush =
    Brush.linearGradient(
        *Array(LiquidGlassTokens.RimStops.size) { i ->
            LiquidGlassTokens.RimStops[i] to
                Color.White.copy(alpha = (LiquidGlassTokens.RimAlphas[i] * scale).coerceIn(0f, 1f))
        },
        start = Offset.Zero,
        end = end,
    )

internal fun mix(from: Float, to: Float, t: Float) = from + (to - from) * t

/**
 * The light zone of the map's glass at one pixel, number for number as GlassShaders.COMPOSITE_FRAGMENT draws it (`if
 * (e > 0.0)`): [u] px in from the outline, [sweep] where on the outline (1.41 at the corner nearest the light), [ndl]
 * the normal against the light. The colour there is darkened by [darken] (times [SHADE_TINT]), lit by the caustic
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
            darken = 0f
            glint = 0f
            pool = 0f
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
 * Whether the veil's edge is drawn by [GlassEdgeShader]. The tests turn it off to look at the strokes of older phones.
 */
internal var veilEdgeShader = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU

/** The edge of a veil: the same light as the map's glass has in its edge ([GlassEdgeLight]). */
private interface VeilEdge {
    fun draw(scope: DrawScope, alpha: Float)

    /** One line of [color] along the outline. */
    fun drawOutermost(scope: DrawScope, color: Color, alpha: Float)
}

private fun DrawScope.strokeInside(w: Float, h: Float, corner: Float, brush: Brush, alpha: Float, stroke: Stroke) {
    val middle = stroke.width * 0.5f
    drawRoundRect(
        brush = brush,
        topLeft = Offset(middle, middle),
        size = Size((w - 2f * middle).coerceAtLeast(0f), (h - 2f * middle).coerceAtLeast(0f)),
        cornerRadius = CornerRadius((corner - middle).coerceAtLeast(0f)),
        alpha = alpha,
        style = stroke,
    )
}

/**
 * The edge in one stroke, each pixel worked out as GlassShaders.COMPOSITE_FRAGMENT does. The strokes of [GlassVeilEdge]
 * need 25 gradients for a bar and 35 for a card. The platform keeps only 32 of them, so with two surfaces in sight it
 * built and uploaded every one again in every frame.
 *
 * What the light does to the colour x below is `x * scale + offset`. That is exactly what a premultiplied colour does
 * that carries `offset` with the alpha `1 - scale`. Only the slate of the shade and the caustic depend on x, and take
 * the dense body's colour for it.
 *
 * Compiling the program is slow, so all edges share one and set their own values before they draw. A canvas that draws
 * into a bitmap refuses such programs with an exception: there [strokes] take over.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private class GlassEdgeShader(
    private val w: Float,
    private val h: Float,
    private val corner: Float,
    private val density: Float,
    private val glass: GlassMaterial,
    private val underTop: Color,
    private val underBottom: Color,
) : VeilEdge {
    private val strokes by
        lazy(LazyThreadSafetyMode.NONE) {
            GlassVeilEdge(w, h, corner, density, glass, underTop, underBottom)
        }
    private val zone = min(max(glass.glowWidth * density, 1e-3f), max(min(w, h) * 0.5f, 1e-3f))
    private val stroke = Stroke(zone)
    private val hairline = Stroke(min((if (glass.light) 0.7f else 0.55f) * density, zone))
    private val normalRadius =
        min(max(corner, min(glass.bevel * density, min(w, h) * 0.45f)), max(min(w, h) * 0.5f, 1f))
    private val bottomLuma = 0.2126f * underBottom.red + 0.7152f * underBottom.green + 0.0722f * underBottom.blue
    private val flare =
        (if (bottomLuma <= 0.04045f) bottomLuma / 12.92f else ((bottomLuma + 0.055f) / 1.055f).pow(2.4f)).let {
            0.55f + 0.9f * (it / (it + 0.02f) - 0.4f).coerceIn(0f, 1.5f)
        }

    override fun draw(scope: DrawScope, alpha: Float) {
        if (w <= 0f || h <= 0f) return
        if (!scope.drawContext.canvas.nativeCanvas.isHardwareAccelerated) return strokes.draw(scope, alpha)
        val shader =
            program
                ?: RuntimeShader(SOURCE).also {
                    program = it
                    brush = ShaderBrush(it)
                }
        shader.setFloatUniform("uHalf", max(w * 0.5f, 1f), max(h * 0.5f, 1f))
        shader.setFloatUniform("uRadii", corner, normalRadius)
        shader.setFloatUniform("uRim", glass.rimLit, glass.rimBack, glass.rimBase, glass.rimFocus)
        shader.setFloatUniform(
            "uLine",
            max(glass.rimWidth * density, 1e-3f),
            max(2.5f * glass.hairline * density, 1e-3f),
            max(glass.glowWidth * density, 1e-3f),
            glass.edgeAlpha,
        )
        shader.setFloatUniform("uGlow", glass.innerShadow, glass.glow * flare, bottomLuma)
        val g = 1f - GlassEdgeLight.SHADE_TINT[1]
        val b = 1f - GlassEdgeLight.SHADE_TINT[2]
        shader.setFloatUniform(
            "uSlate",
            underTop.green * g,
            underTop.blue * b,
            underBottom.green * g,
            underBottom.blue * b,
        )
        // (corners tighter than the zone cannot be stroked from the middle of it)
        if (corner >= zone * 0.5f) {
            scope.strokeInside(w, h, corner, brush!!, alpha, stroke)
        } else {
            scope.drawRoundRect(brush!!, size = Size(w, h), cornerRadius = CornerRadius(corner), alpha = alpha)
        }
    }

    override fun drawOutermost(scope: DrawScope, color: Color, alpha: Float) =
        scope.strokeInside(w, h, corner, SolidColor(color), alpha, hairline)

    private companion object {
        /** Main thread only, as all drawing of the interface is. */
        var program: RuntimeShader? = null
        var brush: ShaderBrush? = null

        const val SOURCE =
            """
uniform float2 uHalf;   // half the surface's size (px)
uniform float2 uRadii;  // the outline's corner, the normal's corner
uniform float4 uRim;    // lit, back, base, focus
uniform float4 uLine;   // the line's width, the contour's, the zone's (px), the contour's strength
uniform float3 uGlow;   // inner shade, caustic, the body's brightness
uniform float4 uSlate;  // what the shade leaves of the body's green and blue: at the top, at the bottom

half4 main(float2 at) {
    float2 p = at - uHalf;
    float2 q = abs(p) - uHalf + uRadii.x;
    float u = max(uRadii.x - length(max(q, float2(0.0))) - min(max(q.x, q.y), 0.0), 0.0);
    float e = 1.0 - u / uLine.z;
    if (e <= 0.0) return half4(0.0);
    float2 side = float2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
    float2 m = abs(p) - uHalf + uRadii.y;
    float2 n = m.x > m.y ? float2(side.x, 0.0) : float2(0.0, side.y);
    if (m.x > 0.0 && m.y > 0.0) n = normalize(m) * side;
    float ndl = dot(n, float2(-0.70710678));
    float sweep = dot(p / uHalf, float2(-0.70710678));
    float lit = smoothstep(0.25, 1.35, sweep) * max(ndl, 0.0);
    float back = smoothstep(0.25, 1.35, -sweep) * max(-ndl, 0.0);
    float e2 = e * e;
    float shade = uGlow.x * e2 * (0.45 + 0.55 * clamp(-ndl, 0.0, 1.0))
        + uLine.w * (1.0 - smoothstep(0.0, uLine.y, u)) * (1.0 - 0.7 * lit);
    float gl = 0.0;
    if (lit > 0.0) gl = uRim.x * pow(lit, uRim.w);
    else if (back > 0.0) gl = uRim.y * pow(back, uRim.w);
    float line = 1.0 - smoothstep(0.35 * uLine.x, uLine.x * (1.1 + 0.9 * max(lit, back)), u);
    float glint = clamp(line * (uRim.z + gl) + 0.30 * gl * e2 * e, 0.0, 1.0);
    float x = (1.0 - e - 0.40) / 0.30;
    float body = uGlow.z * (1.0 - shade);
    float caustic = clamp(back * uGlow.y * exp(-x * x) * min(4.0 * e, 1.0) * (0.35 + 0.65 * body)
        / max(1.0 - body, 1e-3), 0.0, 1.0);
    float white = 1.0 - (1.0 - caustic) * (1.0 - glint);
    float slate = (1.0 - white) * clamp(shade, 0.0, 1.0);
    float2 left = mix(uSlate.xy, uSlate.zw, clamp(p.y / uHalf.y * 0.5 + 0.5, 0.0, 1.0)) * slate;
    return half4(half3(float3(white, white + left.x, white + left.y)), half(white + slate));
}
"""
    }
}

/**
 * The edge of the map's glass ([GlassEdgeLight]) in nested strokes from the outline inwards, one per band of depth, so
 * a veil and the live glass beside it draw the same outline: the bright line on the outermost row, the same falloff and
 * contour shade, nothing outside it. Each band ends up at the shader's darkening and glint averaged over its depth,
 * whatever lies underneath, so it holds over the denser body too. Only the caustic and the slate of the shade depend on
 * the colour below, and take the dense body's colour linearly between [underTop] and [underBottom].
 *
 * Along straight edges the light follows the shader's sweep, a linear gradient on the diagonal. In the four corner
 * squares it follows the normal with a cached sweep gradient translated to each corner's centre, avoiding per-resize
 * rebuilds and nested ComposeShaders. Phones from Android 13 on draw all of it in one stroke instead
 * ([GlassEdgeShader]).
 */
private class GlassVeilEdge(
    private val w: Float,
    private val h: Float,
    private val corner: Float,
    density: Float,
    glass: GlassMaterial,
    underTop: Color,
    underBottom: Color,
) : VeilEdge {
    private val table: EdgeTable?
    private val diagonals: Array<ShaderBrush>?
    private val corners: CornerSet?

    init {
        if (w > 0f && h > 0f) {
            val t = EdgeTable.get(glass, density, min(w, h) * 0.5f, underTop, underBottom)
            if (t.bands > 0) {
                table = t
                val end = specularDiagonalEnd(w, h)
                diagonals =
                    Array(t.bands) { b ->
                        ShaderBrush(
                            LinearGradient(0f, 0f, end.x, end.y, t.linearColors[b], SWEEP_POSITIONS, TileMode.CLAMP),
                        )
                    }
                corners =
                    if (
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && corner >= 0.5f && t.bands > FIRST_CORNER_BAND
                    ) {
                        val hsx = max(w * 0.5f, 1f)
                        val hsy = max(h * 0.5f, 1f)
                        val normalRadius =
                            min(max(corner, min(glass.bevel * density, min(w, h) * 0.45f)), min(hsx, hsy))
                        t.cornersFor(
                            corner,
                            normalRadius,
                            (corner / hsx).coerceIn(0f, 1f),
                            (corner / hsy).coerceIn(0f, 1f),
                        )
                    } else {
                        null
                    }
            } else {
                table = null
                diagonals = null
                corners = null
            }
        } else {
            table = null
            diagonals = null
            corners = null
        }
    }

    override fun draw(scope: DrawScope, alpha: Float) {
        val t = table ?: return
        val diag = diagonals ?: return
        val cs = corners
        val bands = t.bands
        if (cs == null) {
            for (b in 0 until bands) drawBand(scope, t, b, diag[b], alpha)
            return
        }
        // Bands before FIRST_CORNER_BAND (the innermost, widest band) stay on the plain diagonal over the whole
        // outline.
        for (b in 0 until FIRST_CORNER_BAND) drawBand(scope, t, b, diag[b], alpha)

        // Snap every joint to a whole surface pixel so Skia uses integer non-AA clipping and partitions pixels
        // cleanly with zero double-coverage hairline when corner is fractional (e.g. 30 dp * 2.625 = 78.75 px).
        val cuts = veilJointCuts(w, h, corner)
        val cutL = cuts[0]
        val cutR = cuts[1]
        val cutT = cuts[2]
        val cutB = cuts[3]
        val outerR = ceil(w)
        val outerB = ceil(h)

        // Straight edges: complement of the four corner squares, pairwise disjoint on integer pixel boundaries.
        if (cutR > cutL) {
            scope.clipRect(cutL, 0f, cutR, outerB) {
                for (b in FIRST_CORNER_BAND until bands) drawBand(this, t, b, diag[b], alpha)
            }
        }
        if (cutB > cutT) {
            if (cutL > 0f) {
                scope.clipRect(0f, cutT, cutL, cutB) {
                    for (b in FIRST_CORNER_BAND until bands) drawBand(this, t, b, diag[b], alpha)
                }
            }
            if (outerR > cutR) {
                scope.clipRect(cutR, cutT, outerR, cutB) {
                    for (b in FIRST_CORNER_BAND until bands) drawBand(this, t, b, diag[b], alpha)
                }
            }
        }

        // Four corner squares: each corner's SweepGradient is centred at (0, 0) and translated to (cx, cy).
        drawCorner(scope, t, cs.brushes[0], 0f, 0f, cutL, cutT, corner, corner, alpha)
        drawCorner(scope, t, cs.brushes[1], cutR, 0f, outerR, cutT, w - corner, corner, alpha)
        drawCorner(scope, t, cs.brushes[2], cutR, cutB, outerR, outerB, w - corner, h - corner, alpha)
        drawCorner(scope, t, cs.brushes[3], 0f, cutB, cutL, outerB, corner, h - corner, alpha)
    }

    private fun drawBand(scope: DrawScope, t: EdgeTable, b: Int, brush: ShaderBrush, alpha: Float) =
        scope.strokeInside(w, h, corner, brush, alpha, t.strokes[b])

    private fun drawCorner(
        scope: DrawScope,
        t: EdgeTable,
        brushes: Array<ShaderBrush>,
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        cx: Float,
        cy: Float,
        alpha: Float,
    ) {
        // Snap the canvas translation to a whole pixel so stroked round-rect AA matches untranslated drawing;
        // shifting a 20+ dp SweepGradient centre by <= 0.5 px changes the angle by < 0.4 degrees (< 0.5 level).
        val tx = cx.roundToInt().toFloat()
        val ty = cy.roundToInt().toFloat()
        scope.clipRect(left, top, right, bottom) {
            translate(tx, ty) {
                for (b in FIRST_CORNER_BAND until t.bands) {
                    val middle = t.widths[b] * 0.5f
                    drawRoundRect(
                        brush = brushes[b - FIRST_CORNER_BAND],
                        topLeft = Offset(middle - tx, middle - ty),
                        size = Size((w - 2f * middle).coerceAtLeast(0f), (h - 2f * middle).coerceAtLeast(0f)),
                        cornerRadius = CornerRadius((corner - middle).coerceAtLeast(0f)),
                        alpha = alpha,
                        style = t.strokes[b],
                    )
                }
            }
        }
    }

    override fun drawOutermost(scope: DrawScope, color: Color, alpha: Float) {
        val t = table ?: return
        scope.strokeInside(w, h, corner, SolidColor(color), alpha, t.strokes[t.bands - 1])
    }

    private class CornerSet(
        val cornerKey: Int,
        val normalKey: Int,
        val rxKey: Int,
        val ryKey: Int,
        /** Indexed by [corner 0..3][band - FIRST_CORNER_BAND]. */
        val brushes: Array<Array<ShaderBrush>>,
    )

    /**
     * Precomputed band averages for one material, density, band cap and dense body tint. Shared across painters on the
     * main thread so each new size only looks up stops instead of integrating [GlassEdgeLight] per pixel.
     */
    private class EdgeTable(
        val glass: GlassMaterial,
        val density: Float,
        val bandCap: Float,
        val underTopArgb: Int,
        val underBottomArgb: Int,
        private val underTopR: Float,
        private val underTopG: Float,
        private val underTopB: Float,
        private val underBotR: Float,
        private val underBotG: Float,
        private val underBotB: Float,
    ) {
        val widths: FloatArray = run {
            val out = ArrayList<Float>(5)
            for (dp in (if (glass.light) DAY_BANDS else NIGHT_BANDS).reversed()) {
                val px = min(dp * density, bandCap)
                if (px > (out.lastOrNull() ?: 0f) + 0.25f) out += px
            }
            out.reversed().toFloatArray()
        }
        val bands = widths.size
        val depths = FloatArray(bands) { 0.5f * (widths[it] + if (it + 1 < bands) widths[it + 1] else 0f) }
        val strokes = Array(bands) { Stroke(widths[it]) }

        // 1D LUTs in lit (0..1) and back (0..1), which exclude each other.
        private val litMixed = Array(bands) { FloatArray(LUT_STEPS + 1) }
        private val litSlate = Array(bands) { FloatArray(LUT_STEPS + 1) }
        private val ndlSlate = FloatArray(bands)
        private val backMixed = Array(bands) { FloatArray(LUT_STEPS + 1) }
        private val backSlate0 = Array(bands) { FloatArray(LUT_STEPS + 1) }
        private val backSlate1 = Array(bands) { FloatArray(LUT_STEPS + 1) }

        /** Precomputed straight-edge diagonal stops for every band (independent of w, h). */
        val linearColors: Array<IntArray> = Array(bands) { IntArray(SWEEP_STOPS) }

        // Scratch arrays for compose() — main-thread only, reused across corner builds.
        private val scale = FloatArray(bands)
        private val offset = FloatArray(bands * 3)
        private val composed = IntArray(bands)
        private val underR = FloatArray(bands)
        private val underG = FloatArray(bands)
        private val underB = FloatArray(bands)

        // Small MRU cache of corner sweep brushes for this table.
        private val cornerCache = arrayOfNulls<CornerSet>(CORNER_CACHE_SIZE)
        private var cornerCount = 0

        init {
            if (bands > 0) {
                buildLuts()
                buildLinear()
            }
        }

        private fun buildLuts() {
            val rw = glass.rimWidth * density
            val hair = glass.hairline * density
            val zone = max(glass.glowWidth * density, 1e-3f)
            val bottomLuma = 0.2126f * underBotR + 0.7152f * underBotG + 0.0722f * underBotB
            val bottomLinear = srgbToLinear(bottomLuma)
            val bottomFlare = 0.55f + 0.9f * (bottomLinear / (bottomLinear + 0.02f) - 0.4f).coerceIn(0f, 1.5f)

            for (b in 0 until bands) {
                val outer = widths[b]
                val inner = if (b + 1 < bands) widths[b + 1] else 0f
                val samples = max(ceil((outer - inner) * 4f).toInt(), 1)
                val invN = 1f / samples
                val us = FloatArray(samples)
                val e3s = FloatArray(samples)
                val contourBase = FloatArray(samples)
                val shadeBase = FloatArray(samples)
                val poolBase = FloatArray(samples)
                for (k in 0 until samples) {
                    val u = inner + (k + 0.5f) * (outer - inner) * invN
                    us[k] = u
                    val e = 1f - (u / zone).coerceIn(0f, 1f)
                    val e2 = e * e
                    e3s[k] = e2 * e
                    contourBase[k] = if (e > 0f) glass.edgeAlpha * (1f - glassSmoothstep(0f, 2.5f * hair, u)) else 0f
                    shadeBase[k] = if (e > 0f) glass.innerShadow * e2 else 0f
                    val x = (1f - e - 0.40f) / 0.30f
                    poolBase[k] = if (e > 0f) glass.glow * exp(-x * x) * min(4f * e, 1f) else 0f
                }

                val lm = litMixed[b]
                val ls = litSlate[b]
                val bm = backMixed[b]
                val bs0 = backSlate0[b]
                val bs1 = backSlate1[b]

                for (i in 0..LUT_STEPS) {
                    val t = i.toFloat() / LUT_STEPS
                    val rwEnd = rw * (1.1f + 0.9f * t)
                    val glLit = glass.rimLit * t.pow(glass.rimFocus)
                    val glBack = glass.rimBack * t.pow(glass.rimFocus)
                    val cFactor = 1f - 0.7f * t

                    var sumLitM = 0f
                    var sumLitS = 0f
                    var sumNdlS = 0f
                    var sumBackM = 0f
                    var sumBackS0 = 0f
                    var sumBackS1 = 0f

                    for (k in 0 until samples) {
                        val u = us[k]
                        val e3 = e3s[k]
                        if (e3 <= 0f) continue
                        val line = 1f - glassSmoothstep(0.35f * rw, rwEnd, u)
                        val sb = shadeBase[k]
                        val cb = contourBase[k]

                        // Lit branch (back = 0, negNdl = 0)
                        val dLit = 0.45f * sb + cb * cFactor
                        val gLit = (line * (glass.rimBase + glLit) + 0.30f * glLit * e3).coerceIn(0f, 1f)
                        sumLitM += gLit
                        sumLitS += (1f - gLit) * dLit
                        if (i == 0) sumNdlS += (1f - gLit) * (0.55f * sb)

                        // Back branch (lit = 0)
                        val d0 = 0.45f * sb + cb
                        val d1 = 0.55f * sb
                        val shaded = bottomLuma * (1f - (d0 + HALF_SQRT2 * d1))
                        val caustic =
                            (t * poolBase[k] * bottomFlare * (0.35f + 0.65f * shaded) / max(1f - shaded, 1e-3f))
                                .coerceIn(0f, 1f)
                        val gBack = (line * (glass.rimBase + glBack) + 0.30f * glBack * e3).coerceIn(0f, 1f)
                        val mixed = 1f - (1f - caustic) * (1f - gBack)
                        sumBackM += mixed
                        val keep = 1f - mixed
                        sumBackS0 += keep * d0
                        sumBackS1 += keep * d1
                    }

                    lm[i] = sumLitM * invN
                    ls[i] = sumLitS * invN
                    if (i == 0) ndlSlate[b] = sumNdlS * invN
                    bm[i] = sumBackM * invN
                    bs0[i] = sumBackS0 * invN
                    bs1[i] = sumBackS1 * invN
                }
            }
        }

        private fun buildLinear() {
            for (i in 0 until SWEEP_STOPS) {
                val sweep = SQRT2 * (1f - 2f * SWEEP_POSITIONS[i])
                val ndl = HALF_SQRT2 * (sweep / 0.1f).coerceIn(-1f, 1f)
                val height = if (sweep >= 0f) 0f else 1f
                for (b in 0 until bands) evalBand(b, sweep, ndl, height)
                compose()
                for (b in 0 until bands) linearColors[b][i] = composed[b]
            }
        }

        fun cornersFor(corner: Float, normalRadius: Float, rx: Float, ry: Float): CornerSet {
            val ck = (corner * 4f + 0.5f).toInt()
            val nk = (normalRadius * 4f + 0.5f).toInt()
            val rxk = (rx / CORNER_RATIO_STEP + 0.5f).toInt()
            val ryk = (ry / CORNER_RATIO_STEP + 0.5f).toInt()
            for (i in 0 until cornerCount) {
                val entry = cornerCache[i]!!
                if (entry.cornerKey == ck && entry.normalKey == nk && entry.rxKey == rxk && entry.ryKey == ryk) {
                    if (i > 0) {
                        System.arraycopy(cornerCache, 0, cornerCache, 1, i)
                        cornerCache[0] = entry
                    }
                    return entry
                }
            }
            val cQ = ck * 0.25f
            val nQ = nk * 0.25f
            val rxQ = (rxk * CORNER_RATIO_STEP).coerceIn(0f, 1f)
            val ryQ = (ryk * CORNER_RATIO_STEP).coerceIn(0f, 1f)
            val built = buildCorners(ck, nk, rxk, ryk, cQ, nQ, rxQ, ryQ)
            val move = min(cornerCount, CORNER_CACHE_SIZE - 1)
            if (move > 0) System.arraycopy(cornerCache, 0, cornerCache, 1, move)
            cornerCache[0] = built
            if (cornerCount < CORNER_CACHE_SIZE) cornerCount++
            return built
        }

        private fun buildCorners(
            ck: Int,
            nk: Int,
            rxk: Int,
            ryk: Int,
            corner: Float,
            normalRadius: Float,
            rx: Float,
            ry: Float,
        ): CornerSet {
            val cornerBands = bands - FIRST_CORNER_BAND
            val invC = 1f / max(corner, 1e-3f)
            val invHsx = rx * invC
            val invHsy = ry * invC
            val nrDiff = normalRadius - corner
            val stops = Array(cornerBands) { IntArray(CORNER_STOPS) }
            val brushes =
                Array(4) { k ->
                    val sx = CORNER_SX[k]
                    val sy = CORNER_SY[k]
                    val baseIdx = k * CORNER_STOPS
                    for (i in 0 until CORNER_STOPS) {
                        val ca = CORNER_COS[baseIdx + i]
                        val sa = CORNER_SIN[baseIdx + i]
                        for (b in 0 until bands) {
                            val reach = max(corner - depths[b], 0f)
                            val dx = ca * reach
                            val dy = sa * reach
                            val xNorm = sx * (1f - rx) + dx * invHsx
                            val yNorm = sy * (1f - ry) + dy * invHsy
                            val sweep = -HALF_SQRT2 * (xNorm + yNorm)
                            val qx = nrDiff + sx * dx
                            val qy = nrDiff + sy * dy
                            val ndl =
                                when {
                                    qx > 0f && qy > 0f -> -HALF_SQRT2 * (qx * sx + qy * sy) / sqrt(qx * qx + qy * qy)
                                    qx > qy -> -HALF_SQRT2 * sx
                                    else -> -HALF_SQRT2 * sy
                                }
                            val height = (yNorm * 0.5f + 0.5f).coerceIn(0f, 1f)
                            evalBand(b, sweep, ndl, height)
                        }
                        compose()
                        for (b in FIRST_CORNER_BAND until bands) stops[b - FIRST_CORNER_BAND][i] = composed[b]
                    }
                    Array(cornerBands) { cb -> ShaderBrush(quadrant(k, stops[cb])) }
                }
            return CornerSet(ck, nk, rxk, ryk, brushes)
        }

        private fun evalBand(b: Int, sweep: Float, ndl: Float, height: Float) {
            val ur = underTopR + (underBotR - underTopR) * height
            val ug = underTopG + (underBotG - underTopG) * height
            val ub = underTopB + (underBotB - underTopB) * height
            underR[b] = ur
            underG[b] = ug
            underB[b] = ub

            val lit = glassSmoothstep(0.25f, 1.35f, sweep) * max(ndl, 0f)
            val back = glassSmoothstep(0.25f, 1.35f, -sweep) * max(-ndl, 0f)
            val mAvg: Float
            val slateAvg: Float
            if (lit > 0f) {
                val f = lit * LUT_STEPS
                val idx = f.toInt().coerceAtMost(LUT_STEPS - 1)
                val frac = f - idx
                val lm = litMixed[b]
                val ls = litSlate[b]
                mAvg = lm[idx] + (lm[idx + 1] - lm[idx]) * frac
                slateAvg = ls[idx] + (ls[idx + 1] - ls[idx]) * frac
            } else if (back > 0f) {
                val f = back * LUT_STEPS
                val idx = f.toInt().coerceAtMost(LUT_STEPS - 1)
                val frac = f - idx
                val bm = backMixed[b]
                val bs0 = backSlate0[b]
                val bs1 = backSlate1[b]
                mAvg = bm[idx] + (bm[idx + 1] - bm[idx]) * frac
                val s0 = bs0[idx] + (bs0[idx + 1] - bs0[idx]) * frac
                val s1 = bs1[idx] + (bs1[idx + 1] - bs1[idx]) * frac
                slateAvg = s0 + (-ndl).coerceIn(0f, 1f) * s1
            } else {
                mAvg = litMixed[b][0]
                slateAvg = litSlate[b][0] + (-ndl).coerceIn(0f, 1f) * ndlSlate[b]
            }
            scale[b] = 1f - mAvg - slateAvg
            offset[b * 3] = mAvg
            offset[b * 3 + 1] = mAvg + slateAvg * ug * (1f - GlassEdgeLight.SHADE_TINT[1])
            offset[b * 3 + 2] = mAvg + slateAvg * ub * (1f - GlassEdgeLight.SHADE_TINT[2])
        }

        private fun compose() {
            var s = 1f
            var o0 = 0f
            var o1 = 0f
            var o2 = 0f
            for (b in 0 until bands) {
                val base = b * 3
                val sb = scale[b]
                val off0 = offset[base]
                val off1 = offset[base + 1]
                val off2 = offset[base + 2]
                val ratio = if (s > 1e-4f) sb / s else 1f
                var a = 1f - ratio
                var exact = ratio <= 1f
                var c0: Float
                var c1: Float
                var c2: Float
                if (a > 1e-6f) {
                    c0 = (off0 - o0 * ratio) / a
                    c1 = (off1 - o1 * ratio) / a
                    c2 = (off2 - o2 * ratio) / a
                } else {
                    c0 = if (abs(off0 - o0 * ratio) < 0.5f / 255f) 0f else -1f
                    c1 = if (abs(off1 - o1 * ratio) < 0.5f / 255f) 0f else -1f
                    c2 = if (abs(off2 - o2 * ratio) < 0.5f / 255f) 0f else -1f
                }
                if (
                    c0 < -1e-3f || c0 > 1f + 1e-3f || c1 < -1e-3f || c1 > 1f + 1e-3f || c2 < -1e-3f || c2 > 1f + 1e-3f
                ) {
                    exact = false
                }
                if (!exact) {
                    val ur = underR[b]
                    val ug = underG[b]
                    val ub = underB[b]
                    val x0 = ur * s + o0
                    val x1 = ug * s + o1
                    val x2 = ub * s + o2
                    val t0 = ur * sb + off0
                    val t1 = ug * sb + off1
                    val t2 = ub * sb + off2
                    a =
                        max(
                            max(
                                if (t0 > x0) (t0 - x0) / max(1f - x0, 1e-4f) else (x0 - t0) / max(x0, 1e-4f),
                                if (t1 > x1) (t1 - x1) / max(1f - x1, 1e-4f) else (x1 - t1) / max(x1, 1e-4f),
                            ),
                            if (t2 > x2) (t2 - x2) / max(1f - x2, 1e-4f) else (x2 - t2) / max(x2, 1e-4f),
                        )
                    if (a > 1e-6f) {
                        val invA = 1f / a
                        val keep = 1f - a
                        c0 = (t0 - x0 * keep) * invA
                        c1 = (t1 - x1 * keep) * invA
                        c2 = (t2 - x2 * keep) * invA
                    } else {
                        c0 = 0f
                        c1 = 0f
                        c2 = 0f
                    }
                }
                a = a.coerceIn(0f, 1f)
                val r = c0.coerceIn(0f, 1f)
                val g = c1.coerceIn(0f, 1f)
                val bl = c2.coerceIn(0f, 1f)
                composed[b] = if (a < 0.5f / 255f) 0 else argb(r, g, bl, a)
                val keep = 1f - a
                s *= keep
                o0 = o0 * keep + r * a
                o1 = o1 * keep + g * a
                o2 = o2 * keep + bl * a
            }
        }

        /**
         * Centred at (0, 0) for corner [k] (0 TL, 1 TR, 2 BR, 3 BL). Clamps boundary stop colours outside the quarter
         * turn so axis pixels never see a transparent seam across the 0°/360° wrap.
         */
        private fun quadrant(k: Int, stops: IntArray): SweepGradient {
            val n = stops.size
            val last = stops[n - 1]
            val first = stops[0]
            val colors = IntArray(n + 2)
            when (k) {
                0 -> { // 180..270 (0.50..0.75)
                    colors[0] = first
                    System.arraycopy(stops, 0, colors, 1, n)
                    colors[n + 1] = last
                }
                1 -> { // 270..360 (0.75..1.00): wrap past 0° holds `last`
                    colors[0] = last
                    colors[1] = last
                    System.arraycopy(stops, 0, colors, 2, n)
                }
                2 -> { // 0..90 (0.00..0.25): wrap before 0° holds `first`
                    System.arraycopy(stops, 0, colors, 0, n)
                    colors[n] = last
                    colors[n + 1] = first
                }
                else -> { // 90..180 (0.25..0.50)
                    colors[0] = first
                    System.arraycopy(stops, 0, colors, 1, n)
                    colors[n + 1] = last
                }
            }
            return SweepGradient(0f, 0f, colors, QUADRANT_POSITIONS[k])
        }

        companion object {
            private const val TABLE_CACHE_SIZE = 8
            private const val CORNER_CACHE_SIZE = 12
            private const val LUT_STEPS = 32
            private const val CORNER_RATIO_STEP = 0.004f

            private val cache = arrayOfNulls<EdgeTable>(TABLE_CACHE_SIZE)
            private var count = 0

            fun get(
                glass: GlassMaterial,
                density: Float,
                halfMinDim: Float,
                underTop: Color,
                underBottom: Color,
            ): EdgeTable {
                val cap = min(halfMinDim, 6f * density)
                val topArgb = underTop.toArgb()
                val botArgb = underBottom.toArgb()
                for (i in 0 until count) {
                    val entry = cache[i]!!
                    if (
                        entry.density == density &&
                            entry.bandCap == cap &&
                            entry.underTopArgb == topArgb &&
                            entry.underBottomArgb == botArgb &&
                            (entry.glass === glass || entry.glass == glass)
                    ) {
                        if (i > 0) {
                            System.arraycopy(cache, 0, cache, 1, i)
                            cache[0] = entry
                        }
                        return entry
                    }
                }
                val created =
                    EdgeTable(
                        glass = glass,
                        density = density,
                        bandCap = cap,
                        underTopArgb = topArgb,
                        underBottomArgb = botArgb,
                        underTopR = underTop.red,
                        underTopG = underTop.green,
                        underTopB = underTop.blue,
                        underBotR = underBottom.red,
                        underBotG = underBottom.green,
                        underBotB = underBottom.blue,
                    )
                val move = min(count, TABLE_CACHE_SIZE - 1)
                if (move > 0) System.arraycopy(cache, 0, cache, 1, move)
                cache[0] = created
                if (count < TABLE_CACHE_SIZE) count++
                return created
            }
        }
    }

    private companion object {
        const val SQRT2 = 1.41421356f
        const val HALF_SQRT2 = 0.70710678f
        const val SWEEP_STOPS = 25
        const val CORNER_STOPS = 13
        /**
         * Every band uses corner sweeps in the four corner squares (band 0's caustic and glow differ by 4-7 levels on
         * the diagonal).
         */
        const val FIRST_CORNER_BAND = 0
        /**
         * Band edges in dp from the outline, widest first: night glass has its light in the outermost rows, day glass
         * its shade.
         */
        val NIGHT_BANDS = floatArrayOf(6f, 2.8f, 1.3f, 0.9f, 0.55f)
        val DAY_BANDS = floatArrayOf(6f, 3f, 1.8f, 1.1f, 0.7f)
        /**
         * Where each corner's quarter turn starts, clockwise from the right: top left, top right, bottom right, bottom
         * left.
         */
        val CORNERS = floatArrayOf(180f, 270f, 0f, 90f)
        val CORNER_SX = floatArrayOf(-1f, 1f, 1f, -1f)
        val CORNER_SY = floatArrayOf(-1f, -1f, 1f, 1f)

        val SWEEP_POSITIONS = FloatArray(SWEEP_STOPS) { it / (SWEEP_STOPS - 1f) }
        val CORNER_COS =
            FloatArray(4 * CORNER_STOPS) { idx ->
                val k = idx / CORNER_STOPS
                val i = idx % CORNER_STOPS
                cos(Math.toRadians(CORNERS[k] + 90.0 * i / (CORNER_STOPS - 1))).toFloat()
            }
        val CORNER_SIN =
            FloatArray(4 * CORNER_STOPS) { idx ->
                val k = idx / CORNER_STOPS
                val i = idx % CORNER_STOPS
                sin(Math.toRadians(CORNERS[k] + 90.0 * i / (CORNER_STOPS - 1))).toFloat()
            }
        val QUADRANT_POSITIONS: Array<FloatArray> =
            Array(4) { k ->
                val n = CORNER_STOPS
                val from = CORNERS[k] / 360f
                val to = (CORNERS[k] + 90f) / 360f
                val pos = FloatArray(n + 2)
                when (k) {
                    0 -> {
                        pos[0] = 0f
                        for (i in 0 until n) pos[1 + i] = from + (to - from) * i / (n - 1f)
                        pos[n + 1] = 1f
                    }
                    1 -> {
                        pos[0] = 0f
                        pos[1] = 0.25f
                        for (i in 0 until n) pos[2 + i] = from + (to - from) * i / (n - 1f)
                    }
                    2 -> {
                        for (i in 0 until n) pos[i] = from + (to - from) * i / (n - 1f)
                        pos[n] = 0.75f
                        pos[n + 1] = 1f
                    }
                    else -> {
                        pos[0] = 0f
                        for (i in 0 until n) pos[1 + i] = from + (to - from) * i / (n - 1f)
                        pos[n + 1] = 1f
                    }
                }
                pos
            }

        fun argb(r: Float, g: Float, b: Float, a: Float): Int {
            val ai = (a * 255f + 0.5f).toInt()
            val ri = (r * 255f + 0.5f).toInt()
            val gi = (g * 255f + 0.5f).toInt()
            val bi = (b * 255f + 0.5f).toInt()
            return (ai shl 24) or (ri shl 16) or (gi shl 8) or bi
        }

        fun srgbToLinear(c: Float) = if (c <= 0.04045f) c / 12.92f else ((c + 0.055f) / 1.055f).pow(2.4f)
    }
}

/**
 * Where a surface of [w] x [h] px with [corner] px corners splits into corner squares and straight pieces: left, right,
 * top and bottom cut. Whole pixels, so the pieces share no pixel: on a fractional cut (30 dp at density 2.625 is 78.75
 * px) both covered that column in part, and with anti-aliased clips it showed as a line across the edge.
 */
internal fun veilJointCuts(w: Float, h: Float, corner: Float): FloatArray {
    val left = ceil(corner).coerceAtMost(floor(w * 0.5f))
    val top = ceil(corner).coerceAtMost(floor(h * 0.5f))
    return floatArrayOf(left, floor(w - corner).coerceAtLeast(left), top, floor(h - corner).coerceAtLeast(top))
}
