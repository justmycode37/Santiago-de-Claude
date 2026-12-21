package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Exact Clear & Dark Liquid Glass material tokens derived from `SPEC.md`, `tokens.json`,
 * and `tokens.css`. Dark ink-protecting palette is used whenever Liquid Glass is enabled
 * so white text stays legible over both light and dark map content.
 */
internal object LiquidGlassTokens {
    val TintBase = Color(0xFF30333A)
    const val BarTintAlpha = 0.24f
    const val SheetTintAlpha = 0.34f

    val BarSolid = Color(0xFF17181B)
    val CardSolid = Color(0xFF202226)
    val PillSolid = Color(0xFF17181B)

    val TextPrimary = Color(0xFFFFFFFF)
    val TextSecondary = Color(0xC7FFFFFF) // 78% white
    val TextDisabled = Color(0x66FFFFFF) // 40% white

    val Hover = Color(0x14FFFFFF) // 8% white
    val Selected = Color(0x29FFFFFF) // 16% white
    val Pressed = Color(0x40FFFFFF) // 25% white
    val Attention = Color(0x21FF7B86) // #FF7B86 @ 13%
    val Separator = Color(0x29FFFFFF) // 16% white

    val Field = Color(0x29000000) // 16% black
    val FieldFocus = Color(0x38000000) // 22% black
    val FieldLine = Color(0x1FFFFFFF) // 12% white
    val Track = Color(0x24FFFFFF) // 14% white
    val TrackShade = Color(0x33000000) // 20% black
    val EdgeHairline = Color(0x38000000) // 22% black

    val DispersionCool = Color(0xFF84E0FF)
    val DispersionWarm = Color(0xFFFFB28A)

    val Good = Color(0xFF6CCB5F)
    val Warn = Color(0xFFF0B835)
    val Critical = Color(0xFFFF7B86)
    val Accent = Color(0xFF60CDFF)
    // Lightened from #60CDFF so small text clears WCAG 4.5:1 even on worst-case #555555 glass.
    val AccentText = Color(0xFF82D8FF)

    val ContentInset = 11.dp
    val RimWidth = 1.dp
    val HairlineWidth = 0.75.dp
    const val FallbackStrength = 0.5f

    /** 135° 5-stop specular rim stops & alphas verbatim from `tokens.css` / `liquid_controls.rs`. */
    val RimStops = floatArrayOf(0f, 0.26f, 0.54f, 0.78f, 1f)
    val RimAlphas = floatArrayOf(0.92f, 0.19f, 0.06f, 0.23f, 0.58f)

    const val ShadowLayerCount = 6

    private val BarSpec = LiquidGlassSurfaceSpec(
        baseColor = BarSolid,
        fallbackAlpha = 0.82f,
        tintColor = TintBase,
        tintTopAlpha = 0.22f,
        tintBottomAlpha = 0.12f,
        sheenAlpha = 0.09f,
        sheenHeight = 22.dp,
        innerGlowAlpha = 0.06f,
        innerShadowAlpha = 0.14f,
        rimScale = 0.76f,
        outerEdgeAlpha = 0.26f,
        dispersionAlpha = 0.14f,
        shadowAlpha = 0.22f,
        shadowBlur = 22.dp,
        shadowOffsetY = 8.dp,
        contactAlpha = 0.14f,
        contactBlur = 3.dp,
        contactOffsetY = 1.5.dp,
    )

