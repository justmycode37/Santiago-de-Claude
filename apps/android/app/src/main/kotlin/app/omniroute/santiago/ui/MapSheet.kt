package app.omniroute.santiago.ui

import androidx.compose.animation.*
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import app.omniroute.santiago.Panel
import app.omniroute.santiago.search.CategoryPage
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.analyticalShadowLayerAlphas
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The time and weather chips can wrap onto a second line. At the middle stop, leave space for both pin heads, the
 * credits and the route between them. Shorter displays still need room for a scrollable timeline and the Start row. All
 * lengths are dp.
 */
internal fun journeyMiddleFraction(available: Float, peek: Float, plannerBottom: Float): Float {
    if (available <= 0f) return .5f
    val timeline = maxOf(240f, peek + 61f)
    val mid = maxOf(timeline, available - plannerBottom - 156f)
    return minOf(.5f, mid / available)
}

/** Same three resting positions as the journey sheet on the web. All lengths here are dp. */
@Immutable
internal class SheetPositions(available: Float, peek: Float, middle: Float, inset: Float) {
    val full = (available - inset).coerceAtLeast(68f).coerceAtMost(available)
    val low = peek.coerceAtMost(full)
    val mid = (available * middle).coerceIn(low, full).takeIf { it - low >= 60f && full - it >= 60f }
    private val maxVisualHeight = min(available.coerceAtLeast(full), full + MAX_ELASTIC_OVER_FULL_DP)
    private val stops = listOfNotNull(low, mid, full).distinct()

    val hasMultipleStops: Boolean
        get() = full - low > 0.5f

    fun height(fraction: Float): Float =
        when {
            fraction <= .18f -> low
            fraction >= .80f -> full
            else -> mid ?: full
        }

    fun isAtLow(fraction: Float): Boolean = height(fraction) <= low + 0.5f

    fun isAtFull(fraction: Float): Boolean = height(fraction) >= full - 0.5f

    fun tapTargetFraction(fraction: Float): Float = if (isAtLow(fraction)) (if (mid != null) .5f else .97f) else .12f

    fun expandTargetFraction(fraction: Float): Float? = if (!hasMultipleStops || isAtFull(fraction)) null else .97f

    /** From [full] on a three-stop display, steps through [mid] so TalkBack reaches all detents. */
    fun collapseTargetFraction(fraction: Float): Float? =
        when {
            !hasMultipleStops || isAtLow(fraction) -> null
            isAtFull(fraction) && mid != null -> .5f
            else -> .12f
        }

    fun settle(origin: Float, height: Float, velocityY: Float): Float {
        val current = this.height(origin)
        val index = stops.indexOf(current)
        var best = stops.minBy { abs(it - height) }
        // A fast flick still moves one stop when it covered only a few pixels.
        // A long drag to the far end wins over that short flick.
        if (best == current && abs(velocityY) > 500f) {
            best = stops.getOrNull(index + if (velocityY > 0) -1 else 1) ?: current
        }
        return when (best) {
            low -> .12f
            full -> .97f
            else -> .5f
        }
    }

    fun elastic(height: Float): Float =
        when {
            height > full -> full + 2f * sqrt(height - full)
            height < low -> (low + ELASTIC_LOW_SLOPE * (height - low)).coerceAtLeast(ELASTIC_MIN_HEIGHT_DP)
            else -> height
        }

    /** Exact inverse of [elastic] so re-grabbing during rebound never double-applies elasticity. */
    fun inverseElastic(visualHeight: Float): Float =
        when {
            visualHeight > full -> {
                val over = (visualHeight - full) * 0.5f
                full + over * over
            }
            visualHeight < low ->
                if (low <= ELASTIC_MIN_HEIGHT_DP) low
                else low + (visualHeight.coerceAtLeast(ELASTIC_MIN_HEIGHT_DP) - low) / ELASTIC_LOW_SLOPE
            else -> visualHeight
        }

    /** Clamps raw drag to both elastic limits so reversing direction responds on the first pixel. */
    fun clampRawDrag(rawHeight: Float): Float {
        val minRaw = if (low <= ELASTIC_MIN_HEIGHT_DP) low else low - (low - ELASTIC_MIN_HEIGHT_DP) / ELASTIC_LOW_SLOPE
        return rawHeight.coerceIn(minRaw, inverseElastic(maxVisualHeight))
    }

    override fun equals(other: Any?): Boolean =
        this === other ||
            (other is SheetPositions &&
                full == other.full &&
                low == other.low &&
                mid == other.mid &&
                maxVisualHeight == other.maxVisualHeight)

    override fun hashCode(): Int {
        var r = full.hashCode()
        r = 31 * r + low.hashCode()
        r = 31 * r + (mid?.hashCode() ?: 0)
        return 31 * r + maxVisualHeight.hashCode()
    }

    private companion object {
        const val ELASTIC_MIN_HEIGHT_DP = 48f
        const val ELASTIC_LOW_SLOPE = 0.35f
        const val MAX_ELASTIC_OVER_FULL_DP = 20f
    }
}

/**
 * Only the layout of the sheet reads the transient height. The map receives the final inset once. Kept stable across
 * [SheetPositions] updates so mid-flight settles retarget smoothly.
 */
