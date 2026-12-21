package app.omniroute.santiago.ui

import androidx.compose.animation.*
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import app.omniroute.santiago.Panel
import app.omniroute.santiago.search.CategoryPage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The time and weather chips can wrap onto a second line. At the middle stop, leave
 * space for both pin heads, the credits and the route between them. Shorter displays
 * still need room for a scrollable timeline and the Start row. All lengths are dp.
 */
internal fun journeyMiddleFraction(available: Float, peek: Float, plannerBottom: Float): Float {
    if (available <= 0f) return .5f
    val timeline = maxOf(240f, peek + 61f)
    val mid = maxOf(timeline, available - plannerBottom - 156f)
    return minOf(.5f, mid / available)
}

/** Same three resting positions as the journey sheet on the web. All lengths here are dp. */
internal class SheetPositions(available: Float, peek: Float, middle: Float, inset: Float) {
    val full = (available - inset).coerceAtLeast(68f).coerceAtMost(available)
    val low = peek.coerceAtMost(full)
    val mid = (available * middle).coerceIn(low, full).takeIf {
        it - low >= 60f && full - it >= 60f
    }
    private val stops = listOfNotNull(low, mid, full).distinct()

    fun height(fraction: Float): Float = when {
        fraction <= .18f -> low
        fraction >= .80f -> full
        else -> mid ?: full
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

    fun elastic(height: Float): Float = when {
        height > full -> full + 2f * sqrt(height - full)
        height < low -> (low + .35f * (height - low)).coerceAtLeast(48f)
        else -> height
    }
}

/** Only the layout of the sheet reads the transient height. The map receives the final inset once. */
@Stable
private class SheetDrag(
    private val stops: SheetPositions,
    private val density: Float,
    private val scope: CoroutineScope,
    private val reduced: Boolean,
    initialFraction: Float,
    private val commit: (Float) -> Unit,
) : NestedScrollConnection {
    private var origin = initialFraction
    private var height by mutableFloatStateOf(stops.height(origin))
    private var raw: Float? = null
    private var animation: Job? = null

    val pixels get() = (height * density).roundToInt()

    fun set(fraction: Float) {
        origin = fraction
        raw = null
        animation?.cancel()
        val destination = stops.height(fraction)
        if (height == destination || reduced) height = destination
        else animation = scope.launch {
            animate(height, destination, animationSpec = tween(260, easing = SantiagoMotion.EaseEasing)) { h, _ ->
                height = h
            }
        }
    }

    private fun change(dy: Float, elastic: Boolean): Float {
        val old = raw ?: height
        val next = old - dy / density
        val limited = if (elastic) next else next.coerceIn(stops.low, stops.full)
        if (limited == old) return 0f
        animation?.cancel()
        raw = limited
        height = if (elastic) stops.elastic(limited) else limited
        return (old - limited) * density
    }

    fun drag(dy: Float) { change(dy, elastic = true) }

    fun finish(velocity: Float) {
        if (raw == null) return
        val fraction = stops.settle(origin, height, velocity / density)
        if (stops.height(origin) == stops.height(fraction)) set(origin)
        else {
            raw = null
            commit(fraction)
        }
    }

    // The list takes over at full height. Pulling down scrolls it back to the first row
    // before handing the unused part of that same gesture to the sheet.
    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset =
        if (source == NestedScrollSource.UserInput && available.y < 0 && height < stops.full)
            Offset(0f, change(available.y, elastic = false)) else Offset.Zero

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset =
        if (source == NestedScrollSource.UserInput && available.y > 0 && height > stops.low)
            Offset(0f, change(available.y, elastic = false)) else Offset.Zero

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (raw == null) return Velocity.Zero
        val release = height == stops.full && available.y < 0f
        finish(available.y)
        return if (release) Velocity.Zero else Velocity(0f, available.y)
    }
}

internal const val SHEET_SURFACE_TAG = "map-sheet-surface"
internal const val SHEET_BOTTOM_FILLER_TAG = "map-sheet-bottom-filler"

internal data class SheetTarget(val panel: Panel, val fraction: Float, val stops: SheetPositions,
                                val side: Dp, val bottom: Dp, val categoryPage: CategoryPage? = null)

