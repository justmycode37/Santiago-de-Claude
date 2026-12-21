package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.community.GlyphIcon
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.rememberCommunityLayers
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Exact 3 tabs of the web bottom bar (index.html lines 2442-2493, src/app/map-bar.ts). */
internal enum class MapBarTab(val index: Int, val label: String) {
    Satellite(0, "Satellite"),
    Maps(1, "Maps"),
    Settings(2, "Settings"),
}

internal sealed interface BarTapOutcome {
    data class SelectView(val satellite: Boolean, val closeSettings: Boolean = true) : BarTapOutcome
    data object OpenSettings : BarTapOutcome
    data class SetTopicsOpen(val open: Boolean) : BarTapOutcome
}

private enum class BarDragAxis { Pending, Across, Up, Ignore }

private const val HOLD_TOPICS_MS = 300L
private const val HOLD_HINT_MS = 320L

internal const val SETTINGS_PEEK_TAG = "settings-peek-surface"
internal const val BAR_SURFACE_TAG = "map-bar-surface"
internal const val BAR_CURSOR_TAG = "map-bar-cursor"
internal const val BAR_HINT_TAG = "map-bar-hint"
internal const val BAR_CURSOR_SETTLE_MS = 320
internal const val SETTINGS_SETTLE_TRANSFORM_MS = 250
internal const val SETTINGS_SETTLE_OPACITY_MS = 180
internal const val SETTINGS_PEEK_FADE_MULTIPLIER = 8f
internal val MAP_BAR_HEIGHT = 60.dp
// Matches the bottom margin applied to MapBottomBar in Santiago.kt (BarSpace = 60 + 10 + 8).
internal val MAP_BAR_BOTTOM_MARGIN = 10.dp

/** Maps a pointer X coordinate inside the 3-tab bar to a continuous 0..2 cursor index (src/app/map-bar.ts:133), mirrored in RTL. */
internal fun barDragPosition(pointerX: Float, barWidth: Float, rtl: Boolean = false): Float {
    if (barWidth <= 0f) return 1f
    val localX = if (rtl) barWidth - pointerX else pointerX
    val step = barWidth / 3f
    return (localX / step - 0.5f).coerceIn(0f, 2f)
}

/** Settings reveal progress (0..1) across the Maps..Settings half of the 3-tab bar (src/app/map-bar.ts:137). */
internal fun settingsRevealForPosition(position: Float): Float =
    (position - 1f).coerceIn(0f, 1f)

/** Fast initial fade matching `.map-bar .set-page.bar-preview { opacity: min(1, calc(var(--reveal) * 8)) }` (index.html:2071). */
internal fun settingsPeekAlpha(reveal: Float): Float =
    (reveal.coerceIn(0f, 1f) * SETTINGS_PEEK_FADE_MULTIPLIER).coerceIn(0f, 1f)

/** Horizontal offset in pixels for Settings reveal progress (0..1), sliding from the Settings edge (+width in LTR, -width in RTL). */
internal fun settingsHorizontalOffsetPx(slide: Float, widthPx: Float, rtl: Boolean): Float {
    if (widthPx <= 0f) return 0f
    val remaining = (1f - slide.coerceIn(0f, 1f)) * widthPx
    return if (rtl) -remaining else remaining
}

/**
 * Finger-following horizontal Settings preview and interruptible release settle controller
 * matching `src/app/map-bar.ts` (`revealSettings`, `settle`) and `index.html` (`.map-bar .set-page`).
 */
@Stable
internal class SettingsPeekState(
    initialOpen: Boolean = false,
) {
    var slide by mutableFloatStateOf(if (initialOpen) 1f else 0f)
        private set
    var alpha by mutableFloatStateOf(if (initialOpen) 1f else 0f)
        private set
    var peeking by mutableStateOf(false)
        private set
    var settling by mutableStateOf(false)
        private set

    private var settlingTarget: Boolean? = null
    private var slideJob: Job? = null
    private var alphaJob: Job? = null

    val active: Boolean
        get() = peeking || settling || slide > 0f

    private fun cancelJobs() {
        // Cancelling the last child on the UI thread can immediately resume the
        // join below. Retire its target first so it can't snap to an obsolete end.
        val oldSlide = slideJob
        val oldAlpha = alphaJob
        slideJob = null
        alphaJob = null
        settling = false
        settlingTarget = null
        oldSlide?.cancel()
        oldAlpha?.cancel()
    }

    fun preview(amount: Float, settingsOpen: Boolean) {
        val clamped = amount.coerceIn(0f, 1f)
        if (clamped == 0f && !settingsOpen && !peeking && !settling && slide == 0f) return
        cancelJobs()
        peeking = true
        slide = clamped
        alpha = settingsPeekAlpha(clamped)
    }

    fun snap(open: Boolean) {
        cancelJobs()
        peeking = false
        val target = if (open) 1f else 0f
        slide = target
        alpha = target
    }

    fun settleTo(
        open: Boolean,
        reducedMotion: Boolean,
        scope: CoroutineScope,
    ) {
        val target = if (open) 1f else 0f
        peeking = false
        if (reducedMotion || !scope.isActive || (slide == target && alpha == target)) {
            snap(open)
            return
        }
        if (settling && settlingTarget == open) return
        cancelJobs()
        settling = true
        settlingTarget = open
        val startSlide = slide
        val startAlpha = alpha
        val sJob = if (startSlide == target) {
            null
        } else {
            scope.launch {
                animate(
                    initialValue = startSlide,
                    targetValue = target,
                    animationSpec = tween(
                        durationMillis = SETTINGS_SETTLE_TRANSFORM_MS,
                        easing = ChromeSpringEasing,
                    ),
                ) { value, _ ->
                    slide = value
                }
            }
        }
        val aJob = if (startAlpha == target) {
            null
        } else {
            scope.launch {
                animate(
                    initialValue = startAlpha,
                    targetValue = target,
                    animationSpec = tween(
                        durationMillis = SETTINGS_SETTLE_OPACITY_MS,
                    ),
                ) { value, _ ->
                    alpha = value
                }
            }
        }
        slideJob = sJob
        alphaJob = aJob
        scope.launch {
            sJob?.join()
            aJob?.join()
            if (slideJob === sJob && alphaJob === aJob && settlingTarget == open) {
                slideJob = null
                alphaJob = null
                slide = target
                alpha = target
                settling = false
                settlingTarget = null
            }
        }
    }
}