@Stable
internal class SheetDrag(
    stops: SheetPositions,
    density: Float,
    private val scope: CoroutineScope,
    reduced: Boolean,
    initialFraction: Float,
    private val commit: (Float) -> Unit,
    wide: Boolean = false,
    initialPanel: Any? = null,
) : NestedScrollConnection {
    var stops: SheetPositions = stops
        private set

    var density: Float = density.coerceAtLeast(0.01f)
        private set

    var reduced: Boolean = reduced
        private set

    var wide: Boolean = wide
        private set

    private var origin = initialFraction
    private var lastExternalFraction = initialFraction
    private var lastPanel = initialPanel

    var height by mutableFloatStateOf(stops.height(origin))
        private set

    private var targetHeight = height
    private var velocityDpPerSec = 0f
    private var raw: Float? = null
    private var rawIsElastic = false
    private var animation: Job? = null

    var activelyDragging by mutableStateOf(false)
        private set

    val isSettling: Boolean
        get() = animation?.isActive == true

    val pixels: Int
        get() = (height * this.density).roundToInt()

    private fun cancelAnimation() {
        val old = animation
        animation = null
        old?.cancel()
    }

    private fun snapTo(destination: Float) {
        cancelAnimation()
        velocityDpPerSec = 0f
        height = destination
        targetHeight = destination
    }

    private fun clearDrag() {
        raw = null
        rawIsElastic = false
        activelyDragging = false
    }

    /**
     * Critically damped (`zeta = 1`, `omega = sqrt(k)`) approach is strictly monotone with zero overshoot iff `v0`
     * points toward `destination` and `|v0| <= omega * |destination - height|`.
     */
    private fun monotoneSpringVelocity(destination: Float, initialVelocityDp: Float): Float {
        if (!initialVelocityDp.isFinite()) return 0f
        val delta = destination - height
        if (delta * initialVelocityDp <= 0f) return 0f
        val cap = (SPRING_MONOTONE_OMEGA * abs(delta)).coerceAtMost(MAX_FLING_VELOCITY_DP_PER_SEC)
        return initialVelocityDp.coerceIn(-cap, cap)
    }

    private fun animateToHeight(destination: Float, initialVelocityDp: Float, fromRelease: Boolean) {
        targetHeight = destination
        val snapEps = 0.25f / density
        val safeVel = monotoneSpringVelocity(destination, initialVelocityDp)
        if (reduced || !scope.isActive || abs(height - destination) <= snapEps) {
            snapTo(destination)
            return
        }
        cancelAnimation()
        val startHeight = height
        val lo = min(startHeight, destination)
        val hi = max(startHeight, destination)
        val useSpring = fromRelease || abs(safeVel) >= 4f
        val spec =
            if (useSpring) {
                spring(Spring.DampingRatioNoBouncy, SPRING_STIFFNESS, snapEps)
            } else {
                tween<Float>(durationMillis = 250, easing = SantiagoMotion.EaseEasing)
            }
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                var completed = false
                try {
                    animate(startHeight, destination, if (useSpring) safeVel else 0f, spec) { h, v ->
                        height = h.coerceIn(lo, hi)
                        velocityDpPerSec = v
                    }
                    completed = true
                } finally {
                    if (animation === launched) {
                        animation = null
                        velocityDpPerSec = 0f
                        if (completed) height = destination
                    }
                }
            }
        animation = launched
        launched.start()
    }

    fun updateConfig(
        newStops: SheetPositions,
        newDensity: Float,
        newReduced: Boolean,
        externalFraction: Float,
        newWide: Boolean = false,
        externalPanel: Any? = lastPanel,
    ) {
        val safeDensity = newDensity.coerceAtLeast(0.01f)
        val stopsChanged = newStops != this.stops
        val boundsChanged = abs(newStops.full - this.stops.full) > 0.5f || abs(newStops.low - this.stops.low) > 0.5f
        val reducedTurnedOn = newReduced && !this.reduced
        val wideChanged = newWide != this.wide
        val panelChanged = externalPanel != lastPanel
        val fractionChanged = externalFraction != lastExternalFraction

        this.stops = newStops
        this.density = safeDensity
        this.reduced = newReduced
        this.wide = newWide
        lastExternalFraction = externalFraction
        lastPanel = externalPanel

        if (newWide) {
            clearDrag()
            origin = externalFraction
            snapTo(newStops.height(externalFraction))
            return
        }
        if (panelChanged && raw != null) clearDrag()

        val activeRaw = raw
        if (activeRaw != null) {
            if (stopsChanged) {
                val clamped =
                    if (rawIsElastic) newStops.clampRawDrag(activeRaw)
                    else activeRaw.coerceIn(newStops.low, newStops.full)
                raw = clamped
                height = if (rawIsElastic) newStops.elastic(clamped) else clamped
                targetHeight = height
            }
            return
        }

        if (fractionChanged || panelChanged) origin = externalFraction
        val destination = newStops.height(origin)
        val snapEps = 0.25f / safeDensity
        when {
            reducedTurnedOn || wideChanged -> snapTo(destination)
            animation?.isActive == true -> {
                val clamped = if (boundsChanged) height.coerceIn(newStops.low, newStops.full) else height
                if (clamped != height || abs(destination - targetHeight) > snapEps) {
                    height = clamped
                    animateToHeight(destination, velocityDpPerSec, fromRelease = !fractionChanged && !panelChanged)
                }
            }
            // Viewport bounds changed while resting (IME, rotation, split-screen): track synchronously.
            boundsChanged && !fractionChanged && !panelChanged -> snapTo(destination)
            abs(height - destination) > snapEps -> animateToHeight(destination, 0f, fromRelease = false)
            else -> snapTo(destination)
        }
    }

    fun beginTouchDrag() {
        if (wide) return
        if (animation?.isActive == true) {
            cancelAnimation()
            velocityDpPerSec = 0f
        }
        raw = stops.clampRawDrag(stops.inverseElastic(height))
        rawIsElastic = true
        activelyDragging = true
    }

    private fun change(dy: Float, elastic: Boolean): Float {
        if (wide || !dy.isFinite() || dy == 0f) return 0f
        val old =
            raw
                ?: if (elastic) stops.clampRawDrag(stops.inverseElastic(height))
                else height.coerceIn(stops.low, stops.full)
        val next = old - dy / density
        val limited = if (elastic) stops.clampRawDrag(next) else next.coerceIn(stops.low, stops.full)
        if (limited == old && raw != null) return 0f
        cancelAnimation()
        velocityDpPerSec = 0f
        raw = limited
        rawIsElastic = elastic
        activelyDragging = true
        height = if (elastic) stops.elastic(limited) else limited
        targetHeight = height
        return (old - limited) * density
    }

    fun drag(dy: Float) {
        change(dy, elastic = true)
    }

    fun finish(velocityPxPerSec: Float) {
        val hadRaw = raw != null
        clearDrag()
        if (!hadRaw) return
        val velocityYDp = if (velocityPxPerSec.isFinite()) velocityPxPerSec / density else 0f
        val settledFraction = stops.settle(origin, height, velocityYDp)
        val destination = stops.height(settledFraction)
        val previousHeight = stops.height(origin)
        if (abs(previousHeight - destination) <= 0.5f) {
            animateToHeight(previousHeight, -velocityYDp, fromRelease = true)
        } else {
            origin = settledFraction
            animateToHeight(destination, -velocityYDp, fromRelease = true)
            commit(settledFraction)
        }
    }

    private fun handOffToChildAtFull() {
        clearDrag()
        snapTo(stops.full)
        if (!stops.isAtFull(origin)) {
            origin = 0.97f
            commit(0.97f)
        }
    }

    // The list takes over at full height. Pulling down scrolls it back to the first row
    // before handing the unused part of that same gesture to the sheet.
    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (wide || source != NestedScrollSource.UserInput) return Offset.Zero
        val snapEps = 0.25f / density
        if (available.y >= 0f || height >= stops.full - snapEps) return Offset.Zero
        val consumedY = change(available.y, elastic = false)
        if (height >= stops.full - snapEps) handOffToChildAtFull()
        return Offset(0f, consumedY)
    }

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
        if (wide || source != NestedScrollSource.UserInput) return Offset.Zero
        if (raw != null && consumed.y != 0f && height >= stops.full - 0.5f) handOffToChildAtFull()
        return if (available.y > 0f && height > stops.low + 0.25f / density) {
            Offset(0f, change(available.y, elastic = false))
        } else {
            Offset.Zero
        }
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (wide || raw == null) return Velocity.Zero
        if (height >= stops.full - 0.5f && available.y < 0f) {
            // Already at full with upward fling: commit full without consuming child velocity.
            handOffToChildAtFull()
            return Velocity.Zero
        }
        finish(available.y)
        return Velocity(0f, available.y)
    }

    private companion object {
        const val SPRING_STIFFNESS = 620f
        const val MAX_FLING_VELOCITY_DP_PER_SEC = 3600f
        val SPRING_MONOTONE_OMEGA = sqrt(SPRING_STIFFNESS) * 0.98f
    }
}