@Composable
internal fun BoxScope.MapSheet(
    target: SheetTarget?,
    onAdjust: (Float) -> Unit,
    pinDrag: PinDragController? = null,
    content: @Composable (SheetTarget, Modifier) -> Unit,
) {
    val reduced = isReducedMotion
    val side = target != null && target.side > 0.dp
    // Keep the exiting content attached until its last frame, without keeping another
    // board, pin lookup or live journey running when switching between sheets.
    AnimatedContent(target, modifier = Modifier.align(Alignment.BottomStart),
        contentKey = { it != null }, contentAlignment = Alignment.BottomStart, transitionSpec = {
            val enter = when {
                reduced || targetState == null -> EnterTransition.None
                side -> slideInHorizontally(tween(260, easing = SantiagoMotion.SpringEasing)) { -it }
                targetState?.panel is Panel.Search || targetState?.panel is Panel.Info ->
                    slideInVertically(tween(280, easing = SantiagoMotion.EaseEasing)) { (it * .4f).roundToInt() } +
                        fadeIn(tween(200, easing = SantiagoMotion.EaseEasing))
                else -> slideInVertically(tween(260, easing = SantiagoMotion.EaseEasing)) { it }
            }
            val exit = when {
                reduced || initialState == null -> ExitTransition.None
                (initialState?.side ?: 0.dp) > 0.dp ->
                    slideOutHorizontally(tween(190, easing = SantiagoMotion.EaseEasing)) { -it }
                else -> slideOutVertically(tween(200, easing = SantiagoMotion.EaseEasing)) { it }
            }
            (enter togetherWith exit).using(null)
        }, label = "Map sheet") { t ->
        if (t == null) return@AnimatedContent
        val adjustment by rememberUpdatedState(onAdjust)
        val scope = rememberCoroutineScope()
        val density = LocalDensity.current.density
        val drag = remember(t.stops, density, reduced) {
            SheetDrag(t.stops, density, scope, reduced, t.fraction) { adjustment(it) }
        }
        LaunchedEffect(drag, t.fraction, t.panel) { drag.set(t.fraction) }
        val state = rememberDraggableState { drag.drag(it) }
        val wide = t.side > 0.dp
        val bottomReserve = t.bottom.coerceAtLeast(0.dp)
        // Extend the sheet surface behind the floating bottom bar and bottom safe-area inset
        // so the map never peeks through below the action bar while keeping content above it.
        val frame = if (wide) Modifier.padding(bottom = bottomReserve).width(t.side).fillMaxHeight()
            else Modifier.fillMaxWidth().layout { measurable, constraints ->
                val reservePx = bottomReserve.roundToPx()
                val h = constraints.constrainHeight(drag.pixels + reservePx)
                val child = measurable.measure(constraints.copy(minHeight = h, maxHeight = h))
                layout(child.width, h) { child.place(0, 0) }
            }.nestedScroll(drag).draggable(state, Orientation.Vertical, onDragStopped = { drag.finish(it) })
        val colors = santiagoColors
        DisposableEffect(pinDrag) { onDispose { pinDrag?.updateSheetBounds(null) } }
        Surface(frame.testTag(SHEET_SURFACE_TAG).onGloballyPositioned { pinDrag?.updateSheetBounds(it.boundsInRoot()) },
            shape = if (wide) RoundedCornerShape(topEnd = 24.dp, bottomEnd = 24.dp)
            else RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
            color = colors.sheetBg, shadowElevation = 11.dp) {
            Column {
                if (!wide) {
                    val low = t.fraction <= .18f
                    val label = tr(if (low) "Expand" else "Collapse")
                    Box(Modifier.fillMaxWidth().height(26.dp).semantics {
                        contentDescription = label
                        if (t.fraction < .8f) expand { adjustment(.97f); true }
                        if (!low) collapse { adjustment(.12f); true }
                    }.clickable(role = Role.Button) { adjustment(if (low) .5f else .12f) },
                        contentAlignment = Alignment.Center) {
                        Box(Modifier.size(40.dp, 4.dp).background(
                            if (colors.isDark) Color(0xFF666D78) else Color(0xFF8B919C), CircleShape))
                    }
                }
                // The whole sheet is already sliding in on first entry. Later content
                // changes animate in both directions, including Back to the first panel.
                var entered by remember { mutableStateOf(false) }
                SideEffect { entered = true }
                key(t.panel, t.categoryPage?.category) {
                    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
                    val progress = remember(reduced) { Animatable(if (!entered || reduced) 1f else 0f) }
                    LaunchedEffect(progress) { if (progress.value != 1f) progress.animateTo(1f,
                        tween(205, easing = SantiagoMotion.EaseEasing)) }
                    content(t, Modifier.weight(1f).fillMaxWidth().graphicsLayer {
                        alpha = progress.value
                        val back = t.panel == Panel.Results || t.panel is Panel.Search
                        val direction = if (back != rtl) -1f else 1f
                        translationX = direction * (1f - progress.value) * 20 * density
                    })
                }
                if (!wide && bottomReserve > 0.dp) {
                    Spacer(Modifier.fillMaxWidth().height(bottomReserve).testTag(SHEET_BOTTOM_FILLER_TAG))
                }
            }
        }
    }
}
