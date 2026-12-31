package app.omniroute.santiago.ui

import androidx.compose.animation.*
import androidx.compose.animation.core.Animatable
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
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import app.omniroute.santiago.Panel
import app.omniroute.santiago.search.CategoryPage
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

private const val STANDARD_HANDLE_HEIGHT_DP = 26f
private const val COMPACT_HANDLE_HEIGHT_DP = 20f
private const val COMPACT_FULL_THRESHOLD_DP = 180f

internal fun sheetHandleHeightDp(stops: SheetPositions): Float =
    if (!stops.hasMultipleStops && stops.full < COMPACT_FULL_THRESHOLD_DP) COMPACT_HANDLE_HEIGHT_DP
    else STANDARD_HANDLE_HEIGHT_DP

internal data class SheetTarget(
    val panel: Panel,
    val fraction: Float,
    val stops: SheetPositions,
    val side: Dp,
    val bottom: Dp,
    val categoryPage: CategoryPage? = null,
)

@Composable
internal fun BoxScope.MapSheet(
    target: SheetTarget?,
    onAdjust: (Float) -> Unit,
    pinDrag: PinDragController? = null,
    content: @Composable (SheetTarget, Modifier) -> Unit,
) {
    // Avoid creating SheetBoundsPublisher and AnimatedContent transition machinery on the bare home map.
    // Remembering initiallyNull preserves the enter slide when the first sheet opens.
    val initiallyNull = remember { target == null }
    var mounted by remember { mutableStateOf(target != null) }
    if (target != null && !mounted) mounted = true
    if (!mounted) return

    val reduced = rememberReducedMotion()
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
                .testTag(SHEET_SURFACE_TAG)
                .then(if (exiting) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)
                .onGloballyPositioned { coords ->
                    if (activeTarget != null) pinDrag?.updateSheetBounds(coords.boundsInRoot())
                }

        Surface(
            modifier = surfaceModifier,
            shape = sheetShape,
            color = colors.sheetBg,
            contentColor = colors.barText,
            tonalElevation = 0.dp,
            shadowElevation = 11.dp,
        ) {
            CompositionLocalProvider(LocalSheetExiting provides exiting) {
                Column(if (wide && bottomReserve > 0.dp) Modifier.padding(bottom = bottomReserve) else Modifier) {
                    if (!wide) {
                        MapSheetHandle(
                            stops = t.stops,
                            fraction = t.fraction,
                            height = handleHeight,
                            colors = colors,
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

@Composable
private fun MapSheetHandle(
    stops: SheetPositions,
    fraction: Float,
    height: Dp,
    colors: SantiagoColors,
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
            colors.isDark && engaged -> Color(0xFF8E96A3)
            colors.isDark -> Color(0xFF666D78)
            engaged -> Color(0xFF5F6672)
            else -> Color(0xFF8B919C)
        }
    val showHalo = actionable && (engaged || focused)
    val haloColor = if (colors.isDark) Color(0x1AFFFFFF) else Color(0x121C1C1E)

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