@Composable
internal fun Modifier.settingsPeekSurface(
    peek: SettingsPeekState,
    alternative: Boolean,
    settingsCommittedOpen: Boolean,
    isCurrentTarget: Boolean,
    reducedMotion: Boolean,
): Modifier {
    val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val hideFromA11y = !settingsCommittedOpen || !isCurrentTarget
    val blockInput = hideFromA11y || (alternative && peek.peeking)
    return this
        .graphicsLayer {
            if (alternative) {
                val livePeek = peek.peeking
                val shownSlide = when {
                    livePeek -> peek.slide
                    reducedMotion -> if (settingsCommittedOpen) 1f else 0f
                    else -> peek.slide
                }
                val shownAlpha = when {
                    livePeek -> peek.alpha
                    reducedMotion -> if (settingsCommittedOpen) 1f else 0f
                    else -> peek.alpha
                }
                translationX = settingsHorizontalOffsetPx(shownSlide, size.width, isRtl)
                alpha = shownAlpha
            }
        }
        .testTag(SETTINGS_PEEK_TAG)
        .then(if (hideFromA11y) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)
        .then(
            if (blockInput) {
                Modifier.pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
                        }
                    }
                }
            } else {
                Modifier
            },
        )
}

internal fun barTabForState(satellite: Boolean, settingsOpen: Boolean): MapBarTab = when {
    settingsOpen -> MapBarTab.Settings
    satellite -> MapBarTab.Satellite
    else -> MapBarTab.Maps
}

/**
 * Single source of truth for the 3-tab bottom bar's sliding pill cursor (0..2).
 * Keeps drag tracking, tap animations, release settles, cancels and mid-settle
 * re-grabs on one animated value so releasing a drag never jumps back to the start tab.
 */
@Stable
internal class BarCursorState(
    initialPosition: Float = MapBarTab.Maps.index.toFloat(),
) {
    var position by mutableFloatStateOf(initialPosition.coerceIn(0f, 2f))
        private set
    var dragging by mutableStateOf(false)
        private set
    var settling by mutableStateOf(false)
        private set

    private var settlingTarget: Float? = null
    private var job: Job? = null

    private fun cancelJob() {
        val old = job
        job = null
        settling = false
        settlingTarget = null
        old?.cancel()
    }

    fun dragTo(target: Float) {
        cancelJob()
        dragging = true
        position = target.coerceIn(0f, 2f)
    }

    fun snap(target: Float) {
        cancelJob()
        dragging = false
        position = target.coerceIn(0f, 2f)
    }

    fun settleTo(
        target: Float,
        reducedMotion: Boolean,
        scope: CoroutineScope,
    ) {
        val clamped = target.coerceIn(0f, 2f)
        dragging = false
        if (reducedMotion || !scope.isActive || position == clamped) {
            snap(clamped)
            return
        }
        if (settling && settlingTarget == clamped) return
        cancelJob()
        settling = true
        settlingTarget = clamped
        val start = position
        var launched: Job? = null
        launched = scope.launch(start = CoroutineStart.LAZY) {
            try {
                animate(
                    initialValue = start,
                    targetValue = clamped,
                    animationSpec = tween(
                        durationMillis = BAR_CURSOR_SETTLE_MS,
                        easing = ChromeBarCursorEasing,
                    ),
                ) { value, _ ->
                    position = value
                }
            } finally {
                if (job === launched && settlingTarget == clamped) {
                    job = null
                    position = clamped
                    settling = false
                    settlingTarget = null
                }
            }
        }
        job = launched
        launched.start()
    }
}

internal fun barTargetTab(position: Float): MapBarTab = when (position.roundToInt().coerceIn(0, 2)) {
    0 -> MapBarTab.Satellite
    2 -> MapBarTab.Settings
    else -> MapBarTab.Maps
}

/** Pull progress (0..1) over 64dp vertical drag (src/app/map-bar.ts:95). */
internal fun barPullProgress(startY: Float, currentY: Float, pullRangePx: Float): Float {
    if (pullRangePx <= 0f) return 0f
    return ((startY - currentY) / pullRangePx).coerceIn(0f, 1f)
}

/** Exact web tap semantics from src/app/menu.ts (lines 87-97) and src/app/map-bar.ts (line 194). */
internal fun resolveBarTap(
    tapped: MapBarTab,
    satellite: Boolean,
    settingsOpen: Boolean,
    topicsOpen: Boolean,
): BarTapOutcome = when (tapped) {
    MapBarTab.Satellite -> {
        val currentIsSatellite = !settingsOpen && satellite
        BarTapOutcome.SelectView(satellite = !currentIsSatellite, closeSettings = true)
    }
    MapBarTab.Maps -> when {
        topicsOpen -> BarTapOutcome.SetTopicsOpen(false)
        settingsOpen || satellite -> BarTapOutcome.SelectView(satellite = false, closeSettings = true)
        else -> BarTapOutcome.SetTopicsOpen(true)
    }
    MapBarTab.Settings -> BarTapOutcome.OpenSettings
}