internal const val SHEET_SURFACE_TAG = "map-sheet-surface"
internal const val SHEET_BOTTOM_FILLER_TAG = "map-sheet-bottom-filler"
internal const val SHEET_HANDLE_TAG = "map-sheet-handle"

/** True while [MapSheet] is animating an outgoing sheet away after its target became null. */
internal val LocalSheetExiting = compositionLocalOf { false }

// A panel or category swap drops the old content at once, so only one panel is ever composed. The
// new one starts mostly inked and a short step to one side, then settles without overshoot.
internal const val SHEET_SWAP_INK_FLOOR = 0.72f
internal val SHEET_SWAP_SHIFT = 14.dp
private val SheetSwapSpring = spring<Float>(Spring.DampingRatioNoBouncy, 700f, 0.001f)

/**
 * Sends the sheet surface's bounds to the caller only when they change. [token] names the surface that last reported,
 * so one which leaves late cannot clear the bounds of the one that replaced it.
 */
internal class SheetBoundsPublisher(private var sink: ((Rect?) -> Unit)? = null) {
    private var owner: Any? = null
    private var bounds: Rect? = null

    fun connect(next: ((Rect?) -> Unit)?) {
        val previous = sink
        sink = next
        if (bounds == null) return
        if (previous == null) next?.invoke(bounds) else if (next == null) previous(null)
    }

    fun publish(token: Any, next: Rect) {
        owner = token
        if (next == bounds) return
        bounds = next
        sink?.invoke(next)
    }

    fun release(token: Any) {
        if (owner !== token) return
        owner = null
        bounds = null
        sink?.invoke(null)
    }
}

private const val STANDARD_HANDLE_HEIGHT_DP = 26f
private const val COMPACT_HANDLE_HEIGHT_DP = 20f
private const val COMPACT_FULL_THRESHOLD_DP = 180f

internal fun sheetHandleHeightDp(stops: SheetPositions): Float =
    if (!stops.hasMultipleStops && stops.full < COMPACT_FULL_THRESHOLD_DP) COMPACT_HANDLE_HEIGHT_DP
    else STANDARD_HANDLE_HEIGHT_DP

/**
 * Theme-aware Liquid Glass frosted sheet palette (`darkDefault.sheet` / `lightDefault.sheet`). Preserves dark and light
 * child ink legibility without registering fullscreen regions in GL.
 */
@Immutable
internal data class SheetGlassPalette(
    val isDark: Boolean,
    val baseColor: Color,
    val restBaseAlpha: Float,
    val activeBaseAlpha: Float,
    val tintColor: Color,
    val tintTopAlpha: Float,
    val tintBottomAlpha: Float,
    val hostSurfaceMatch: Color,
    val sheenAlpha: Float,
    val innerGlowAlpha: Float,
    val innerShadowColor: Color,
    val innerShadowAlpha: Float,
    val dispersionCool: Color,
    val dispersionWarm: Color,
    val dispersionAlpha: Float,
    val rimScale: Float,
    val outerHairlineAlpha: Float,
    val shadowAlpha: Float,
    val contactAlpha: Float,
    val handleRestColor: Color,
    val handleActiveColor: Color,
    val handleHaloColor: Color,
)

private val DarkSheetGlassPalette =
    SheetGlassPalette(
        isDark = true,
        baseColor = Color(0xFF202226),
        restBaseAlpha = 0.965f,
        activeBaseAlpha = 0.965f,
        tintColor = Color(0xFF30333A),
        tintTopAlpha = 0.28f,
        tintBottomAlpha = 0.16f,
        hostSurfaceMatch = Color(0xFF23262C),
        sheenAlpha = 0.07f,
        innerGlowAlpha = 0.055f,
        innerShadowColor = Color.Black,
        innerShadowAlpha = 0.12f,
        dispersionCool = Color(0xFF84E0FF),
        dispersionWarm = Color(0xFFFFB28A),
        dispersionAlpha = 0.11f,
        rimScale = 0.68f,
        outerHairlineAlpha = 0.24f,
        shadowAlpha = 0.26f,
        contactAlpha = 0.14f,
        handleRestColor = Color(0x8CFFFFFF),
        handleActiveColor = Color(0xCCFFFFFF),
        handleHaloColor = Color(0x1FFFFFFF),
    )

