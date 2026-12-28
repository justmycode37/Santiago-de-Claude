package app.omniroute.santiago.ui.glass

import android.graphics.LinearGradient
import android.graphics.RadialGradient
import android.graphics.Shader.TileMode
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.toArgb
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

private const val SQRT_2 = 1.41421356f
private const val SHADOW_GRADIENT_SAMPLES = 12

/** Error function approximation matching `shader-portable.glsl` verbatim. */
internal fun erfApprox(x: Float): Float {
    val x2 = x * x
    val inner = (1f - exp(-x2 * (1.27323954f + 0.147f * x2) / (1f + 0.147f * x2))).coerceAtLeast(0f)
    val e = sqrt(inner)
    return if (x < 0f) -e else e
}

/**
 * Exact analytical Gaussian straight-edge shadow coverage `0.5 * (1 - erf(d / (sigma * sqrt(2))))` matching
 * `shader-reference.hlsl` / `GlassShaders.kt` (`shadowCover`).
 */
internal fun analyticalShadowCover(distancePx: Float, sigmaPx: Float): Float {
    val sigma = max(sigmaPx, 0.3f)
    return (0.5f * (1f - erfApprox(distancePx / (sigma * SQRT_2)))).coerceIn(0f, 1f)
}

/**
 * Computes marginal per-shell alphas so [layerCount] concentric rounded rectangles drawn outward-to-inward composite to
 * the exact analytical Gaussian CDF shadow tail `0.5 * (1 - erf(z / sqrt(2)))` matching `shader-reference.hlsl` /
 * `GlassShaders.kt`.
 */
internal fun analyticalShadowLayerAlphas(
    totalAlpha: Float,
    layerCount: Int = LiquidGlassTokens.ShadowLayerCount,
): FloatArray {
    if (layerCount <= 0) return FloatArray(0)
    val clampedTotal = totalAlpha.coerceIn(0f, 1f)
    val target =
        FloatArray(layerCount) { i ->
            val u = (i + 1).toFloat() / layerCount.toFloat()
            val z = u * 2.5f
            val tail = (0.5f * (1f - erfApprox(z / SQRT_2))).coerceIn(0f, 1f)
            (clampedTotal * tail).coerceIn(0f, 1f)
        }
    val alphas = FloatArray(layerCount)
    var remaining = 1f
    for (i in layerCount - 1 downTo 0) {
        val desiredRemaining = 1f - target[i]
        val a = (1f - desiredRemaining / max(remaining, 1e-4f)).coerceIn(0f, 1f)
        alphas[i] = a
        remaining *= (1f - a)
    }
    return alphas
}

/**
 * Linear-gradient end point from [Offset.Zero] whose normalized projection maps `(0, 0) -> 0`, `(w, 0) -> 0.5`, `(0, h)
 * -> 0.5`, and `(w, h) -> 1` across any aspect ratio. Equals `(w, h)` on squares (exact 135° diagonal) while preventing
 * wide bars and selection pills from saturating both end caps with peak specular highlights.
 */
internal fun specularDiagonalEnd(width: Float, height: Float): Offset {
    if (!width.isFinite() || !height.isFinite() || width <= 0f || height <= 0f) {
        return Offset.Zero
    }
    val w = width.toDouble()
    val h = height.toDouble()
    val denom = w * w + h * h
    if (denom <= 0.0) return Offset(width, height)
    val factor = (2.0 * w * h) / denom
    return Offset((h * factor).toFloat(), (w * factor).toFloat())
}

internal class AnalyticalShadowSlice(
    val clipLeft: Float,
    val clipTop: Float,
    val clipRight: Float,
    val clipBottom: Float,
    val brush: Brush,
)

internal class AnalyticalShadow(
    val offsetY: Float,
    val slices: List<AnalyticalShadowSlice>,
    val centerRect: Rect? = null,
    val centerColor: Color = Color.Transparent,
)

/** The colours of one gradient, in the form the platform's shaders take. */
internal class ShadowStops(val positions: FloatArray, val colors: IntArray)

/**
 * Samples `totalAlpha * 0.5 * (1 - erf(d / (sigma * sqrt(2))))` across distance `d in [-r, spread]` parameterized by `t
 * = (r + d) / (r + spread)` so radial corners and linear straight edges share identical values along every seam with
 * sub-1-LSB accuracy and zero discrete banding.
 */
internal fun analyticalShadowStops(
    totalAlpha: Float,
    cornerRadiusPx: Float,
    sigmaPx: Float,
    spreadPx: Float,
): ShadowStops {
    val clampedTotal = totalAlpha.coerceIn(0f, 1f)
    val r = cornerRadiusPx.coerceAtLeast(0f)
    val sigma = max(sigmaPx, 0.3f)
    val spread = max(spreadPx, 0.5f)
    val outerRadius = r + spread
    val dMin = -min(r, 2.5f * sigma)
    val needsInnerAnchor = dMin > -r + 0.5f
    val inner = if (needsInnerAnchor) 1 else 0
    val positions = FloatArray(SHADOW_GRADIENT_SAMPLES + 1 + inner)
    val colors = IntArray(positions.size)
    if (needsInnerAnchor) colors[0] = Color.Black.copy(alpha = clampedTotal * analyticalShadowCover(-r, sigma)).toArgb()
    for (i in 0..SHADOW_GRADIENT_SAMPLES) {
        val frac = i.toFloat() / SHADOW_GRADIENT_SAMPLES.toFloat()
        val d = dMin + (spread - dMin) * frac
        positions[i + inner] = ((r + d) / outerRadius).coerceIn(0f, 1f)
        val alpha = if (i == SHADOW_GRADIENT_SAMPLES) 0f else clampedTotal * analyticalShadowCover(d, sigma)
        colors[i + inner] = Color.Black.copy(alpha = alpha).toArgb()
    }
    return ShadowStops(positions, colors)
}