/**
 * Exact web experimental bottom bar (`body.map-bar`, index.html lines 263-374 & 2434-2493,
 * src/app/map-bar.ts, src/app/overlays.ts).
 *
 * Three equal tabs: Satellite, Maps (with pull-up/tap Map Layers popover), Settings.
 * Supports tap, horizontal drag-across with sliding pill cursor and floating hint tooltip,
 * 300ms hold or swipe-up on Maps to pull open Map Layers and aim/select a row on release.
 */
@Composable
internal fun MapBottomBar(
    model: Planner,
    modifier: Modifier = Modifier,
    overSheet: Boolean = false,
    settingsOpen: Boolean = model.panel == Panel.Settings,
    satelliteLoading: Boolean = false,
    topicsExpanded: Boolean? = null,
    onTopicsExpandedChange: ((Boolean) -> Unit)? = null,
    onPreviewMapView: ((Boolean?) -> Unit)? = null,
    onSettingsReveal: ((Float) -> Unit)? = null,
    onSettingsSettle: (() -> Unit)? = null,
    peekState: SettingsPeekState? = null,
    peekScope: CoroutineScope? = null,
    onCloseSettings: (() -> Unit)? = null,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
    val surfaceStyle = remember(palette, overSheet) { mapBarSurfaceStyle(palette, overSheet) }
    val surfaceAnimMs = if (reducedMotion) 0 else 180
    val barBg by animateColorAsState(surfaceStyle.containerColor, tween(surfaceAnimMs), label = "barBg")
    val cursorBg by animateColorAsState(surfaceStyle.cursorColor, tween(surfaceAnimMs), label = "barCursorBg")
    val barBorderColor by animateColorAsState(surfaceStyle.borderColor, tween(surfaceAnimMs), label = "barBorderColor")
    val barBorderWidth by animateDpAsState(surfaceStyle.borderWidth, tween(surfaceAnimMs), label = "barBorderWidth")
    val barShadowElevation by animateDpAsState(surfaceStyle.shadowElevation, tween(surfaceAnimMs), label = "barShadow")
    val barPalette = remember(palette, barBg, cursorBg) { palette.copy(barBg = barBg, rowBg = cursorBg) }
    val density = LocalDensity.current
    val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val scope = rememberCoroutineScope()

    val currentTab = barTabForState(model.satellite, settingsOpen)

    var localTopicsOpen by remember { mutableStateOf(false) }
    val topicsOpen = topicsExpanded ?: localTopicsOpen
    // The pointer handler lives across page changes. A pull from Settings must
    // notify the current page so the popover survives the return to the map.
    val latestOnTopicsExpandedChange by rememberUpdatedState(onTopicsExpandedChange)
    fun setTopicsOpen(open: Boolean) {
        localTopicsOpen = open
        latestOnTopicsExpandedChange?.invoke(open)
    }
    BackHandler(enabled = topicsOpen) { setTopicsOpen(false) }

    // Active drag / hold state
    var isDraggingAcross by remember { mutableStateOf(false) }
    var isPullingTopics by remember { mutableStateOf(false) }
    var pullProgress by remember { mutableFloatStateOf(0f) }
    val cursorState = remember { BarCursorState(currentTab.index.toFloat()) }
    var pressedTab by remember { mutableStateOf<MapBarTab?>(null) }
    var pressHeldHint by remember { mutableStateOf(false) }
    var aimedKey by remember { mutableStateOf<String?>(null) }

    // Bounds & actions for hold-and-slide aiming inside MapTopicsPopover
    var barBoundsInRoot by remember { mutableStateOf(Rect.Zero) }
    val topicBounds = remember { mutableStateMapOf<String, Rect>() }
    val topicActions = remember { mutableMapOf<String, () -> Unit>() }
    LaunchedEffect(topicsOpen, isPullingTopics) {
        if (!topicsOpen && !isPullingTopics) {
            topicBounds.clear()
            topicActions.clear()
        }
    }

    val latestSatellite by rememberUpdatedState(model.satellite)
    val latestSettingsOpen by rememberUpdatedState(settingsOpen)
    val latestTopicsOpen by rememberUpdatedState(topicsOpen)
    val latestCurrentTab by rememberUpdatedState(currentTab)
    val latestIsRtl by rememberUpdatedState(isRtl)
    val latestReducedMotion by rememberUpdatedState(reducedMotion)
    val latestOnPreviewMapView by rememberUpdatedState(onPreviewMapView)
    val latestOnSettingsReveal by rememberUpdatedState(onSettingsReveal)
    val latestOnSettingsSettle by rememberUpdatedState(onSettingsSettle)
    val latestPeekState by rememberUpdatedState(peekState)
    val latestPeekScope by rememberUpdatedState(peekScope)
    val latestOnCloseSettings by rememberUpdatedState(onCloseSettings)

    fun closeSettingsIfOpen() {
        val close = latestOnCloseSettings
        if (close != null) {
            close()
        } else if (model.panel == Panel.Settings) {
            model.back()
        }
    }

    fun applyOutcome(outcome: BarTapOutcome, currentSettingsOpen: Boolean): Boolean = when (outcome) {
        is BarTapOutcome.SelectView -> {
            setTopicsOpen(false)
            val nextOpen = if (outcome.closeSettings) {
                closeSettingsIfOpen()
                false
            } else {
                currentSettingsOpen
            }
            if (model.satellite != outcome.satellite) model.selectMap(outcome.satellite)
            nextOpen
        }
        BarTapOutcome.OpenSettings -> {
            setTopicsOpen(false)
            if (!currentSettingsOpen) model.push(Panel.Settings)
            true
        }
        is BarTapOutcome.SetTopicsOpen -> {
            setTopicsOpen(outcome.open)
            currentSettingsOpen
        }
    }

    fun handleTabTap(tab: MapBarTab) {
        val nextOpen = applyOutcome(resolveBarTap(tab, model.satellite, settingsOpen, topicsOpen), settingsOpen)
        val targetTab = barTabForState(model.satellite, nextOpen)
        cursorState.settleTo(target = targetTab.index.toFloat(), reducedMotion = reducedMotion, scope = scope)
        peekState?.settleTo(open = nextOpen, reducedMotion = reducedMotion, scope = peekScope ?: scope)
        onSettingsSettle?.invoke()
    }

    fun commitTarget(target: MapBarTab, currentSettingsOpen: Boolean): Boolean = when (target) {
        MapBarTab.Settings -> {
            setTopicsOpen(false)
            if (!currentSettingsOpen) model.push(Panel.Settings)
            true
        }
        MapBarTab.Satellite -> {
            setTopicsOpen(false)
            closeSettingsIfOpen()
            if (!model.satellite) model.selectMap(true)
            false
        }
        MapBarTab.Maps -> {
            setTopicsOpen(false)
            closeSettingsIfOpen()
            if (model.satellite) model.selectMap(false)
            false
        }
    }

    fun previewSettings(amount: Float) {
        val clamped = amount.coerceIn(0f, 1f)
        latestPeekState?.preview(clamped, settingsOpen = latestSettingsOpen)
        latestOnSettingsReveal?.invoke(clamped)
    }

    fun settleGesture(
        nextSettingsOpen: Boolean,
        targetTab: MapBarTab = barTabForState(model.satellite, nextSettingsOpen),
    ) {
        isDraggingAcross = false
        isPullingTopics = false
        pullProgress = 0f
        pressedTab = null
        pressHeldHint = false
        aimedKey = null
        cursorState.settleTo(
            target = targetTab.index.toFloat(),
            reducedMotion = latestReducedMotion,
            scope = scope,
        )
        latestOnPreviewMapView?.invoke(null)
        val state = latestPeekState
        state?.settleTo(
            open = nextSettingsOpen,
            reducedMotion = latestReducedMotion,
            scope = latestPeekScope ?: scope,
        )
        latestOnSettingsSettle?.invoke()
        if (state == null && latestOnSettingsSettle == null) {
            latestOnSettingsReveal?.invoke(0f)
        }
    }

    val restTargetTab = pressedTab ?: currentTab
    LaunchedEffect(restTargetTab, isDraggingAcross, reducedMotion) {
        if (!isDraggingAcross) {
            cursorState.settleTo(
                target = restTargetTab.index.toFloat(),
                reducedMotion = reducedMotion,
                scope = scope,
            )
        }
    }
    val cursorPos = cursorState.position
    val highlightedTab = if (isDraggingAcross) barTargetTab(cursorPos) else restTargetTab

    val cursorScaleX by animateFloatAsState(
        targetValue = if (isDraggingAcross && !reducedMotion) 1.09f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
        label = "cursorScaleX",
    )
    val cursorScaleY by animateFloatAsState(
        targetValue = if (isDraggingAcross && !reducedMotion) 1.04f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
        label = "cursorScaleY",
    )

    val showSatelliteStatus = satelliteLoading && highlightedTab == MapBarTab.Satellite
    val showHint = !showSatelliteStatus && (isDraggingAcross || (pressHeldHint && !topicsOpen && !isPullingTopics))
    val hintAlpha by animateFloatAsState(
        targetValue = if (showHint) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 120),
        label = "barHintAlpha",
    )
    val hintTranslateY by animateFloatAsState(
        targetValue = if (showHint || reducedMotion) 0f else with(density) { 4.dp.toPx() },
        animationSpec = tween(if (reducedMotion) 0 else 180, easing = ChromeSpringEasing),
        label = "barHintShift",
    )

    // Popover animation (tracks pullProgress directly while pulling; springs open/closed otherwise)
    val openTopicsAnim by animateFloatAsState(
        targetValue = if (topicsOpen) 1f else 0f,
        animationSpec = tween(if (reducedMotion) 0 else 220, easing = ChromeSpringEasing),
        label = "topicsOpen",
    )
    val topicsVisibility = when {
        isPullingTopics && !topicsOpen -> pullProgress
        else -> openTopicsAnim
    }

    val pullRangePx = with(density) { 64.dp.toPx() }
    val slopPx = with(density) { 8.dp.toPx() }
    val holdUpThresholdPx = with(density) { 14.dp.toPx() }
    val holdSideGuardPx = with(density) { 38.dp.toPx() }
    val holdDownGuardPx = with(density) { 20.dp.toPx() }

    Column(
        modifier = modifier.widthIn(max = 304.dp).fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Floating overlays above the bar: Map Layers popover, Satellite loading status, or Bar hint
        Box(
            modifier = Modifier.fillMaxWidth(),
            contentAlignment = Alignment.BottomCenter,
        ) {
            if (topicsVisibility > 0.005f || topicsOpen || isPullingTopics) {
                val shiftPx = if (reducedMotion) {
                    0f
                } else if (isPullingTopics && !topicsOpen) {
                    (1f - pullProgress) * with(density) { 24.dp.toPx() }
                } else {
                    (1f - openTopicsAnim) * with(density) { 10.dp.toPx() }
                }
                val scale = if (reducedMotion || (isPullingTopics && !topicsOpen)) {
                    1f
                } else {
                    0.96f + 0.04f * openTopicsAnim
                }
                MapTopicsPopover(
                    model = model,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    aimedKey = aimedKey,
                    onClose = { setTopicsOpen(false) },
                    onRegisterRow = { key, bounds, action ->
                        topicBounds[key] = bounds
                        topicActions[key] = action
                    },
                    modifier = Modifier
                        .padding(bottom = 10.dp)
                        .graphicsLayer {
                            alpha = topicsVisibility.coerceIn(0f, 1f)
                            translationY = shiftPx
                            scaleX = scale
                            scaleY = scale
                            transformOrigin = TransformOrigin(0.5f, 1f)
                        },
                )
            }

            if (showSatelliteStatus) {
                SatelliteLoadingChip(
                    palette = palette,
                    reducedMotion = reducedMotion,
                    modifier = Modifier.padding(bottom = 32.dp),
                )
            }

            if (hintAlpha > 0.01f) {
                BoxWithConstraints(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 6.dp),
                ) {
                    val widthPx = with(density) { maxWidth.toPx() }
                    val tabCenterPx = (cursorPos + 0.5f) * (widthPx / 3f)
                    val dir = if (isRtl) -1f else 1f
                    val hintOffsetX = ((tabCenterPx - widthPx / 2f) * dir).roundToInt()
                    Surface(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .offset { IntOffset(hintOffsetX, hintTranslateY.roundToInt()) }
                            .graphicsLayer { alpha = hintAlpha }
                            .testTag(BAR_HINT_TAG),
                        shape = RoundedCornerShape(20.dp),
                        color = palette.barText,
                        shadowElevation = 6.dp,
                    ) {
                        Text(
                            text = tr(highlightedTab.label),
                            color = palette.barBg,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        )
                    }
                }
            }
        }

        // The 3-tab floating pill bar (60dp height, 32dp corner radius)
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .height(MAP_BAR_HEIGHT)
                .testTag(BAR_SURFACE_TAG)
                .onGloballyPositioned { barBoundsInRoot = it.boundsInRoot() }
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val barWidth = size.width.toFloat().coerceAtLeast(1f)
                        val downPos = down.position
                        val startTab = barTargetTab(barDragPosition(downPos.x, barWidth, latestIsRtl))
                        var axis = BarDragAxis.Pending
                        var held = false
                        var pullTargetTopics = false
                        var lastLocalPos = downPos

                        pressedTab = startTab
                        cursorState.settleTo(
                            target = startTab.index.toFloat(),
                            reducedMotion = latestReducedMotion,
                            scope = scope,
                        )
                        if (startTab == MapBarTab.Satellite && latestCurrentTab != MapBarTab.Satellite) {
                            latestOnPreviewMapView?.invoke(true)
                        }

                        var holdJob: Job? = null
                        var hintJob: Job? = null
                        if (startTab == MapBarTab.Maps) {
                            holdJob = scope.launch {
                                delay(HOLD_TOPICS_MS)
                                if (axis == BarDragAxis.Pending) {
                                    held = true
                                    isPullingTopics = true
                                    pullProgress = 1f
                                    pullTargetTopics = true
                                    if (latestSettingsOpen) previewSettings(0f)
                                    val rootX = barBoundsInRoot.left + lastLocalPos.x
                                    val rootY = barBoundsInRoot.top + lastLocalPos.y
                                    aimedKey = topicBounds.entries.firstOrNull { (_, r) ->
                                        rootX in r.left..r.right && rootY in r.top..r.bottom
                                    }?.key
                                }
                            }
                        }
                        hintJob = scope.launch {
                            delay(HOLD_HINT_MS)
                            if (axis == BarDragAxis.Pending && !held && !latestTopicsOpen) {
                                pressHeldHint = true
                            }
                        }

                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                if (event.changes.any { it.id != down.id && it.pressed }) break
                                lastLocalPos = change.position
                                val dx = change.position.x - downPos.x
                                val dy = change.position.y - downPos.y

                                if (event.type == PointerEventType.Move) {
                                    if (held && axis != BarDragAxis.Up) {
                                        if (dy < -holdUpThresholdPx) {
                                            axis = BarDragAxis.Up
                                            isDraggingAcross = false
                                            latestOnPreviewMapView?.invoke(null)
                                            pressedTab = MapBarTab.Maps
                                            cursorState.settleTo(
                                                target = MapBarTab.Maps.index.toFloat(),
                                                reducedMotion = latestReducedMotion,
                                                scope = scope,
                                            )
                                        } else if (axis == BarDragAxis.Pending && abs(dx) < holdSideGuardPx && dy < holdDownGuardPx) {
                                            change.consume()
                                            continue
                                        }
                                    }
                                    if (axis == BarDragAxis.Pending && hypot(dx, dy) >= slopPx) {
                                        axis = when {
                                            abs(dx) > abs(dy) -> BarDragAxis.Across
                                            startTab == MapBarTab.Maps && dy < 0f -> BarDragAxis.Up
                                            else -> BarDragAxis.Ignore
                                        }
                                        if (axis != BarDragAxis.Up) holdJob?.cancel()
                                        hintJob?.cancel()
                                        pressHeldHint = false
                                        if (axis == BarDragAxis.Across) {
                                            aimedKey = null
                                            isPullingTopics = false
                                            isDraggingAcross = true
                                        }
                                        if (axis == BarDragAxis.Ignore) {
                                            latestOnPreviewMapView?.invoke(null)
                                        }
                                    }
                                    when (axis) {
                                        BarDragAxis.Up -> {
                                            change.consume()
                                            val pull = if (held) 1f else barPullProgress(downPos.y, change.position.y, pullRangePx)
                                            isPullingTopics = true
                                            pullProgress = pull
                                            pullTargetTopics = pull >= 0.5f
                                            previewSettings(if (latestSettingsOpen) 1f - pull else 0f)
                                            if (held) {
                                                val rootX = barBoundsInRoot.left + change.position.x
                                                val rootY = barBoundsInRoot.top + change.position.y
                                                aimedKey = topicBounds.entries.firstOrNull { (_, r) ->
                                                    rootX in r.left..r.right && rootY in r.top..r.bottom
                                                }?.key
                                            }
                                        }
                                        BarDragAxis.Across -> {
                                            change.consume()
                                            val pos = barDragPosition(change.position.x, barWidth, latestIsRtl)
                                            cursorState.dragTo(pos)
                                            val target = barTargetTab(pos)
                                            previewSettings(settingsRevealForPosition(pos))
                                            latestOnPreviewMapView?.invoke(
                                                when (target) {
                                                    MapBarTab.Satellite -> true
                                                    MapBarTab.Maps -> false
                                                    MapBarTab.Settings -> null
                                                },
                                            )
                                        }
                                        else -> Unit
                                    }
                                }

                                if (!change.pressed) {
                                    holdJob?.cancel()
                                    hintJob?.cancel()
                                    // Compose delivers ACTION_CANCEL as an already-consumed up.
                                    // Only a real finger-up can select the previewed tab.
                                    if (event.type == PointerEventType.Release && !change.isConsumed) {
                                        change.consume()
                                        when {
                                            held && axis != BarDragAxis.Across -> {
                                                val choice = aimedKey
                                                setTopicsOpen(false)
                                                if (choice != null) topicActions[choice]?.invoke()
                                                val stillSettings = latestSettingsOpen &&
                                                    (latestOnCloseSettings != null || model.panel == Panel.Settings)
                                                settleGesture(stillSettings)
                                            }
                                            axis == BarDragAxis.Across -> {
                                                val finalPos = barDragPosition(change.position.x, barWidth, latestIsRtl)
                                                cursorState.dragTo(finalPos)
                                                previewSettings(settingsRevealForPosition(finalPos))
                                                val committed = barTargetTab(finalPos)
                                                val nextOpen = commitTarget(committed, latestSettingsOpen)
                                                settleGesture(nextOpen, targetTab = committed)
                                            }
                                            axis == BarDragAxis.Up -> {
                                                val open = pullTargetTopics
                                                val nextOpen = if (open) {
                                                    closeSettingsIfOpen()
                                                    setTopicsOpen(true)
                                                    false
                                                } else {
                                                    setTopicsOpen(false)
                                                    latestSettingsOpen
                                                }
                                                settleGesture(nextOpen)
                                            }
                                            axis == BarDragAxis.Pending -> {
                                                val nextOpen = applyOutcome(
                                                    resolveBarTap(
                                                        tapped = startTab,
                                                        satellite = latestSatellite,
                                                        settingsOpen = latestSettingsOpen,
                                                        topicsOpen = latestTopicsOpen,
                                                    ),
                                                    latestSettingsOpen,
                                                )
                                                settleGesture(nextOpen)
                                            }
                                            else -> settleGesture(latestSettingsOpen, targetTab = latestCurrentTab)
                                        }
                                    } else {
                                        if (held) setTopicsOpen(false)
                                        settleGesture(latestSettingsOpen, targetTab = latestCurrentTab)
                                    }
                                    break
                                }
                            }
                        } finally {
                            holdJob?.cancel()
                            hintJob?.cancel()
                            if (isDraggingAcross || isPullingTopics || pressedTab != null) {
                                settleGesture(latestSettingsOpen, targetTab = latestCurrentTab)
                            }
                        }
                    }
                },
            shape = RoundedCornerShape(32.dp),
            color = barBg,
            border = BorderStroke(barBorderWidth, barBorderColor),
            shadowElevation = barShadowElevation,
        ) {
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val tabWidth = maxWidth / 3f

                // .bar-cursor: sliding pill background
                Box(
                    modifier = Modifier
                        .offset(x = tabWidth * cursorPos)
                        .width(tabWidth)
                        .fillMaxHeight()
                        .padding(horizontal = 10.dp, vertical = 7.dp)
                        .graphicsLayer {
                            scaleX = cursorScaleX
                            scaleY = cursorScaleY
                        }
                        .clip(RoundedCornerShape(26.dp))
                        .background(cursorBg)
                        .testTag(BAR_CURSOR_TAG),
                )

                // Exact 3 tabs: Satellite | Maps | Settings
                Row(Modifier.fillMaxSize()) {
                    // Tab 0: Satellite
                    BarTabSlot(
                        tab = MapBarTab.Satellite,
                        selected = highlightedTab == MapBarTab.Satellite,
                        pressed = pressedTab == MapBarTab.Satellite && !isDraggingAcross,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        stateDesc = if (!settingsOpen && model.satellite) tr("On") else tr("Off"),
                        onSemanticClick = { handleTabTap(MapBarTab.Satellite) },
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    ) { tint, isSel ->
                        Icon(
                            painter = painterResource(
                                if (isSel) R.drawable.chrome_satellite_selected else R.drawable.chrome_satellite,
                            ),
                            contentDescription = null,
                            modifier = Modifier.size(24.dp),
                            tint = tint,
                        )
                    }

                    // Tab 1: Maps (pin + rotating chevron)
                    BarTabSlot(
                        tab = MapBarTab.Maps,
                        selected = highlightedTab == MapBarTab.Maps,
                        pressed = pressedTab == MapBarTab.Maps && !isDraggingAcross,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        stateDesc = if (topicsOpen) tr("Map layers") else null,
                        onSemanticClick = { handleTabTap(MapBarTab.Maps) },
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    ) { tint, isSel ->
                        MapsPinIcon(
                            selected = isSel,
                            chevronFlipped = topicsOpen || isPullingTopics,
                            tint = tint,
                            palette = barPalette,
                            reducedMotion = reducedMotion,
                        )
                    }

                    // Tab 2: Settings
                    BarTabSlot(
                        tab = MapBarTab.Settings,
                        selected = highlightedTab == MapBarTab.Settings,
                        pressed = pressedTab == MapBarTab.Settings && !isDraggingAcross,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        stateDesc = null,
                        onSemanticClick = { handleTabTap(MapBarTab.Settings) },
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    ) { tint, _ ->
                        Icon(
                            painter = painterResource(R.drawable.chrome_settings_bar),
                            contentDescription = null,
                            modifier = Modifier.size(24.dp),
                            tint = tint,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun BarTabSlot(
    tab: MapBarTab,
    selected: Boolean,
    pressed: Boolean,
    palette: ChromePalette,
    reducedMotion: Boolean,
    stateDesc: String?,
    onSemanticClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: @Composable (tint: Color, selected: Boolean) -> Unit,
) {
    val tint by animateColorAsState(
        targetValue = if (selected) palette.barText else palette.barSecondary,
        animationSpec = tween(if (reducedMotion) 0 else 140),
        label = "barTabTint",
    )
    val iconScale by animateFloatAsState(
        targetValue = if (pressed && !reducedMotion) 0.92f else 1f,
        animationSpec = tween(if (reducedMotion) 0 else 200, easing = ChromeSpringEasing),
        label = "barTabScale",
    )
    val label = tr(tab.label)
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(30.dp))
            .semantics {
                // Pressing the active map or settings control still opens its
                // layers or closes the page. Selected tabs lose TalkBack's click.
                role = Role.Button
                contentDescription = label
                this.selected = selected
                if (stateDesc != null) stateDescription = stateDesc
                onClick(label = label) {
                    onSemanticClick()
                    true
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.graphicsLayer {
                scaleX = iconScale
                scaleY = iconScale
            },
            contentAlignment = Alignment.Center,
        ) {
            icon(tint, selected)
        }
    }
}

/** Animated 2x2 tile status pill matching `.satellite-status` (index.html lines 324-340, 2435-2438). */
@Composable
private fun SatelliteLoadingChip(
    palette: ChromePalette,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier,
) {
    val offsetsMs = remember { intArrayOf(0, 300, 450, 750) }
    val infinite = if (!reducedMotion) rememberInfiniteTransition(label = "satTiles") else null
    val alphas = offsetsMs.mapIndexed { idx, offset ->
        if (infinite == null) {
            1f
        } else {
            val a by infinite.animateFloat(
                initialValue = 0.32f,
                targetValue = 1f,
                animationSpec = infiniteRepeatable(
                    animation = tween(600),
                    repeatMode = RepeatMode.Reverse,
                    initialStartOffset = StartOffset(offset),
                ),
                label = "satTile$idx",
            )
            a
        }
    }

    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(20.dp),
        color = palette.barText,
        shadowElevation = 6.dp,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Box(Modifier.size(6.dp).alpha(alphas[0]).clip(RoundedCornerShape(1.5.dp)).background(palette.barBg))
                    Box(Modifier.size(6.dp).alpha(alphas[1]).clip(RoundedCornerShape(1.5.dp)).background(palette.barBg))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Box(Modifier.size(6.dp).alpha(alphas[2]).clip(RoundedCornerShape(1.5.dp)).background(palette.barBg))
                    Box(Modifier.size(6.dp).alpha(alphas[3]).clip(RoundedCornerShape(1.5.dp)).background(palette.barBg))
                }
            }
            Text(
                text = tr("Loading satellite imagery…"),
                color = palette.barBg,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * Map Layers popover (`#mapTopics`, index.html lines 343-369 & 2463-2469, src/app/overlays.ts).
 * Mirrors the exact web switches: master Events/Places toggle (when add-on enabled),
 * Live vehicles, 3D stations when tilted (when add-on enabled), Buildings in 3D,
 * plus individual community layer switches while master overlay toggle is on.
 */
@Composable
internal fun MapTopicsPopover(
    model: Planner,
    palette: ChromePalette,
    reducedMotion: Boolean,
    aimedKey: String?,
    onClose: () -> Unit,
    onRegisterRow: (key: String, bounds: Rect, action: () -> Unit) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val settings = model.settings
    val prefs = settings.prefs
    val addons = settings.addons
    val eventsEnabled = addons["events"] == true
    val placesEnabled = addons["places"] == true
    val station3dEnabled = addons["station-3d"] == true
    val overlayLabel = chromeOverlayLabel(eventsEnabled, placesEnabled)

    val layers = rememberCommunityLayers(context)

    val screenHeight = LocalConfiguration.current.screenHeightDp.dp
    val maxPopoverHeight = minOf(430.dp, screenHeight * 0.55f)

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .heightIn(max = maxPopoverHeight),
        shape = RoundedCornerShape(25.dp),
        color = palette.barBg,
        border = BorderStroke(0.5.dp, palette.hair),
        shadowElevation = 6.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 6.dp, end = 6.dp, top = 4.dp, bottom = 8.dp),
        ) {
            // .topic-head
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 12.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = tr("Map layers"),
                    color = palette.barText,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).semantics { heading() },
                )
                val openTerrain = {
                    onClose()
                    model.openTerrain()
                }
                TerrainViewAction(
                    palette,
                    modifier = Modifier
                        .clip(CircleShape)
                        .then(
                            if (aimedKey == "terrain") {
                                Modifier.background(palette.rowBg)
                                    .border(1.5.dp, palette.accentInk, CircleShape)
                            } else Modifier,
                        )
                        .onGloballyPositioned { onRegisterRow("terrain", it.boundsInRoot(), openTerrain) },
                    onClick = openTerrain,
                )
                val addonsAimed = aimedKey == "manage-addons"
                val openAddons = {
                    onClose()
                    model.push(Panel.Addons)
                }
                val addonsDesc = tr("Add-ons")
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .then(
                            if (addonsAimed) {
                                Modifier
                                    .background(palette.rowBg)
                                    .border(1.5.dp, palette.accentInk, CircleShape)
                            } else Modifier,
                        )
                        .onGloballyPositioned { onRegisterRow("manage-addons", it.boundsInRoot(), openAddons) }
                        .clickable(role = Role.Button, onClick = openAddons)
                        .semantics { contentDescription = addonsDesc },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        painter = painterResource(R.drawable.chrome_addons),
                        contentDescription = null,
                        modifier = Modifier.size(21.dp),
                        tint = if (addonsAimed) palette.accentInk else palette.barSecondary,
                    )
                }
            }

            // .topic-list
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .verticalScroll(rememberScrollState()),
            ) {
                if (overlayLabel != null) {
                    val toggleMaster = { settings.toggleOverlays(!settings.overlays) }
                    TopicSwitchRow(
                        rowKey = "master-overlays",
                        label = tr(overlayLabel),
                        checked = settings.overlays,
                        aimed = aimedKey == "master-overlays",
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onToggle = toggleMaster,
                        onRegister = onRegisterRow,
                        icon = {
                            TopicIconTile(palette.rose) {
                                Icon(
                                    painter = painterResource(R.drawable.chrome_events),
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                    tint = Color.White,
                                )
                            }
                        },
                    )
                }

                val toggleVehicles = { settings.update(prefs.copy(liveVehicles = !prefs.liveVehicles)) }
                TopicSwitchRow(
                    rowKey = "live-vehicles",
                    label = tr("Live vehicles"),
                    checked = prefs.liveVehicles,
                    aimed = aimedKey == "live-vehicles",
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onToggle = toggleVehicles,
                    onRegister = onRegisterRow,
                    icon = {
                        TopicIconTile(palette.navy) {
                            Icon(
                                painter = painterResource(R.drawable.chrome_topic_vehicles),
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                                tint = Color.White,
                            )
                        }
                    },
                )

                if (station3dEnabled) {
                    val toggleStations3d = { settings.update(prefs.copy(stations3dMap = !prefs.stations3dMap)) }
                    TopicSwitchRow(
                        rowKey = "stations-3d",
                        label = tr("3D stations when tilted"),
                        checked = prefs.stations3dMap,
                        aimed = aimedKey == "stations-3d",
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onToggle = toggleStations3d,
                        onRegister = onRegisterRow,
                        icon = {
                            TopicIconTile(palette.navy) {
                                Icon(
                                    painter = painterResource(R.drawable.chrome_topic_stations3d),
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                    tint = Color.White,
                                )
                            }
                        },
                    )
                }

                val toggleBuildings3d = { settings.update(prefs.copy(buildings3d = !prefs.buildings3d)) }
                TopicSwitchRow(
                    rowKey = "buildings-3d",
                    label = tr("Buildings in 3D"),
                    checked = prefs.buildings3d,
                    aimed = aimedKey == "buildings-3d",
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onToggle = toggleBuildings3d,
                    onRegister = onRegisterRow,
                    icon = {
                        TopicIconTile(palette.navy) {
                            Icon(
                                painter = painterResource(R.drawable.chrome_topic_buildings3d),
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                                tint = Color.White,
                            )
                        }
                    },
                )

                // Individual community overlay layers when master overlays switch is enabled (src/app/overlays.ts:97)
                if (settings.overlays && (eventsEnabled || placesEnabled)) {
                    for (group in PlaceCatalog.groups) {
                        val available = if (group.key == "events") eventsEnabled else placesEnabled
                        if (!available) continue
                        val checked = group.key in layers.on
                        val title = if (group.key == "events") tr("Events on the map") else tr(group.label)
                        val rowKey = "layer-${group.key}"
                        val toggleLayer: () -> Unit = { settings.toggleCommunityLayer(context, group.key) }
                        val (fillArgb, inkArgb) = PlaceCatalog.colors[group.color] ?: (0xFF344D77L to 0xFFFFFFFFL)
                        val glyph = PlaceCatalog.glyphs[group.glyph].orEmpty()
                        TopicSwitchRow(
                            rowKey = rowKey,
                            label = title,
                            checked = checked,
                            aimed = aimedKey == rowKey,
                            palette = palette,
                            reducedMotion = reducedMotion,
                            onToggle = toggleLayer,
                            onRegister = onRegisterRow,
                            icon = {
                                TopicIconTile(Color(fillArgb)) {
                                    if (glyph.isNotEmpty()) {
                                        GlyphIcon(glyph, Color(inkArgb), Modifier.size(18.dp))
                                    }
                                }
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun TopicSwitchRow(
    rowKey: String,
    label: String,
    checked: Boolean,
    aimed: Boolean,
    palette: ChromePalette,
    reducedMotion: Boolean,
    onToggle: () -> Unit,
    onRegister: (key: String, bounds: Rect, action: () -> Unit) -> Unit,
    icon: @Composable () -> Unit,
) {
    val status = if (checked) tr("On") else tr("Off")
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .clip(RoundedCornerShape(17.dp))
            .then(
                if (aimed) {
                    Modifier
                        .background(palette.rowBg)
                        .border(1.5.dp, palette.accentInk, RoundedCornerShape(17.dp))
                } else Modifier,
            )
            .onGloballyPositioned { onRegister(rowKey, it.boundsInRoot(), onToggle) }
            .clickable(role = Role.Switch, onClick = onToggle)
            .semantics(mergeDescendants = true) {
                selected = checked
                stateDescription = status
            }
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        icon()
        Text(
            text = label,
            color = if (aimed) palette.accentInk else palette.barText,
            fontSize = 15.sp,
            lineHeight = 19.sp,
            fontWeight = FontWeight.Normal,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(2.dp))
        ChromeSwitch(checked = checked, palette = palette, reducedMotion = reducedMotion)
    }
}