private val LightSheetGlassPalette =
    SheetGlassPalette(
        isDark = false,
        baseColor = Color(0xFFF6F8FB),
        restBaseAlpha = 0.965f,
        activeBaseAlpha = 0.965f,
        tintColor = Color(0xFFF8FAFC),
        tintTopAlpha = 0.36f,
        tintBottomAlpha = 0.20f,
        hostSurfaceMatch = Color(0xFFF5F7FA),
        sheenAlpha = 0.30f,
        innerGlowAlpha = 0.18f,
        innerShadowColor = Color(0xFF1C2430),
        innerShadowAlpha = 0.055f,
        dispersionCool = Color(0xFF5BC8F5),
        dispersionWarm = Color(0xFFF59E6C),
        dispersionAlpha = 0.085f,
        rimScale = 0.88f,
        outerHairlineAlpha = 0.15f,
        shadowAlpha = 0.19f,
        contactAlpha = 0.08f,
        handleRestColor = Color(0x611C2028),
        handleActiveColor = Color(0x941C2028),
        handleHaloColor = Color(0x121C2028),
    )

internal fun sheetGlassPaletteFor(isDark: Boolean): SheetGlassPalette =
    if (isDark) DarkSheetGlassPalette else LightSheetGlassPalette

private const val SHEET_DROP_SHADOW_LAYERS = 4
private const val SHEET_CONTACT_SHADOW_LAYERS = 2
private const val DISPERSION_ACTIVE_BOOST = 1.35f
private const val TOP_LEGIBILITY_OPAQUE_DP = 120f
private const val TOP_LEGIBILITY_FADE_END_DP = 156f

private val DarkDropShadowAlphas =
    analyticalShadowLayerAlphas(DarkSheetGlassPalette.shadowAlpha, SHEET_DROP_SHADOW_LAYERS)
private val DarkContactShadowAlphas =
    analyticalShadowLayerAlphas(DarkSheetGlassPalette.contactAlpha, SHEET_CONTACT_SHADOW_LAYERS)
private val LightDropShadowAlphas =
    analyticalShadowLayerAlphas(LightSheetGlassPalette.shadowAlpha, SHEET_DROP_SHADOW_LAYERS)
private val LightContactShadowAlphas =
    analyticalShadowLayerAlphas(LightSheetGlassPalette.contactAlpha, SHEET_CONTACT_SHADOW_LAYERS)

internal class SheetGlassEntry(
    val palette: SheetGlassPalette,
    val wide: Boolean,
    val isRtl: Boolean,
    val dockBottom: Boolean,
    val rPx: Float,
    val density: Float,
    val width: Float,
    val clipHeight: Float,
) {
    val innerHalf = 2.5f * density
    val dispInset = 1.75f * density
    val rimHalf = 0.5f * density
    val hairHalf = 0.375f * density
    val dockBleedPx = 6.5f * density + 4f + rPx

    val innerStroke = Stroke(width = 5f * density)
    val dispStroke = Stroke(width = 1.5f * density)
    val rimStroke = Stroke(width = 1f * density)
    val hairStroke = Stroke(width = 0.75f * density)

    val shadowSpreadPx = 25.5f * density
    val contactSpreadPx = 2.7f * density
    val shadowOffsetX = if (!wide) 0f else if (isRtl) -3f * density else 3f * density
    val shadowOffsetY = (if (wide) 2f else -2f) * density
    val contactOffsetX = if (!wide) 0f else if (isRtl) -1f * density else 1f * density
    val contactOffsetY = (if (wide) 1f else -0.75f) * density
    val dropAlphas = if (palette.isDark) DarkDropShadowAlphas else LightDropShadowAlphas
    val contactAlphas = if (palette.isDark) DarkContactShadowAlphas else LightContactShadowAlphas

    val shadowClipPath =
        Path().apply {
            val corner = CornerRadius(rPx, rPx)
            val zero = CornerRadius.Zero
            addRoundRect(
                RoundRect(
                    left = 0f,
                    top = 0f,
                    right = width,
                    bottom = if (wide) clipHeight else (rPx + 2f),
                    topLeftCornerRadius = if (rPx > 0f && (!wide || isRtl)) corner else zero,
                    topRightCornerRadius = if (rPx > 0f && (!wide || !isRtl)) corner else zero,
                    bottomRightCornerRadius = if (rPx > 0f && wide && !isRtl && !dockBottom) corner else zero,
                    bottomLeftCornerRadius = if (rPx > 0f && wide && isRtl && !dockBottom) corner else zero,
                ),
            )
        }

    // Theme-matching opaque base across the top header band (handle + title/controls) so
    // unblurred PlannerBar controls and map labels never bleed through while dragging or settled,
    // feathering smoothly into the frosted sheet body below without changing hue or edge optics.
    val topLegibilityOpaquePx = TOP_LEGIBILITY_OPAQUE_DP * density
    val topLegibilityFadeEndPx = TOP_LEGIBILITY_FADE_END_DP * density
    val topLegibilityBaseBrush =
        Brush.verticalGradient(
            listOf(palette.baseColor, palette.baseColor.copy(alpha = 0f)),
            startY = topLegibilityOpaquePx,
            endY = max(topLegibilityFadeEndPx, topLegibilityOpaquePx + 1f),
        )

    val tintTopBandPx = 360f * density
    val sheenHeightPx = 48f * density
    val glintHeightPx = sheenHeightPx * 1.4f
    val tintDeltaBrush =
        Brush.verticalGradient(
            listOf(
                palette.tintColor.copy(alpha = (palette.tintTopAlpha - palette.tintBottomAlpha).coerceAtLeast(0f)),
                Color.Transparent,
            ),
            startY = 0f,
            endY = tintTopBandPx.coerceAtLeast(1f),
        )
    val sheenBrush =
        Brush.verticalGradient(
            listOf(Color.White.copy(alpha = palette.sheenAlpha), Color.Transparent),
            startY = 0f,
            endY = sheenHeightPx.coerceAtLeast(1f),
        )
    val activeGlintBrush =
        Brush.verticalGradient(
            listOf(Color.White.copy(alpha = if (palette.isDark) 0.045f else 0.08f), Color.Transparent),
            startY = 0f,
            endY = glintHeightPx.coerceAtLeast(1f),
        )
    private val diagEnd =
        Offset(width.coerceAtLeast(1f), (if (wide) clipHeight else min(width, 360f * density)).coerceAtLeast(1f))
    val innerBevelBrush =
        Brush.linearGradient(
            0f to Color.White.copy(alpha = palette.innerGlowAlpha),
            0.48f to Color.Transparent,
            1f to palette.innerShadowColor.copy(alpha = palette.innerShadowAlpha),
            start = Offset.Zero,
            end = diagEnd,
        )
    private val peakDisp = (palette.dispersionAlpha * DISPERSION_ACTIVE_BOOST).coerceAtMost(1f)
    val dispersionBrush =
        Brush.linearGradient(
            0f to palette.dispersionCool.copy(alpha = peakDisp),
            0.48f to Color.Transparent,
            1f to palette.dispersionWarm.copy(alpha = peakDisp),
            start = Offset.Zero,
            end = diagEnd,
        )
    val rimBrush =
        Brush.linearGradient(
            colorStops =
                Array(LiquidGlassTokens.RimStops.size) { i ->
                    LiquidGlassTokens.RimStops[i] to
                        Color.White.copy(alpha = (LiquidGlassTokens.RimAlphas[i] * palette.rimScale).coerceIn(0f, 1f))
                },
            start = Offset.Zero,
            end = diagEnd,
        )
    val outerHairline = Color.Black.copy(alpha = palette.outerHairlineAlpha)
}