internal fun buildAnalyticalShadow(
    w: Float,
    h: Float,
    cornerPx: Float,
    totalAlpha: Float,
    blurPx: Float,
    offsetY: Float,
): AnalyticalShadow? {
    if (w <= 0f || h <= 0f || totalAlpha <= 0.0005f) return null
    val r = cornerPx.coerceIn(0f, min(w, h) * 0.5f)
    val sigma = max(blurPx * 0.5f, 0.3f)
    val spread = 3f * sigma
    val outerRadius = r + spread
    val stops = analyticalShadowStops(totalAlpha, r, sigma, spread)

    val hasMidX = w - 2f * r > 0.01f
    val hasMidY = h - 2f * r > 0.01f
    val slices = ArrayList<AnalyticalShadowSlice>(8)

    fun addRadial(l: Float, t: Float, ri: Float, b: Float, cx: Float, cy: Float) {
        slices +=
            AnalyticalShadowSlice(
                l,
                t,
                ri,
                b,
                ShaderBrush(RadialGradient(cx, cy, outerRadius, stops.colors, stops.positions, TileMode.CLAMP)),
            )
    }

    fun addLinear(l: Float, t: Float, ri: Float, b: Float, sx: Float, sy: Float, ex: Float, ey: Float) {
        slices +=
            AnalyticalShadowSlice(
                l,
                t,
                ri,
                b,
                ShaderBrush(LinearGradient(sx, sy, ex, ey, stops.colors, stops.positions, TileMode.CLAMP)),
            )
    }

    when {
        !hasMidX && !hasMidY -> {
            addRadial(-spread, -spread, w + spread, h + spread, w * 0.5f, h * 0.5f)
        }
        hasMidX && !hasMidY -> {
            val cy = h * 0.5f
            addRadial(-spread, -spread, r, h + spread, r, cy)
            addRadial(w - r, -spread, w + spread, h + spread, w - r, cy)
            addLinear(r, -spread, w - r, cy, 0f, cy, 0f, -spread)
            addLinear(r, cy, w - r, h + spread, 0f, cy, 0f, h + spread)
        }
        !hasMidX && hasMidY -> {
            val cx = w * 0.5f
            addRadial(-spread, -spread, w + spread, r, cx, r)
            addRadial(-spread, h - r, w + spread, h + spread, cx, h - r)
            addLinear(-spread, r, cx, h - r, cx, 0f, -spread, 0f)
            addLinear(cx, r, w + spread, h - r, cx, 0f, w + spread, 0f)
        }
        else -> {
            addRadial(-spread, -spread, r, r, r, r)
            addRadial(w - r, -spread, w + spread, r, w - r, r)
            addRadial(-spread, h - r, r, h + spread, r, h - r)
            addRadial(w - r, h - r, w + spread, h + spread, w - r, h - r)
            addLinear(r, -spread, w - r, r, 0f, r, 0f, -spread)
            addLinear(r, h - r, w - r, h + spread, 0f, h - r, 0f, h + spread)
            addLinear(-spread, r, r, h - r, r, 0f, -spread, 0f)
            addLinear(w - r, r, w + spread, h - r, w - r, 0f, w + spread, 0f)
        }
    }
    val centerRect = if (hasMidX && hasMidY && abs(offsetY) > r) Rect(r, r, w - r, h - r) else null
    val centerColor = if (centerRect != null) Color(stops.colors[0]) else Color.Transparent
    return AnalyticalShadow(offsetY = offsetY, slices = slices, centerRect = centerRect, centerColor = centerColor)
}

/** Draws [shadow] at [alpha] of the strength it was built with. */
internal fun DrawScope.drawAnalyticalShadow(shadow: AnalyticalShadow?, alpha: Float = 1f) {
    if (shadow == null || alpha <= 0.002f) return
    translate(top = shadow.offsetY) {
        for (slice in shadow.slices) {
            clipRect(slice.clipLeft, slice.clipTop, slice.clipRight, slice.clipBottom) {
                // Pad 1px past the non-AA clip so adjacent slices meet with zero AA seams.
                drawRect(
                    brush = slice.brush,
                    topLeft = Offset(slice.clipLeft - 1f, slice.clipTop - 1f),
                    size =
                        Size(
                            (slice.clipRight - slice.clipLeft) + 2f,
                            (slice.clipBottom - slice.clipTop) + 2f,
                        ),
                    alpha = alpha,
                )
            }
        }
        val center = shadow.centerRect
        if (center != null) {
            clipRect(center.left, center.top, center.right, center.bottom) {
                drawRect(
                    color = shadow.centerColor,
                    topLeft = Offset(center.left - 1f, center.top - 1f),
                    size = Size(center.width + 2f, center.height + 2f),
                    alpha = alpha,
                )
            }
        }
    }
}