    /**
     * Denser frosted fallback for opt-in chrome floating over opaque UI (Settings or bottom sheets)
     * where unblurred text scrolls beneath the capsule. Blocks sharp glyph bleed-through while
     * preserving Liquid Glass depth, top sheen, subtle dispersion, specular rim, and hairline.
     */
    private val OpaqueBarSpec = LiquidGlassSurfaceSpec(
        baseColor = Color(0xFF1D1F24),
        fallbackAlpha = 0.98f,
        tintColor = TintBase,
        tintTopAlpha = 0.30f,
        tintBottomAlpha = 0.16f,
        sheenAlpha = 0.11f,
        sheenHeight = 22.dp,
        innerGlowAlpha = 0.08f,
        innerShadowAlpha = 0.18f,
        rimScale = 0.84f,
        outerEdgeAlpha = 0.32f,
        dispersionAlpha = 0.16f,
        shadowAlpha = 0.32f,
        shadowBlur = 24.dp,
        shadowOffsetY = 9.dp,
        contactAlpha = 0.20f,
        contactBlur = 3.dp,
        contactOffsetY = 1.5.dp,
    )

    private val CardSpec = LiquidGlassSurfaceSpec(
        baseColor = CardSolid,
        fallbackAlpha = 0.88f,
        tintColor = TintBase,
        tintTopAlpha = 0.24f,
        tintBottomAlpha = 0.14f,
        sheenAlpha = 0.075f,
        sheenHeight = 48.dp,
        innerGlowAlpha = 0.05f,
        innerShadowAlpha = 0.12f,
        rimScale = 0.68f,
        outerEdgeAlpha = 0.26f,
        dispersionAlpha = 0.12f,
        shadowAlpha = 0.28f,
        shadowBlur = 30.dp,
        shadowOffsetY = 10.dp,
        contactAlpha = 0.16f,
        contactBlur = 3.dp,
        contactOffsetY = 1.5.dp,
    )

    private val OpaqueCardSpec = LiquidGlassSurfaceSpec(
        baseColor = Color(0xFF212429),
        fallbackAlpha = 0.97f,
        tintColor = TintBase,
        tintTopAlpha = 0.28f,
        tintBottomAlpha = 0.16f,
        sheenAlpha = 0.09f,
        sheenHeight = 48.dp,
        innerGlowAlpha = 0.06f,
        innerShadowAlpha = 0.15f,
        rimScale = 0.76f,
        outerEdgeAlpha = 0.30f,
        dispersionAlpha = 0.14f,
        shadowAlpha = 0.32f,
        shadowBlur = 30.dp,
        shadowOffsetY = 10.dp,
        contactAlpha = 0.20f,
        contactBlur = 3.dp,
        contactOffsetY = 1.5.dp,
    )

    private val PillSpec = LiquidGlassSurfaceSpec(
        baseColor = PillSolid,
        fallbackAlpha = 0.86f,
        tintColor = TintBase,
        tintTopAlpha = 0.20f,
        tintBottomAlpha = 0.10f,
        sheenAlpha = 0.08f,
        sheenHeight = 18.dp,
        innerGlowAlpha = 0.06f,
        innerShadowAlpha = 0.12f,
        rimScale = 0.74f,
        outerEdgeAlpha = 0.24f,
        dispersionAlpha = 0.14f,
        shadowAlpha = 0.20f,
        shadowBlur = 14.dp,
        shadowOffsetY = 5.dp,
        contactAlpha = 0.12f,
        contactBlur = 2.5.dp,
        contactOffsetY = 1.dp,
    )

    private val OpaquePillSpec = LiquidGlassSurfaceSpec(
        baseColor = Color(0xFF1D1F24),
        fallbackAlpha = 0.97f,
        tintColor = TintBase,
        tintTopAlpha = 0.26f,
        tintBottomAlpha = 0.14f,
        sheenAlpha = 0.10f,
        sheenHeight = 18.dp,
        innerGlowAlpha = 0.07f,
        innerShadowAlpha = 0.16f,
        rimScale = 0.82f,
        outerEdgeAlpha = 0.30f,
        dispersionAlpha = 0.16f,
        shadowAlpha = 0.26f,
        shadowBlur = 16.dp,
        shadowOffsetY = 6.dp,
        contactAlpha = 0.16f,
        contactBlur = 2.5.dp,
        contactOffsetY = 1.dp,
    )