/**
 * Width-keyed cache for frosted sheet geometry & brushes. On portrait sheets, dragging changes only height so the top
 * shadow clip path, brushes, and strokes stay cached with zero per-pixel allocations and shadow rasterization stays
 * confined to the narrow top arch strip.
 */
internal class SheetGlassCache {
    private var entry: SheetGlassEntry? = null
    var rebuildCount: Int = 0
        private set

    internal fun ensure(
        palette: SheetGlassPalette,
        wide: Boolean,
        isRtl: Boolean,
        dockBottom: Boolean,
        topCornerPx: Float,
        density: Float,
        w: Float,
        h: Float,
    ): SheetGlassEntry {
        val clampedR = min(topCornerPx, min(w, h) * 0.5f).coerceAtLeast(0f)
        val clipHeight = if (wide) h else clampedR
        val current = entry
        if (
            current != null &&
                current.palette === palette &&
                current.wide == wide &&
                current.isRtl == isRtl &&
                current.dockBottom == dockBottom &&
                current.rPx == clampedR &&
                current.density == density &&
                current.width == w &&
                current.clipHeight == clipHeight
        ) {
            return current
        }
        rebuildCount++
        return SheetGlassEntry(palette, wide, isRtl, dockBottom, clampedR, density, w, clipHeight).also { entry = it }
    }
}

private fun Modifier.mapSheetGlassSurface(
    enabled: Boolean,
    cache: SheetGlassCache,
    palette: SheetGlassPalette,
    wide: Boolean,
    isRtl: Boolean,
    dockBottom: Boolean,
    topCornerRadius: Dp,
    activityProvider: () -> Float,
): Modifier = drawBehind {
    if (!enabled || size.width <= 0f || size.height <= 0f) return@drawBehind
    val g = cache.ensure(palette, wide, isRtl, dockBottom, topCornerRadius.toPx(), density, size.width, size.height)
    drawSheetGlass(g, activityProvider().coerceIn(0f, 1f))
}

