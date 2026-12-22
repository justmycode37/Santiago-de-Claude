package app.omniroute.santiago.ui.glass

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
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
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

    private val diagonal = specularDiagonalEnd(w, h)
    private val bevelBrush = Brush.linearGradient(
        0f to Color.White.copy(alpha = spec.innerGlowAlpha * 0.5f),
        0.48f to Color.White.copy(alpha = 0f),
        0.52f to spec.shadeColor.copy(alpha = 0f),
        1f to spec.shadeColor.copy(alpha = spec.innerShadowAlpha * 0.5f),
        start = Offset.Zero,
        end = diagonal,
    )
    private val dispersionBrush = Brush.linearGradient(
        0f to spec.dispersionCool.copy(alpha = spec.dispersionAlpha),
        0.46f to spec.dispersionCool.copy(alpha = 0f),
        0.54f to spec.dispersionWarm.copy(alpha = 0f),
        1f to spec.dispersionWarm.copy(alpha = spec.dispersionAlpha),
        start = Offset.Zero,
        end = diagonal,
    )
    private val rimBrush = specularRimBrush(spec.rimScale, diagonal)

    private val hairline = InsetStroke(0f, LiquidGlassTokens.HairlineWidth)
    private val rim = InsetStroke(hairline.width, LiquidGlassTokens.RimWidth)
    private val dispersion = InsetStroke(rim.inset + rim.width, 1.5.dp)
    /** Two nested strokes at half strength each: the bevel ends in a step nobody sees. */
    private val bevel = InsetStroke(0f, spec.bevel)
    private val bevelEdge = InsetStroke(0f, spec.bevel * 0.5f)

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

    private inner class InsetStroke(val inset: Float, widthDp: Dp) {
        val width = with(px) { widthDp.toPx() }
        private val middle = inset + width * 0.5f
        private val topLeft = Offset(middle, middle)
        private val box = Size((w - 2f * middle).coerceAtLeast(0f), (h - 2f * middle).coerceAtLeast(0f))
        private val round = CornerRadius((corner - middle).coerceAtLeast(0f))
        private val stroke = Stroke(width)

        fun draw(scope: DrawScope, brush: Brush, alpha: Float) =
            scope.drawRoundRect(brush, topLeft, box, round, alpha, stroke)

        fun draw(scope: DrawScope, color: Color, alpha: Float) =
            scope.drawRoundRect(color, topLeft, box, round, stroke, alpha)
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
        bevel.draw(this, bevelBrush, a)
        bevelEdge.draw(this, bevelBrush, a)
        dispersion.draw(this, dispersionBrush, a)
        rim.draw(this, rimBrush, a)
        if (press > 0.001f) rim.draw(this, Color.White, a * press * 0.14f)
        hairline.draw(this, spec.shadeColor, a * spec.outerEdgeAlpha)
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