    fun specFor(kind: GlassKind, opaqueBackdrop: Boolean = false): LiquidGlassSurfaceSpec =
        if (opaqueBackdrop) {
            when (kind) {
                GlassKind.BAR -> OpaqueBarSpec
                GlassKind.CARD -> OpaqueCardSpec
                GlassKind.PILL -> OpaquePillSpec
            }
        } else {
            when (kind) {
                GlassKind.BAR -> BarSpec
                GlassKind.CARD -> CardSpec
                GlassKind.PILL -> PillSpec
            }
        }
}

/** Per-kind fallback shading, rim, dispersion, and analytical shadow configuration. */
@Immutable
internal data class LiquidGlassSurfaceSpec(
    val baseColor: Color,
    val fallbackAlpha: Float,
    val tintColor: Color,
    val tintTopAlpha: Float,
    val tintBottomAlpha: Float,
    val sheenAlpha: Float,
    val sheenHeight: Dp,
    val innerGlowAlpha: Float,
    val innerShadowAlpha: Float,
    val rimScale: Float,
    val outerEdgeAlpha: Float,
    val dispersionAlpha: Float,
    val shadowAlpha: Float,
    val shadowBlur: Dp,
    val shadowOffsetY: Dp,
    val contactAlpha: Float,
    val contactBlur: Dp,
    val contactOffsetY: Dp,
)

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
 * Exact analytical Gaussian straight-edge shadow coverage `0.5 * (1 - erf(d / (sigma * sqrt(2))))`
 * matching `shader-reference.hlsl` / `GlassShaders.kt` (`shadowCover`).
 */
internal fun analyticalShadowCover(distancePx: Float, sigmaPx: Float): Float {
    val sigma = max(sigmaPx, 0.3f)
    return (0.5f * (1f - erfApprox(distancePx / (sigma * SQRT_2)))).coerceIn(0f, 1f)
}

/**
 * Computes marginal per-shell alphas so [layerCount] concentric rounded rectangles drawn
 * outward-to-inward composite to the exact analytical Gaussian CDF shadow tail
 * `0.5 * (1 - erf(z / sqrt(2)))` matching `shader-reference.hlsl` / `GlassShaders.kt`.
 */