private fun DrawScope.drawSheetGlass(g: SheetGlassEntry, activity: Float) {
    val w = size.width
    val h = size.height
    val r = g.rPx
    val wide = g.wide
    val dockLeft = wide && !g.isRtl
    val dockRight = wide && g.isRtl
    val dockBot = !wide || g.dockBottom

    fun drawShadowShells(alphas: FloatArray, spread: Float, dx: Float, dy: Float) {
        translate(dx, dy) {
            for (i in alphas.lastIndex downTo 0) {
                val exp = spread * (i + 1) / alphas.size
                val sr = r + exp
                val left = if (dockLeft) -sr else -exp
                val right = if (dockRight) w + sr else w + exp
                val bottom = if (!wide) (r + exp + spread) else if (dockBot) (h + sr) else (h + exp)
                drawRoundRect(
                    color = Color.Black.copy(alpha = alphas[i]),
                    topLeft = Offset(left, -exp),
                    size = Size(right - left, bottom + exp),
                    cornerRadius = CornerRadius(sr, sr),
                )
            }
        }
    }

    // 1) Analytical erf drop & contact shadows confined to the exposed strip outside the sheet.
    val shadowLeft = if (!wide || dockLeft) 0f else -g.shadowSpreadPx + g.shadowOffsetX - 2f
    val shadowRight = if (!wide || dockRight) w else w + g.shadowSpreadPx + g.shadowOffsetX + 2f
    val shadowTop = -g.shadowSpreadPx + min(g.shadowOffsetY, 0f) - 2f
    val shadowBottom =
        when {
            !wide -> min(r, h)
            dockBot -> h
            else -> h + g.shadowSpreadPx + max(g.shadowOffsetY, 0f) + 2f
        }
    clipRect(shadowLeft, shadowTop, shadowRight, shadowBottom) {
        clipPath(g.shadowClipPath, clipOp = ClipOp.Difference) {
            drawShadowShells(g.dropAlphas, g.shadowSpreadPx, g.shadowOffsetX, g.shadowOffsetY)
            drawShadowShells(g.contactAlphas, g.contactSpreadPx, g.contactOffsetX, g.contactOffsetY)
        }
    }

    // 2) Hardware-scissored frosted body, atmospheric tint, sheen, bevel, dispersion, rim & hairline.
    val padLeft = if (dockLeft) r else 0f
    val padRight = if (dockRight) r else 0f
    val padBot = if (dockBot) r else 0f
    val bodyTopLeft = Offset(-padLeft, 0f)
    val bodySize = Size(w + padLeft + padRight, h + padBot)
    val bodyCorner = CornerRadius(r, r)
    val palette = g.palette
    val baseAlpha = palette.restBaseAlpha + (palette.activeBaseAlpha - palette.restBaseAlpha) * activity

    fun drawStroke(
        inset: Float,
        stroke: Stroke,
        brush: Brush? = null,
        color: Color = Color.Unspecified,
        alpha: Float = 1f,
    ) {
        val left = if (dockLeft) -g.dockBleedPx else inset
        val right = if (dockRight) w + g.dockBleedPx else w - inset
        val bottom = if (dockBot) h + g.dockBleedPx else h - inset
        val sw = right - left
        val sh = bottom - inset
        if (sw <= 0f || sh <= 0f) return
        val sr = (r - inset).coerceAtLeast(0f)
        val tl = Offset(left, inset)
        val sz = Size(sw, sh)
        val cr = CornerRadius(sr, sr)
        if (brush != null) drawRoundRect(brush, tl, sz, cr, alpha = alpha, style = stroke)
        else drawRoundRect(color, tl, sz, cr, style = stroke)
    }

    clipRect(0f, 0f, w, h) {
        drawRoundRect(
            g.topLegibilityBaseBrush,
            bodyTopLeft,
            Size(bodySize.width, min(bodySize.height, g.topLegibilityFadeEndPx + r)),
            bodyCorner,
        )
        drawRoundRect(palette.baseColor.copy(alpha = baseAlpha), bodyTopLeft, bodySize, bodyCorner)
        drawRoundRect(palette.tintColor.copy(alpha = palette.tintBottomAlpha), bodyTopLeft, bodySize, bodyCorner)
        drawRoundRect(
            g.tintDeltaBrush,
            bodyTopLeft,
            Size(bodySize.width, min(bodySize.height, g.tintTopBandPx + r)),
            bodyCorner,
        )
        drawRoundRect(
            g.sheenBrush,
            bodyTopLeft,
            Size(bodySize.width, min(bodySize.height, g.sheenHeightPx + r)),
            bodyCorner,
        )
        if (activity > 0.001f) {
            drawRoundRect(
                g.activeGlintBrush,
                bodyTopLeft,
                Size(bodySize.width, min(bodySize.height, g.glintHeightPx + r)),
                bodyCorner,
                alpha = activity,
            )
        }
        drawStroke(g.innerHalf, g.innerStroke, brush = g.innerBevelBrush)
        val dispAlpha = ((1f + (DISPERSION_ACTIVE_BOOST - 1f) * activity) / DISPERSION_ACTIVE_BOOST).coerceIn(0f, 1f)
        drawStroke(g.dispInset, g.dispStroke, brush = g.dispersionBrush, alpha = dispAlpha)
        drawStroke(g.rimHalf, g.rimStroke, brush = g.rimBrush)
        if (activity > 0.001f) {
            drawStroke(
                g.rimHalf,
                g.rimStroke,
                color = Color.White.copy(alpha = activity * if (palette.isDark) 0.14f else 0.22f),
            )
        }
        drawStroke(g.hairHalf, g.hairStroke, color = g.outerHairline)
    }
}

internal data class SheetTarget(
    val panel: Panel,
    val fraction: Float,
    val stops: SheetPositions,
    val side: Dp,
    val bottom: Dp,
    val categoryPage: CategoryPage? = null,
)

/** Isolated driver so press/drag/activity animations never recompose [MapSheet] or its body. */
@Composable
private fun SheetGlassActivityEffect(
    enabled: Boolean,
    reduced: Boolean,
    interactionSource: MutableInteractionSource,
    drag: SheetDrag,
    activity: Animatable<Float, AnimationVector1D>,
) {
    if (!enabled) {
        LaunchedEffect(activity) { if (activity.value != 0f) activity.snapTo(0f) }
        return
    }
    val pressed by interactionSource.collectIsPressedAsState()
    val engaged = pressed || drag.activelyDragging
    LaunchedEffect(engaged, reduced) {
        val target = if (engaged && !reduced) 1f else 0f
        if (reduced) activity.snapTo(target)
        else activity.animateTo(target, tween(durationMillis = if (engaged) 110 else 220))
    }
}

@Composable
internal fun BoxScope.MapSheet(
    target: SheetTarget?,
    onAdjust: (Float) -> Unit,
    pinDrag: PinDragController? = null,
    /** The visible sheet surface in root px, unclipped, while it is on screen; null once removed. */
    onSurfaceBounds: ((Rect?) -> Unit)? = null,
    content: @Composable (SheetTarget, Modifier) -> Unit,
) {
    // Avoid creating SheetBoundsPublisher and AnimatedContent transition machinery on the bare home map.
    // Remembering initiallyNull preserves the enter slide when the first sheet opens.
    val initiallyNull = remember { target == null }
    var mounted by remember { mutableStateOf(target != null) }
    if (target != null && !mounted) mounted = true
    if (!mounted) return

    val surfaceBounds = remember { SheetBoundsPublisher(onSurfaceBounds) }
    SideEffect { surfaceBounds.connect(onSurfaceBounds) }
    val reduced = rememberReducedMotion()
    val glassEnabled = LocalLiquidGlassEnabled.current
    val activeTarget by rememberUpdatedState(target)
    val side = target != null && target.side > 0.dp
    // Immediately clear sheet bounds on dismissal so an exiting slide animation never blocks pin drops.
    LaunchedEffect(target == null, pinDrag) {
        if (target == null) pinDrag?.updateSheetBounds(null)
    }
    DisposableEffect(pinDrag) {
        onDispose { pinDrag?.updateSheetBounds(null) }
    }
    // Keep the exiting content attached until its last frame, without keeping another
    // board, pin lookup or live journey running when switching between sheets.
    val sheetState = remember { MutableTransitionState(if (initiallyNull) null else target) }
    sheetState.targetState = target
    val sheetTransition = rememberTransition(sheetState, label = "Map sheet")
    sheetTransition.AnimatedContent(
        modifier = Modifier.align(Alignment.BottomStart),
        contentKey = { it != null },
        contentAlignment = Alignment.BottomStart,
        transitionSpec = {
            val enter =
                when {
                    reduced || targetState == null -> EnterTransition.None
                    side -> slideInHorizontally(tween(260, easing = SantiagoMotion.SpringEasing)) { -it }
                    targetState?.panel is Panel.Search || targetState?.panel is Panel.Info ->
                        slideInVertically(tween(280, easing = SantiagoMotion.EaseEasing)) { (it * .4f).roundToInt() } +
                            fadeIn(tween(200, easing = SantiagoMotion.EaseEasing))
                    else -> slideInVertically(tween(260, easing = SantiagoMotion.EaseEasing)) { it }
                }
            val exit =
                when {
                    reduced || initialState == null -> ExitTransition.None
                    (initialState?.side ?: 0.dp) > 0.dp ->
                        slideOutHorizontally(tween(190, easing = SantiagoMotion.EaseEasing)) { -it }
                    else -> slideOutVertically(tween(200, easing = SantiagoMotion.EaseEasing)) { it }
                }
            (enter togetherWith exit).using(null)
        },
    ) { t ->
        if (t == null) return@AnimatedContent
        val exiting = activeTarget == null
        if (reduced && exiting) return@AnimatedContent
        val boundsToken = remember { Any() }
        DisposableEffect(boundsToken) { onDispose { surfaceBounds.release(boundsToken) } }
        val adjustment by rememberUpdatedState(onAdjust)
        val scope = rememberCoroutineScope()
        val density = LocalDensity.current.density
        val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
        val wide = t.side > 0.dp
        val bottomReserve = t.bottom.coerceAtLeast(0.dp)
        val handleHeight = sheetHandleHeightDp(t.stops).dp

        val drag =
            remember(scope) {
                SheetDrag(
                    t.stops,
                    density,
                    scope,
                    reduced,
                    t.fraction,
                    { if (activeTarget != null) adjustment(it) },
                    wide,
                    t.panel,
                )
            }
        SideEffect {
            drag.updateConfig(t.stops, density, reduced, t.fraction, wide, t.panel)
        }

        val draggableState = rememberDraggableState { drag.drag(it) }
        val handleInteraction = remember { MutableInteractionSource() }
        val glassActivity = remember { Animatable(0f) }
        SheetGlassActivityEffect(glassEnabled, reduced, handleInteraction, drag, glassActivity)
        val activityProvider = remember(glassActivity) { { glassActivity.value } }

        // Extend the sheet surface behind the floating bottom bar and bottom safe-area inset
        // so the map never peeks through below the action bar while keeping content above it.
        val frame =
            if (wide) {
                Modifier.width(t.side).fillMaxHeight()
            } else {
                Modifier.fillMaxWidth()
                    .layout { measurable, constraints ->
                        val reservePx = bottomReserve.roundToPx()
                        val h = constraints.constrainHeight((drag.pixels + reservePx).coerceAtLeast(0))
                        val child = measurable.measure(constraints.copy(minHeight = h, maxHeight = h))
                        layout(child.width, h) { child.place(0, 0) }
                    }
                    .nestedScroll(drag)
                    .draggable(
                        state = draggableState,
                        orientation = Orientation.Vertical,
                        enabled = !exiting,
                        onDragStarted = { drag.beginTouchDrag() },
                        onDragStopped = { drag.finish(it) },
                    )
            }

        val colors = santiagoColors
        val glassPalette = remember(colors.isDark) { sheetGlassPaletteFor(colors.isDark) }
        val glassCache = remember { SheetGlassCache() }
        val sheetShape =
            when {
                wide && bottomReserve > 0.dp -> RoundedCornerShape(topEnd = 24.dp)
                wide -> RoundedCornerShape(topEnd = 24.dp, bottomEnd = 24.dp)
                else -> RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)
            }
        val touchGate =
            if (exiting) {
                Modifier.pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
                        }
                    }
                }
            } else {
                Modifier
            }
        val surfaceModifier =
            touchGate
                .then(frame)
                .mapSheetGlassSurface(
                    enabled = glassEnabled,
                    cache = glassCache,
                    palette = glassPalette,
                    wide = wide,
                    isRtl = isRtl,
                    dockBottom = !wide || bottomReserve > 0.dp,
                    topCornerRadius = if (wide) 24.dp else 28.dp,
                    activityProvider = activityProvider,
                )
                .testTag(SHEET_SURFACE_TAG)
                .then(if (exiting) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)
                .onGloballyPositioned { coords ->
                    if (activeTarget != null) pinDrag?.updateSheetBounds(coords.boundsInRoot())
                    surfaceBounds.publish(boundsToken, Rect(coords.positionInRoot(), coords.size.toSize()))
                }

        val innerColors =
            remember(colors, glassEnabled) {
                if (glassEnabled) colors.copy(sheetBg = Color.Transparent) else colors
            }
        val outerScheme = MaterialTheme.colorScheme
        val innerScheme =
            remember(outerScheme, glassEnabled, glassPalette.hostSurfaceMatch) {
                if (glassEnabled) outerScheme.copy(surface = glassPalette.hostSurfaceMatch) else outerScheme
            }

        Surface(
            modifier = surfaceModifier,
            shape = sheetShape,
            color = if (glassEnabled) Color.Transparent else colors.sheetBg,
            contentColor = colors.barText,
            tonalElevation = 0.dp,
            shadowElevation = if (glassEnabled) 0.dp else 11.dp,
        ) {
            // Single structural composition path for glass ON/OFF and high-contrast toggles so
            // sheet height, text input, and list scroll state remain intact across switches.
            CompositionLocalProvider(
                LocalSantiagoColors provides innerColors,
                LocalSheetExiting provides exiting,
            ) {
                MaterialTheme(
                    colorScheme = innerScheme,
                    typography = MaterialTheme.typography,
                    shapes = MaterialTheme.shapes,
                ) {
                    Column(if (wide && bottomReserve > 0.dp) Modifier.padding(bottom = bottomReserve) else Modifier) {
                        if (!wide) {
                            MapSheetHandle(
                                stops = t.stops,
                                fraction = t.fraction,
                                height = handleHeight,
                                colors = colors,
                                glassEnabled = glassEnabled,
                                glassPalette = glassPalette,
                                reducedMotion = reduced,
                                exiting = exiting,
                                interactionSource = handleInteraction,
                                drag = drag,
                                onAdjust = { if (activeTarget != null) adjustment(it) },
                            )
                        }
                        // The whole sheet is already sliding in on first entry. Later content
                        // changes settle in from one side, including Back to the first panel.
                        var entered by remember { mutableStateOf(false) }
                        SideEffect { entered = true }
                        key(t.panel, t.categoryPage?.category) {
                            val progress = remember { Animatable(if (!entered || reduced) 1f else 0f) }
                            LaunchedEffect(reduced) {
                                if (reduced) progress.snapTo(1f)
                                else if (progress.value != 1f) progress.animateTo(1f, SheetSwapSpring)
                            }
                            // Opening a category goes forward; leaving it for plain search goes back.
                            val back = t.panel == Panel.Results || (t.panel is Panel.Search && t.categoryPage == null)
                            content(
                                t,
                                Modifier.weight(1f).fillMaxWidth().graphicsLayer {
                                    val remaining = if (reduced) 0f else 1f - progress.value
                                    alpha = 1f - remaining * (1f - SHEET_SWAP_INK_FLOOR)
                                    val direction = if (back != isRtl) -1f else 1f
                                    translationX = direction * remaining * SHEET_SWAP_SHIFT.toPx()
                                },
                            )
                        }
                        if (!wide && bottomReserve > 0.dp) {
                            Spacer(Modifier.fillMaxWidth().height(bottomReserve).testTag(SHEET_BOTTOM_FILLER_TAG))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun MapSheetHandle(
    stops: SheetPositions,
    fraction: Float,
    height: Dp,
    colors: SantiagoColors,
    glassEnabled: Boolean,
    glassPalette: SheetGlassPalette,
    reducedMotion: Boolean,
    exiting: Boolean,
    interactionSource: MutableInteractionSource,
    drag: SheetDrag,
    onAdjust: (Float) -> Unit,
) {
    val pressed by interactionSource.collectIsPressedAsState()
    val focused by interactionSource.collectIsFocusedAsState()
    val engaged = !exiting && (pressed || drag.activelyDragging)

    val low = stops.isAtLow(fraction)
    val full = stops.isAtFull(fraction)
    val actionable = stops.hasMultipleStops && !exiting
    val label = tr(if (low) "Expand" else "Collapse")
    val collapsedState = tr("Collapsed")
    val expandedState = tr("Expanded")
    val expandTarget = stops.expandTargetFraction(fraction)
    val collapseTarget = stops.collapseTargetFraction(fraction)

    val pillSpec = tween<Dp>(durationMillis = if (reducedMotion) 0 else 150, easing = SantiagoMotion.EaseEasing)
    val pillWidthState =
        animateDpAsState(if (engaged && !reducedMotion) 46.dp else 40.dp, pillSpec, label = "sheetHandleWidth")
    val pillHeightState =
        animateDpAsState(if (engaged && !reducedMotion) 4.5.dp else 4.dp, pillSpec, label = "sheetHandleHeight")
    val pillColor =
        when {
            glassEnabled && engaged -> glassPalette.handleActiveColor
            glassEnabled -> glassPalette.handleRestColor
            colors.isDark && engaged -> Color(0xFF8E96A3)
            colors.isDark -> Color(0xFF666D78)
            engaged -> Color(0xFF5F6672)
            else -> Color(0xFF8B919C)
        }
    val showHalo = actionable && (engaged || focused)
    val haloColor =
        when {
            glassEnabled -> glassPalette.handleHaloColor
            colors.isDark -> Color(0x1AFFFFFF)
            else -> Color(0x121C1C1E)
        }

    val handleModifier =
        Modifier.fillMaxWidth()
            .height(height)
            .testTag(SHEET_HANDLE_TAG)
            .then(
                if (actionable) {
                    Modifier.semantics {
                            contentDescription = label
                            if (low) stateDescription = collapsedState else if (full) stateDescription = expandedState
                            expandTarget?.let { target ->
                                expand {
                                    onAdjust(target)
                                    true
                                }
                            }
                            collapseTarget?.let { target ->
                                collapse {
                                    onAdjust(target)
                                    true
                                }
                            }
                        }
                        .clickable(interactionSource = interactionSource, indication = null, role = Role.Button) {
                            onAdjust(stops.tapTargetFraction(fraction))
                        }
                } else {
                    Modifier
                },
            )

    Box(modifier = handleModifier, contentAlignment = Alignment.Center) {
        if (showHalo) {
            Box(Modifier.size(64.dp, (height - 6.dp).coerceAtLeast(12.dp)).background(haloColor, CircleShape))
        }
        Spacer(
            Modifier.size(46.dp, 5.dp).drawBehind {
                val w = pillWidthState.value.toPx()
                val h = pillHeightState.value.toPx()
                drawRoundRect(
                    color = pillColor,
                    topLeft = Offset((size.width - w) * 0.5f, (size.height - h) * 0.5f),
                    size = Size(w, h),
                    cornerRadius = CornerRadius(h * 0.5f, h * 0.5f),
                )
            },
        )
    }
}