internal fun analyticalShadowLayerAlphas(
    totalAlpha: Float,
    layerCount: Int = LiquidGlassTokens.ShadowLayerCount,
): FloatArray {
    if (layerCount <= 0) return FloatArray(0)
    val clampedTotal = totalAlpha.coerceIn(0f, 1f)
    val target = FloatArray(layerCount) { i ->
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
 * Linear-gradient end point from [Offset.Zero] whose normalized projection maps
 * `(0, 0) -> 0`, `(w, 0) -> 0.5`, `(0, h) -> 0.5`, and `(w, h) -> 1` across any aspect ratio.
 * Equals `(w, h)` on squares (exact 135° diagonal) while preventing wide bars and selection pills
 * from saturating both end caps with peak specular highlights.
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

private class AnalyticalShadowSlice(
    val clipLeft: Float,
    val clipTop: Float,
    val clipRight: Float,
    val clipBottom: Float,
    val brush: Brush,
)

private class AnalyticalShadow(
    val offsetY: Float,
    val slices: List<AnalyticalShadowSlice>,
    val centerRect: Rect? = null,
    val centerColor: Color = Color.Transparent,
)

/**
 * Samples `totalAlpha * 0.5 * (1 - erf(d / (sigma * sqrt(2))))` across distance `d in [-r, spread]`
 * parameterized by `t = (r + d) / (r + spread)` so radial corners and linear straight edges share
 * identical values along every seam with sub-1-LSB accuracy and zero discrete banding.
 */
internal fun analyticalShadowStops(
    totalAlpha: Float,
    cornerRadiusPx: Float,
    sigmaPx: Float,
    spreadPx: Float,
): Array<Pair<Float, Color>> {
    val clampedTotal = totalAlpha.coerceIn(0f, 1f)
    val r = cornerRadiusPx.coerceAtLeast(0f)
    val sigma = max(sigmaPx, 0.3f)
    val spread = max(spreadPx, 0.5f)
    val outerRadius = r + spread
    val dMin = -min(r, 2.5f * sigma)
    val needsInnerAnchor = dMin > -r + 0.5f
    val stops = ArrayList<Pair<Float, Color>>(SHADOW_GRADIENT_SAMPLES + if (needsInnerAnchor) 2 else 1)
    if (needsInnerAnchor) {
        stops += 0f to Color.Black.copy(alpha = clampedTotal * analyticalShadowCover(-r, sigma))
    }
    for (i in 0..SHADOW_GRADIENT_SAMPLES) {
        val frac = i.toFloat() / SHADOW_GRADIENT_SAMPLES.toFloat()
        val d = dMin + (spread - dMin) * frac
        val t = ((r + d) / outerRadius).coerceIn(0f, 1f)
        val alpha = if (i == SHADOW_GRADIENT_SAMPLES) 0f else clampedTotal * analyticalShadowCover(d, sigma)
        stops += t to Color.Black.copy(alpha = alpha)
    }
    return stops.toTypedArray()
}

private fun buildAnalyticalShadow(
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
        slices += AnalyticalShadowSlice(
            l, t, ri, b,
            Brush.radialGradient(*stops, center = Offset(cx, cy), radius = outerRadius),
        )
    }

    fun addLinear(l: Float, t: Float, ri: Float, b: Float, sx: Float, sy: Float, ex: Float, ey: Float) {
        slices += AnalyticalShadowSlice(
            l, t, ri, b,
            Brush.linearGradient(*stops, start = Offset(sx, sy), end = Offset(ex, ey)),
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
    val centerColor = if (centerRect != null) stops.first().second else Color.Transparent
    return AnalyticalShadow(offsetY = offsetY, slices = slices, centerRect = centerRect, centerColor = centerColor)
}

private fun DrawScope.drawAnalyticalShadow(shadow: AnalyticalShadow?) {
    if (shadow == null) return
    translate(top = shadow.offsetY) {
        for (slice in shadow.slices) {
            clipRect(slice.clipLeft, slice.clipTop, slice.clipRight, slice.clipBottom) {
                // Pad 1px past the non-AA clip so adjacent slices meet with zero AA seams.
                drawRect(
                    brush = slice.brush,
                    topLeft = Offset(slice.clipLeft - 1f, slice.clipTop - 1f),
                    size = Size(
                        (slice.clipRight - slice.clipLeft) + 2f,
                        (slice.clipBottom - slice.clipTop) + 2f,
                    ),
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
                )
            }
        }
    }
}

/**
 * Shared opt-in Liquid Glass surface modifier for Compose map chrome, popovers, pills, and cards.
 *
 * - When [LocalLiquidGlassEnabled] is `false`: returns `this` unmodified (no registration, no draw cost).
 * - When enabled: attaches [rememberGlassRegistration]'s modifier exactly once with `active = liveBackdrop`.
 * - When `enabled && liveBackdrop && registration.live`: leaves the canvas transparent so the real GL
 *   refraction layer behind it renders cleanly without double tinting or double rims.
 * - Otherwise (sheet overlap, missing GL host, or disabled live backdrop): paints the polished frosted
 *   dark fallback with protected contrast, analytical drop/contact shadows, top sheen, subtle
 *   dispersion edge, 135° 5-stop specular rim, and outer containment hairline while keeping content sharp.
 *
 * Callers opting a `Surface` into this modifier should set `color = Color.Transparent`,
 * `shadowElevation = 0.dp`, `tonalElevation = 0.dp`, and `border = null` when enabled.
 */
@Composable
internal fun Modifier.liquidGlassSurface(
    kind: GlassKind,
    radius: Dp,
    liveBackdrop: Boolean = true,
    press: Float = 0f,
    opaqueBackdrop: Boolean = false,
): Modifier {
    if (!LocalLiquidGlassEnabled.current) return this
    val clampedPress = press.coerceIn(0f, 1f)
    val effectiveLive = liveBackdrop && !opaqueBackdrop
    val registration = rememberGlassRegistration(
        kind = kind,
        radius = radius,
        active = effectiveLive,
        press = clampedPress,
    )
    val pressState = rememberUpdatedState(clampedPress)
    val pressProvider = remember(pressState) { { pressState.value } }
    val useLiveGl = effectiveLive && registration.live
    return this
        .then(registration.modifier)
        .then(
            if (useLiveGl) {
                Modifier
            } else {
                Modifier.liquidGlassFallback(
                    kind = kind,
                    radius = radius,
                    opaqueBackdrop = opaqueBackdrop,
                    pressProvider = pressProvider,
                )
            },
        )
}

/**
 * Polished frosted dark fallback renderer (no BlurMaskFilter/RenderEffect dependencies,
 * hardware-accelerated across API 26+ and Robolectric native graphics).
 */
private fun Modifier.liquidGlassFallback(
    kind: GlassKind,
    radius: Dp,
    opaqueBackdrop: Boolean,
    pressProvider: () -> Float,
): Modifier = drawWithCache {
    val spec = LiquidGlassTokens.specFor(kind, opaqueBackdrop = opaqueBackdrop)
    val w = size.width
    val h = size.height
    val cornerPx = min(radius.toPx(), min(w, h) * 0.5f).coerceAtLeast(0f)
    val cornerRadius = CornerRadius(cornerPx, cornerPx)
    val surfacePath = Path().apply {
        addRoundRect(RoundRect(left = 0f, top = 0f, right = w, bottom = h, cornerRadius = cornerRadius))
    }

    val rimStrokePx = LiquidGlassTokens.RimWidth.toPx()
    val rimHalf = rimStrokePx * 0.5f
    val hairlinePx = LiquidGlassTokens.HairlineWidth.toPx()
    val dispersionStrokePx = 1.5.dp.toPx()
    val innerDepthPx = (if (kind == GlassKind.CARD) 5.dp else 4.dp).toPx()
    val innerHalf = innerDepthPx * 0.5f

    val dropShadow = buildAnalyticalShadow(
        w = w,
        h = h,
        cornerPx = cornerPx,
        totalAlpha = spec.shadowAlpha,
        blurPx = spec.shadowBlur.toPx(),
        offsetY = spec.shadowOffsetY.toPx(),
    )
    val contactShadow = buildAnalyticalShadow(
        w = w,
        h = h,
        cornerPx = cornerPx,
        totalAlpha = spec.contactAlpha,
        blurPx = spec.contactBlur.toPx(),
        offsetY = spec.contactOffsetY.toPx(),
    )

    val sheenBottomY = min(h, spec.sheenHeight.toPx()).coerceAtLeast(1f)
    val bodyFill = spec.baseColor.copy(alpha = spec.fallbackAlpha)
    val tintBrush = Brush.verticalGradient(
        colors = listOf(
            spec.tintColor.copy(alpha = spec.tintTopAlpha),
            spec.tintColor.copy(alpha = spec.tintBottomAlpha),
        ),
        startY = 0f,
        endY = h,
    )
    val sheenBrush = Brush.verticalGradient(
        colors = listOf(Color.White.copy(alpha = spec.sheenAlpha), Color.Transparent),
        startY = 0f,
        endY = sheenBottomY,
    )
    val diagEnd = specularDiagonalEnd(w, h)
    val innerGlowBrush = Brush.linearGradient(
        colors = listOf(Color.White.copy(alpha = spec.innerGlowAlpha), Color.Transparent),
        start = Offset.Zero,
        end = diagEnd,
    )
    val innerShadowBrush = Brush.linearGradient(
        colors = listOf(Color.Transparent, Color.Black.copy(alpha = spec.innerShadowAlpha)),
        start = Offset.Zero,
        end = diagEnd,
    )
    val dispersionBrush = Brush.linearGradient(
        0f to LiquidGlassTokens.DispersionCool.copy(alpha = spec.dispersionAlpha),
        0.46f to Color.Transparent,
        1f to LiquidGlassTokens.DispersionWarm.copy(alpha = spec.dispersionAlpha),
        start = Offset.Zero,
        end = diagEnd,
    )
    val rimStops = Array(LiquidGlassTokens.RimStops.size) { idx ->
        LiquidGlassTokens.RimStops[idx] to Color.White.copy(
            alpha = (LiquidGlassTokens.RimAlphas[idx] * spec.rimScale).coerceIn(0f, 1f),
        )
    }
    val rimBrush = Brush.linearGradient(
        *rimStops,
        start = Offset.Zero,
        end = diagEnd,
    )
    val outerHairline = Color.Black.copy(alpha = spec.outerEdgeAlpha)

    val rimRectTopLeft = Offset(rimHalf, rimHalf)
    val rimRectSize = Size((w - rimStrokePx).coerceAtLeast(0f), (h - rimStrokePx).coerceAtLeast(0f))
    val rimCorner = CornerRadius((cornerPx - rimHalf).coerceAtLeast(0f), (cornerPx - rimHalf).coerceAtLeast(0f))

    val innerRectTopLeft = Offset(innerHalf, innerHalf)
    val innerRectSize = Size((w - innerDepthPx).coerceAtLeast(0f), (h - innerDepthPx).coerceAtLeast(0f))
    val innerCorner = CornerRadius((cornerPx - innerHalf).coerceAtLeast(0f), (cornerPx - innerHalf).coerceAtLeast(0f))

    val dispInset = rimStrokePx + dispersionStrokePx * 0.5f
    val dispTopLeft = Offset(dispInset, dispInset)
    val dispSize = Size((w - dispInset * 2f).coerceAtLeast(0f), (h - dispInset * 2f).coerceAtLeast(0f))
    val dispCorner = CornerRadius((cornerPx - dispInset).coerceAtLeast(0f), (cornerPx - dispInset).coerceAtLeast(0f))

    val rimStroke = Stroke(width = rimStrokePx)
    val innerStroke = Stroke(width = innerDepthPx)
    val dispStroke = Stroke(width = dispersionStrokePx)
    val hairlineStroke = Stroke(width = hairlinePx)

    onDrawBehind {
        if (w <= 0f || h <= 0f) return@onDrawBehind

        // 1) Continuous analytical erf drop + contact shadows strictly outside the translucent body.
        clipPath(surfacePath, clipOp = ClipOp.Difference) {
            drawAnalyticalShadow(dropShadow)
            drawAnalyticalShadow(contactShadow)
        }

        // 2) Frosted dark body, atmospheric tint, sheen, inner depth, dispersion edge, and 135° rim.
        val press = pressProvider().coerceIn(0f, 1f)
        clipPath(surfacePath) {
            drawRect(color = bodyFill)
            drawRect(brush = tintBrush)
            drawRect(brush = sheenBrush)
            drawRoundRect(
                brush = innerGlowBrush,
                topLeft = innerRectTopLeft,
                size = innerRectSize,
                cornerRadius = innerCorner,
                style = innerStroke,
            )
            drawRoundRect(
                brush = innerShadowBrush,
                topLeft = innerRectTopLeft,
                size = innerRectSize,
                cornerRadius = innerCorner,
                style = innerStroke,
            )
            if (press > 0.001f) {
                // Soft contact illumination matching SPEC.md without reducing contrast.
                drawRect(color = Color.White.copy(alpha = press * 0.10f))
            }
            drawRoundRect(
                brush = dispersionBrush,
                topLeft = dispTopLeft,
                size = dispSize,
                cornerRadius = dispCorner,
                style = dispStroke,
            )
            drawRoundRect(
                brush = rimBrush,
                topLeft = rimRectTopLeft,
                size = rimRectSize,
                cornerRadius = rimCorner,
                style = rimStroke,
            )
            if (press > 0.001f) {
                drawRoundRect(
                    color = Color.White.copy(alpha = press * 0.14f),
                    topLeft = rimRectTopLeft,
                    size = rimRectSize,
                    cornerRadius = rimCorner,
                    style = rimStroke,
                )
            }
        }

        // 3) Outer containment hairline so edges stay razor-clean against bright or dark maps.
        drawRoundRect(
            color = outerHairline,
            topLeft = Offset.Zero,
            size = size,
            cornerRadius = cornerRadius,
            style = hairlineStroke,
        )
    }
}

/**
 * Draw-phase-only travelling selection lens modifier (`SPEC.md` Section 5).
 * Settles to a quiet plain `rgba(255,255,255,0.16)` selection fill with no persistent outline
 * at rest, and lifts into a crisp optical droplet with cool/warm dispersion rim and 135°
 * aspect-normalized specular rim while moving.
 */
internal fun Modifier.liquidSelectionLens(
    radius: Dp,
    openProvider: () -> Float,
    isSheet: Boolean = false,
): Modifier = drawWithCache {
    val w = size.width
    val h = size.height
    val cornerPx = min(radius.toPx(), min(w, h) * 0.5f).coerceAtLeast(0f)
    val cornerRadius = CornerRadius(cornerPx, cornerPx)
    val strokePx = 1.dp.toPx()
    val half = strokePx * 0.5f
    val strokeCorner = CornerRadius((cornerPx - half).coerceAtLeast(0f), (cornerPx - half).coerceAtLeast(0f))
    val strokeTopLeft = Offset(half, half)
    val strokeSize = Size((w - strokePx).coerceAtLeast(0f), (h - strokePx).coerceAtLeast(0f))
    val stroke = Stroke(width = strokePx)
    val dispStrokePx = 1.25.dp.toPx()
    val dispStroke = Stroke(width = dispStrokePx)
    val restFill = LiquidGlassTokens.Selected
    val movingFill = if (isSheet) Color(0x3DFFFFFF) else Color(0x1FFFFFFF)
    val diagEnd = specularDiagonalEnd(w, h)

    val rimStops = Array(LiquidGlassTokens.RimStops.size) { idx ->
        LiquidGlassTokens.RimStops[idx] to Color.White.copy(alpha = LiquidGlassTokens.RimAlphas[idx] * 0.78f)
    }
    val rimBrush = Brush.linearGradient(
        *rimStops,
        start = Offset.Zero,
        end = diagEnd,
    )
    val dispersionBrush = Brush.linearGradient(
        0f to LiquidGlassTokens.DispersionCool.copy(alpha = 0.28f),
        0.5f to Color.Transparent,
        1f to LiquidGlassTokens.DispersionWarm.copy(alpha = 0.28f),
        start = Offset.Zero,
        end = diagEnd,
    )

    onDrawBehind {
        if (w <= 0f || h <= 0f) return@onDrawBehind
        val open = openProvider().coerceIn(0f, 1f)
        val fill = if (open <= 0.001f) restFill else lerp(restFill, movingFill, open)
        drawRoundRect(
            color = fill,
            topLeft = Offset.Zero,
            size = size,
            cornerRadius = cornerRadius,
        )
        if (open > 0.01f) {
            drawRoundRect(
                brush = dispersionBrush,
                topLeft = strokeTopLeft,
                size = strokeSize,
                cornerRadius = strokeCorner,
                alpha = open,
                style = dispStroke,
            )
            drawRoundRect(
                brush = rimBrush,
                topLeft = strokeTopLeft,
                size = strokeSize,
                cornerRadius = strokeCorner,
                alpha = open,
                style = stroke,
            )
        }
    }
}
