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
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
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
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.community.GlyphIcon
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.rememberCommunityLayers
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Exact 3 tabs of the web bottom bar (index.html lines 2442-2493, apps/web/src/app/map-bar.ts). */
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

private const val HOLD_TOPICS_MS = 300L
private const val HOLD_HINT_MS = 320L

internal const val SETTINGS_PEEK_TAG = "settings-peek-surface"
internal const val BAR_SURFACE_TAG = "map-bar-surface"
internal const val BAR_CURSOR_TAG = "map-bar-cursor"
internal const val BAR_HINT_TAG = "map-bar-hint"
internal const val BAR_SATELLITE_ICON_TAG = "map-bar-satellite-icon"
internal const val TOPICS_POPOVER_TAG = "map-topics-popover"
internal const val TOPICS_LIST_TAG = "map-topics-list"
internal const val TOPICS_SCROLL_CUE_TAG = "map-topics-scroll-cue"
internal const val BAR_CURSOR_SETTLE_MS = 320
internal const val SETTINGS_SETTLE_TRANSFORM_MS = 250
internal const val SETTINGS_PEEK_FADE_MULTIPLIER = 8f
internal val MAP_BAR_HEIGHT = 60.dp
// Matches the bottom margin applied to MapBottomBar in Santiago.kt (BarSpace = 60 + 10 + 8).
internal val MAP_BAR_BOTTOM_MARGIN = 10.dp
internal val TOPIC_ROW_MIN_HEIGHT = 50.dp
private val TOPICS_HEADER_HEIGHT = 48.dp
private val TOPICS_CHROME_PADDING_TOP = 4.dp
private val TOPICS_CHROME_PADDING_BOTTOM = 8.dp
private val TOPICS_CHROME_PADDING_BOTTOM_WITH_CUE = 4.dp
private val TOPICS_SCROLL_CUE_HEIGHT = 18.dp

/**
 * Snaps the Map layers scroll viewport to an exact multiple of [TOPIC_ROW_MIN_HEIGHT] (minimum 2 rows) within the
 * screen budget so default-scale opens show clean whole rows without a half-sliced row/switch at the bottom edge.
 */
internal fun topicsPopoverMaxListHeight(
    screenHeight: Dp,
    reserveScrollCue: Boolean = true,
): Dp {
    val rawCap = minOf(452.dp, screenHeight * 0.56f)
    val chrome =
        TOPICS_CHROME_PADDING_TOP +
            TOPICS_HEADER_HEIGHT +
            (if (reserveScrollCue) TOPICS_SCROLL_CUE_HEIGHT + TOPICS_CHROME_PADDING_BOTTOM_WITH_CUE
            else TOPICS_CHROME_PADDING_BOTTOM)
    val available = (rawCap - chrome).coerceAtLeast(TOPIC_ROW_MIN_HEIGHT * 2)
    val wholeRows = (available.value / TOPIC_ROW_MIN_HEIGHT.value).toInt().coerceAtLeast(2)
    return TOPIC_ROW_MIN_HEIGHT * wholeRows
}

/**
 * Maps a pointer X coordinate inside the 3-tab bar to a continuous 0..2 cursor index (apps/web/src/app/map-bar.ts:133),
 * mirrored in RTL.
 */
internal fun barDragPosition(pointerX: Float, barWidth: Float, rtl: Boolean = false): Float {
    if (barWidth <= 0f) return 1f
    val localX = if (rtl) barWidth - pointerX else pointerX
    val step = barWidth / 3f
    return (localX / step - 0.5f).coerceIn(0f, 2f)
}

/**
 * Settings reveal progress (0..1) across the Maps..Settings half of the 3-tab bar (apps/web/src/app/map-bar.ts:137).
 */
internal fun settingsRevealForPosition(position: Float): Float = (position - 1f).coerceIn(0f, 1f)

/**
 * Fast initial fade matching `.map-bar .set-page.bar-preview { opacity: min(1, calc(var(--reveal) * 8)) }`
 * (index.html:2071).
 */
internal fun settingsPeekAlpha(reveal: Float): Float =
    (reveal.coerceIn(0f, 1f) * SETTINGS_PEEK_FADE_MULTIPLIER).coerceIn(0f, 1f)

/**
 * Horizontal offset in pixels for Settings reveal progress (0..1), sliding from the Settings edge (+width in LTR,
 * -width in RTL). Whole pixels: between two, the page's edge would leave a column half page and half map, and the bar
 * above it a darker one.
 */
internal fun settingsHorizontalOffsetPx(slide: Float, widthPx: Float, rtl: Boolean): Float {
    if (widthPx <= 0f) return 0f
    val remaining = ((1f - slide.coerceIn(0f, 1f)) * widthPx).roundToInt().toFloat()
    return if (rtl) -remaining else remaining
}

/** How far Settings is in (0..1), as `settingsPeekSurface` places it. Without a [peek] it is either there or not. */
internal fun settingsShownSlide(settingsOpen: Boolean, peek: SettingsPeekState?, reducedMotion: Boolean): Float =
    when {
        // Without motion only a finger moves the page. Otherwise it is committed or gone, whatever the slide says.
        peek == null || reducedMotion && !peek.peeking -> if (settingsOpen) 1f else 0f
        else -> peek.slide
    }

/**
 * Finger-following horizontal Settings preview and interruptible release settle controller matching
 * `apps/web/src/app/map-bar.ts` (`revealSettings`, `settle`) and `index.html` (`.map-bar .set-page`).
 *
 * [slide] is the only moving value; the fade is derived from it, so grabbing the page while it is still settling
 * changes neither its place nor its opacity.
 */
@Stable
internal class SettingsPeekState(
    initialOpen: Boolean = false,
) {
    var slide by mutableFloatStateOf(if (initialOpen) 1f else 0f)
        private set

    var peeking by mutableStateOf(false)
        private set

    var settling by mutableStateOf(false)
        private set

    val alpha: Float
        get() = settingsPeekAlpha(slide)

    /**
     * How much of Settings is showing right now, 0..1. Continuous through drag, release, tap, Back and interruptions.
     * Read it in a layout or draw phase, or through derivedStateOf.
     */
    val reveal: Float
        get() = slide

    private var settlingTarget: Boolean? = null
    private var job: Job? = null
    private val grabOffset = GrabOffset()
    private var fingerAmount = 0f

    val active: Boolean
        get() = peeking || settling || slide > 0f

    private fun cancelJobs() {
        // Retire the settle before cancelling it, so it can't snap to its obsolete end.
        val old = job
        job = null
        settling = false
        settlingTarget = null
        old?.cancel()
    }

    /**
     * A finger takes hold of the page at [amount]. The page stays where it is and glides to the finger while [preview]
     * keeps following it.
     */
    fun grab(amount: Float, reducedMotion: Boolean, scope: CoroutineScope) {
        fingerAmount = amount.coerceIn(0f, 1f)
        grabOffset.start(slide - fingerAmount, reducedMotion, scope) {
            slide = (fingerAmount + grabOffset.value).coerceIn(0f, 1f)
        }
    }

    fun preview(amount: Float, settingsOpen: Boolean) {
        val clamped = amount.coerceIn(0f, 1f)
        if (clamped == 0f && !settingsOpen && !peeking && !settling && slide == 0f) return
        cancelJobs()
        peeking = true
        fingerAmount = clamped
        slide = (clamped + grabOffset.value).coerceIn(0f, 1f)
    }

    fun snap(open: Boolean) {
        cancelJobs()
        grabOffset.clear()
        peeking = false
        slide = if (open) 1f else 0f
    }

    fun settleTo(
        open: Boolean,
        reducedMotion: Boolean,
        scope: CoroutineScope,
    ) {
        val target = if (open) 1f else 0f
        grabOffset.clear()
        peeking = false
        if (reducedMotion || !scope.isActive || slide == target) {
            snap(open)
            return
        }
        if (settling && settlingTarget == open) return
        cancelJobs()
        settling = true
        settlingTarget = open
        val start = slide
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    animate(
                        initialValue = start,
                        targetValue = target,
                        animationSpec =
                            tween(
                                durationMillis = SETTINGS_SETTLE_TRANSFORM_MS,
                                easing = ChromeSpringEasing,
                            ),
                    ) { value, _ ->
                        slide = value
                    }
                } finally {
                    if (job === launched) {
                        job = null
                        slide = target
                        settling = false
                        settlingTarget = null
                    }
                }
            }
        job = launched
        launched.start()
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
    return this.graphicsLayer {
            if (alternative) {
                val shownSlide = settingsShownSlide(settingsCommittedOpen, peek, reducedMotion)
                translationX = settingsHorizontalOffsetPx(shownSlide, size.width, isRtl)
                alpha = settingsPeekAlpha(shownSlide)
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

internal fun barTabForState(satellite: Boolean, settingsOpen: Boolean): MapBarTab =
    when {
        settingsOpen -> MapBarTab.Settings
        satellite -> MapBarTab.Satellite
        else -> MapBarTab.Maps
    }

/**
 * Single source of truth for the 3-tab bottom bar's sliding pill cursor (0..2). Keeps drag tracking, tap animations,
 * release settles, cancels and mid-settle re-grabs on one animated value so releasing a drag never jumps back to the
 * start tab.
 */
@Stable
internal class BarCursorState(
    initialPosition: Float = MapBarTab.Maps.index.toFloat(),
) {
    var position by mutableFloatStateOf(initialPosition.coerceIn(0f, 2f))
        private set

    var targetValue by mutableFloatStateOf(initialPosition.coerceIn(0f, 2f))
        private set

    var dragging by mutableStateOf(false)
        private set

    var settling by mutableStateOf(false)
        private set

    private var settlingTarget: Float? = null
    private var job: Job? = null
    private val grabOffset = GrabOffset()

    private fun cancelJob() {
        val old = job
        job = null
        settling = false
        settlingTarget = null
        old?.cancel()
    }

    /** A finger takes hold at [target]. The pill glides over from wherever it is, even mid-settle. */
    fun grab(target: Float, reducedMotion: Boolean, scope: CoroutineScope) {
        val from = position
        cancelJob()
        dragging = true
        targetValue = target.coerceIn(0f, 2f)
        grabOffset.start(from - targetValue, reducedMotion, scope) {
            position = (targetValue + grabOffset.value).coerceIn(0f, 2f)
        }
    }

    fun dragTo(target: Float) {
        cancelJob()
        dragging = true
        targetValue = target.coerceIn(0f, 2f)
        position = (targetValue + grabOffset.value).coerceIn(0f, 2f)
    }

    fun snap(target: Float) {
        cancelJob()
        grabOffset.clear()
        dragging = false
        val clamped = target.coerceIn(0f, 2f)
        position = clamped
        targetValue = clamped
    }

    fun settleTo(
        target: Float,
        reducedMotion: Boolean,
        scope: CoroutineScope,
    ) {
        val clamped = target.coerceIn(0f, 2f)
        dragging = false
        grabOffset.clear()
        if (reducedMotion || !scope.isActive || position == clamped) {
            snap(clamped)
            return
        }
        if (settling && settlingTarget == clamped) return
        cancelJob()
        settling = true
        settlingTarget = clamped
        targetValue = clamped
        val start = position
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    animate(
                        initialValue = start,
                        targetValue = clamped,
                        animationSpec =
                            tween(
                                durationMillis = BAR_CURSOR_SETTLE_MS,
                                easing = ChromeSpringEasing,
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

internal fun barTargetTab(position: Float): MapBarTab =
    when (position.roundToInt().coerceIn(0, 2)) {
        0 -> MapBarTab.Satellite
        2 -> MapBarTab.Settings
        else -> MapBarTab.Maps
    }

/** Pull progress (0..1) over 64dp vertical drag (apps/web/src/app/map-bar.ts:95). */
internal fun barPullProgress(startY: Float, currentY: Float, pullRangePx: Float): Float {
    if (pullRangePx <= 0f) return 0f
    return ((startY - currentY) / pullRangePx).coerceIn(0f, 1f)
}

/** Exact web tap semantics from src/app/menu.ts (lines 87-97) and apps/web/src/app/map-bar.ts (line 194). */
internal fun resolveBarTap(
    tapped: MapBarTab,
    satellite: Boolean,
    settingsOpen: Boolean,
    topicsOpen: Boolean,
): BarTapOutcome =
    when (tapped) {
        MapBarTab.Satellite -> {
            val currentIsSatellite = !settingsOpen && satellite
            BarTapOutcome.SelectView(satellite = !currentIsSatellite, closeSettings = true)
        }
        MapBarTab.Maps ->
            when {
                topicsOpen -> BarTapOutcome.SetTopicsOpen(false)
                settingsOpen || satellite -> BarTapOutcome.SelectView(satellite = false, closeSettings = true)
                else -> BarTapOutcome.SetTopicsOpen(true)
            }
        MapBarTab.Settings -> BarTapOutcome.OpenSettings
    }

/**
 * Exact web experimental bottom bar (`body.map-bar`, index.html lines 263-374 & 2434-2493, apps/web/src/app/map-bar.ts,
 * apps/web/src/app/overlays.ts).
 *
 * Three equal tabs: Satellite, Maps (with pull-up/tap Map Layers popover), Settings. Supports tap, horizontal
 * drag-across with sliding pill cursor and floating hint tooltip, 300ms hold or swipe-up on Maps to pull open Map
 * Layers and aim/select a row on release. A drag that reaches Maps from either side can turn upward into the same pull
 * without lifting.
 *
 * [overSheet] gives the bar the look it has over a sheet.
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
    onTopicsOverlayVisibleChange: ((Boolean) -> Unit)? = null,
    onPreviewMapView: ((Boolean?) -> Unit)? = null,
    onSettingsReveal: ((Float) -> Unit)? = null,
    onSettingsSettle: (() -> Unit)? = null,
    peekState: SettingsPeekState? = null,
    peekScope: CoroutineScope? = null,
    onCloseSettings: (() -> Unit)? = null,
) {
    val palette = chromePalette()
    val reducedMotion = rememberReducedMotion()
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
    // The Map layers panel has one position for finger, release, hold, tap and cancel alike.
    val layersPanel = remember { LayersPanelState(initialOpen = topicsOpen) }
    var gesturesEnded by remember { mutableIntStateOf(0) }
    val cursorState = remember { BarCursorState(currentTab.index.toFloat()) }
    var pressedTab by remember { mutableStateOf<MapBarTab?>(null) }
    var pressHeldHint by remember { mutableStateOf(false) }
    var aimedKey by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(reducedMotion) {
        if (reducedMotion && !isDraggingAcross) cursorState.snap((pressedTab ?: currentTab).index.toFloat())
    }

    // Bounds & actions for hold-and-slide aiming inside MapTopicsPopover
    var barBoundsInRoot by remember { mutableStateOf(Rect.Zero) }
    // Read only inside pointerInput hit-testing: a plain map avoids SnapshotStateMap writes on every row layout pass.
    val topicBounds = remember { HashMap<String, Rect>() }
    val topicActions = remember { mutableMapOf<String, () -> Unit>() }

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
    val viewPreview = remember { MapViewPreview(scope) { latestOnPreviewMapView?.invoke(it) } }

    fun closeSettingsIfOpen() {
        val close = latestOnCloseSettings
        if (close != null) {
            close()
        } else if (model.panel == Panel.Settings) {
            model.back()
        }
    }

    fun applyOutcome(outcome: BarTapOutcome, currentSettingsOpen: Boolean): Boolean =
        when (outcome) {
            is BarTapOutcome.SelectView -> {
                setTopicsOpen(false)
                val nextOpen =
                    if (outcome.closeSettings) {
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
        cursorState.settleTo(
            target = targetTab.index.toFloat(),
            reducedMotion = reducedMotion,
            scope = scope,
        )
        peekState?.settleTo(open = nextOpen, reducedMotion = reducedMotion, scope = peekScope ?: scope)
        onSettingsSettle?.invoke()
    }

    fun commitTarget(target: MapBarTab, currentSettingsOpen: Boolean): Boolean =
        when (target) {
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
        layersOpen: Boolean = latestTopicsOpen,
        layersVelocity: Float = 0f,
    ) {
        isDraggingAcross = false
        if (layersPanel.tracking) {
            layersPanel.settleTo(layersOpen, latestReducedMotion, scope, layersVelocity)
        }
        gesturesEnded++
        pressedTab = null
        pressHeldHint = false
        aimedKey = null
        cursorState.settleTo(
            target = targetTab.index.toFloat(),
            reducedMotion = latestReducedMotion,
            scope = scope,
        )
        viewPreview.clear()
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
    // Derive discrete tab selection so sliding frames stay in layout/draw phases instead of recomposing.
    val highlightedTab by
        remember(isDraggingAcross, restTargetTab) {
            derivedStateOf {
                if (isDraggingAcross) barTargetTab(cursorState.position) else restTargetTab
            }
        }

    val cursorScaleXState: State<Float> =
        if (!reducedMotion) {
            animateFloatAsState(
                targetValue = if (isDraggingAcross) 1.09f else 1f,
                animationSpec = tween(200, easing = ChromeSpringEasing),
                label = "cursorScaleX",
            )
        } else {
            remember { mutableFloatStateOf(1f) }
        }
    val cursorScaleYState: State<Float> =
        if (!reducedMotion) {
            animateFloatAsState(
                targetValue = if (isDraggingAcross) 1.04f else 1f,
                animationSpec = tween(200, easing = ChromeSpringEasing),
                label = "cursorScaleY",
            )
        } else {
            remember { mutableFloatStateOf(1f) }
        }

    val showSatelliteStatus = satelliteLoading && highlightedTab == MapBarTab.Satellite
    val showHint = !showSatelliteStatus && (isDraggingAcross || (pressHeldHint && !topicsOpen && !layersPanel.tracking))
    val latestShowHint by rememberUpdatedState(showHint)
    val hintAlphaState =
        animateFloatAsState(
            targetValue = if (showHint) 1f else 0f,
            animationSpec = tween(if (reducedMotion) 0 else 120),
            label = "barHintAlpha",
        )
    val hintTranslateYState =
        animateFloatAsState(
            targetValue = if (showHint || reducedMotion) 0f else with(density) { 4.dp.toPx() },
            animationSpec = tween(if (reducedMotion) 0 else 180, easing = ChromeSpringEasing),
            label = "barHintShift",
        )
    val showHintNode by remember {
        derivedStateOf { latestShowHint || hintAlphaState.value > 0.01f }
    }

    // Taps, Back and outside dismissals move the panel here. After a release this only confirms where
    // the panel is already heading; `gesturesEnded` covers a host that declined the change.
    LaunchedEffect(topicsOpen, reducedMotion, gesturesEnded) {
        if (!layersPanel.tracking) layersPanel.settleTo(topicsOpen, reducedMotion, scope)
    }
    val topicsVisible by
        remember(topicsOpen, layersPanel) {
            derivedStateOf { topicsOpen || layersPanel.visible }
        }
    val chevronFlipped by
        remember(topicsOpen, layersPanel) {
            derivedStateOf { if (layersPanel.tracking) layersPanel.progress >= 0.5f else topicsOpen }
        }
    val latestOnTopicsOverlayVisibleChange by rememberUpdatedState(onTopicsOverlayVisibleChange)
    LaunchedEffect(topicsVisible) {
        latestOnTopicsOverlayVisibleChange?.invoke(topicsVisible)
        // A closing panel can still be caught and aimed at, so its rows count until it is gone.
        if (!topicsVisible) {
            topicBounds.clear()
            topicActions.clear()
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            latestOnTopicsOverlayVisibleChange?.invoke(false)
        }
    }
    val topicsShiftPx = with(density) { 24.dp.toPx() }

    Column(
        modifier = modifier.widthIn(max = 304.dp).fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Floating overlays above the bar: Map Layers popover, Satellite loading status, or Bar hint
        Box(
            modifier = Modifier.fillMaxWidth(),
            contentAlignment = Alignment.BottomCenter,
        ) {
            if (topicsVisible) {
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
                    modifier =
                        Modifier.padding(bottom = 10.dp).graphicsLayer {
                            val progress = layersPanel.progress
                            alpha = progress
                            translationY = if (latestReducedMotion) 0f else layersPanelShift(progress, topicsShiftPx)
                            val s = if (latestReducedMotion) 1f else layersPanelScale(progress)
                            scaleX = s
                            scaleY = s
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

            if (showHintNode) {
                Box(
                    modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
                ) {
                    Surface(
                        modifier =
                            Modifier.layout { measurable, constraints ->
                                    val containerWidth = constraints.maxWidth.toFloat()
                                    val placeable = measurable.measure(constraints.copy(minWidth = 0, minHeight = 0))
                                    layout(constraints.maxWidth, placeable.height) {
                                        val tabCenterPx = (cursorState.position + 0.5f) * (containerWidth / 3f)
                                        val x = (tabCenterPx - placeable.width / 2f).roundToInt()
                                        placeable.placeRelative(x, hintTranslateYState.value.roundToInt())
                                    }
                                }
                                .graphicsLayer { alpha = hintAlphaState.value.coerceIn(0f, 1f) }
                                .testTag(BAR_HINT_TAG),
                        shape = RoundedCornerShape(20.dp),
                        color = palette.barText,
                        contentColor = palette.barBg,
                        tonalElevation = 0.dp,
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

        val gestureModifier =
            Modifier.onGloballyPositioned { barBoundsInRoot = it.boundsInRoot() }
                .pointerInput(Unit) {
                    val metrics = BarGestureMetrics(this.density)
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val barWidth = size.width.toFloat().coerceAtLeast(1f)
                        val tracker =
                            BarGestureTracker(metrics, down.position.x, down.position.y, barWidth, latestIsRtl)
                        val startTab = tracker.startTab
                        val layersOpenAtStart = latestTopicsOpen
                        val velocityTracker = VelocityTracker().apply { addPointerInputChange(down) }
                        var lastLocalPos = down.position
                        var pull: BarPull? = null

                        pressedTab = startTab
                        cursorState.settleTo(
                            target = startTab.index.toFloat(),
                            reducedMotion = latestReducedMotion,
                            scope = scope,
                        )
                        if (startTab == MapBarTab.Satellite) {
                            viewPreview.over(
                                satellite = true,
                                committed = latestSatellite,
                                at = barDragPosition(down.position.x, barWidth, latestIsRtl),
                            )
                        }

                        fun rowAt(position: Offset): String? {
                            val rootX = barBoundsInRoot.left + position.x
                            val rootY = barBoundsInRoot.top + position.y
                            return topicBounds.entries
                                .firstOrNull { (_, r) ->
                                    rootX in r.left..r.right && rootY in r.top..r.bottom
                                }
                                ?.key
                        }

                        // While the panel rises, Settings leaves from wherever it is, in step with it.
                        var pullStartReveal = 0f
                        var pullBase = 0f
                        fun linkSettingsToPanel() {
                            val state = latestPeekState
                            pullBase = layersPanel.progress
                            pullStartReveal = state?.slide ?: if (latestSettingsOpen) 1f else 0f
                            if (pullStartReveal > 0f) {
                                state?.grab(pullStartReveal, latestReducedMotion, latestPeekScope ?: scope)
                            }
                        }
                        fun previewSettingsBehindPanel(progress: Float) {
                            if (pullStartReveal <= 0f) return
                            previewSettings(settingsRevealDuringPull(pullStartReveal, pullBase, progress))
                        }

                        fun beginHeldPanel() {
                            linkSettingsToPanel()
                            previewSettingsBehindPanel(pullBase)
                            layersPanel.holdOpen(latestReducedMotion, scope, ::previewSettingsBehindPanel)
                        }

                        // The finger's place along the bar, continuous from where it took hold.
                        fun acrossX(x: Float): Float =
                            tracker.originX +
                                absorbDragSlop(x - tracker.originX, tracker.originSlop, metrics.slopCatchUp)

                        var holdJob: Job? = null
                        if (startTab == MapBarTab.Maps) {
                            holdJob = scope.launch {
                                delay(HOLD_TOPICS_MS)
                                if (tracker.axis == BarDragAxis.Pending) {
                                    tracker.hold()
                                    beginHeldPanel()
                                    aimedKey = rowAt(lastLocalPos)
                                }
                            }
                        }
                        val hintJob = scope.launch {
                            delay(HOLD_HINT_MS)
                            if (tracker.axis == BarDragAxis.Pending && !tracker.held && !latestTopicsOpen) {
                                pressHeldHint = true
                            }
                        }

                        fun takeHold(axis: BarDragAxis) {
                            holdJob?.cancel()
                            hintJob.cancel()
                            pressHeldHint = false
                            when (axis) {
                                BarDragAxis.Up -> {
                                    isDraggingAcross = false
                                    // After a drag into Maps the map stays in view; the release selects it.
                                    if (tracker.crossed && !tracker.held) {
                                        viewPreview.choose(satellite = false, committed = latestSatellite)
                                    } else {
                                        viewPreview.clear()
                                    }
                                    pressedTab = MapBarTab.Maps
                                    cursorState.settleTo(
                                        target = MapBarTab.Maps.index.toFloat(),
                                        reducedMotion = latestReducedMotion,
                                        scope = scope,
                                    )
                                    if (tracker.held) {
                                        if (!layersPanel.tracking) beginHeldPanel()
                                    } else {
                                        linkSettingsToPanel()
                                        pull =
                                            BarPull(layersPanel.progress, tracker.originY, tracker.originSlop, metrics)
                                    }
                                }
                                BarDragAxis.Across -> {
                                    aimedKey = null
                                    pull = null
                                    if (layersPanel.tracking) {
                                        layersPanel.settleTo(latestTopicsOpen, latestReducedMotion, scope)
                                    }
                                    isDraggingAcross = true
                                    val start = barDragPosition(tracker.originX, barWidth, latestIsRtl)
                                    cursorState.grab(start, latestReducedMotion, scope)
                                    latestPeekState?.grab(
                                        settingsRevealForPosition(start),
                                        latestReducedMotion,
                                        latestPeekScope ?: scope,
                                    )
                                }
                                else -> viewPreview.clear()
                            }
                        }

                        fun follow(position: Offset) {
                            val before = tracker.axis
                            val axis = tracker.moveTo(position.x, position.y, panelShowing = layersPanel.visible)
                            if (axis != before) takeHold(axis)
                            if (axis == BarDragAxis.Up) pull?.moveTo(position.y)
                        }

                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                if (event.changes.any { it.id != down.id && it.pressed }) break
                                lastLocalPos = change.position
                                velocityTracker.addPointerInputChange(change)

                                if (event.type == PointerEventType.Move) {
                                    // Batched samples matter for a quick turn: at 60 Hz the corner lies between frames.
                                    change.historical.forEach { follow(it.position) }
                                    follow(change.position)
                                    when (tracker.axis) {
                                        BarDragAxis.Up -> {
                                            change.consume()
                                            val activePull = pull
                                            if (activePull != null) {
                                                layersPanel.dragTo(activePull.progress)
                                                previewSettingsBehindPanel(activePull.progress)
                                            } else {
                                                aimedKey = rowAt(change.position)
                                            }
                                        }
                                        BarDragAxis.Across -> {
                                            change.consume()
                                            val x = acrossX(change.position.x)
                                            val pos = barDragPosition(x, barWidth, latestIsRtl)
                                            cursorState.dragTo(pos)
                                            val reveal = settingsRevealForPosition(pos)
                                            previewSettings(reveal)
                                            viewPreview.over(
                                                satellite =
                                                    when (barTargetTab(pos)) {
                                                        MapBarTab.Satellite -> true
                                                        MapBarTab.Maps -> false
                                                        MapBarTab.Settings -> latestSatellite
                                                    },
                                                committed = latestSatellite,
                                                at = pos,
                                                passing = reveal > PASSING_MAPS_REVEAL,
                                            )
                                        }
                                        BarDragAxis.Pending -> if (tracker.held) change.consume()
                                        BarDragAxis.Ignore -> Unit
                                    }
                                }

                                if (!change.pressed) {
                                    holdJob?.cancel()
                                    hintJob.cancel()
                                    // Compose delivers ACTION_CANCEL as an already-consumed up.
                                    // Only a real finger-up can select the previewed tab.
                                    if (event.type == PointerEventType.Release && !change.isConsumed) {
                                        change.consume()
                                        val activePull = pull
                                        when {
                                            tracker.held && tracker.axis != BarDragAxis.Across -> {
                                                val choice =
                                                    if (tracker.axis == BarDragAxis.Up) rowAt(change.position) else null
                                                val pulledOpen = tracker.heldPullOpens(change.position.y)
                                                // Jitter under a resting thumb must not close a panel that was open.
                                                val onlyJiggled =
                                                    layersOpenAtStart &&
                                                        tracker.axis == BarDragAxis.Pending &&
                                                        tracker.maxTravel >= metrics.slop
                                                val open = choice == null && (pulledOpen || onlyJiggled)
                                                if (open && pulledOpen) closeSettingsIfOpen()
                                                setTopicsOpen(open)
                                                if (choice != null) topicActions[choice]?.invoke()
                                                val stillSettings =
                                                    !(open && pulledOpen) &&
                                                        latestSettingsOpen &&
                                                        (latestOnCloseSettings != null || model.panel == Panel.Settings)
                                                settleGesture(
                                                    stillSettings,
                                                    layersOpen = open,
                                                )
                                            }
                                            tracker.axis == BarDragAxis.Across -> {
                                                val finalPos =
                                                    barDragPosition(acrossX(change.position.x), barWidth, latestIsRtl)
                                                cursorState.dragTo(finalPos)
                                                previewSettings(settingsRevealForPosition(finalPos))
                                                val committed = barTargetTab(finalPos)
                                                val cameBack =
                                                    committed == latestCurrentTab ||
                                                        committed == MapBarTab.Maps && startTab == MapBarTab.Maps
                                                if (layersOpenAtStart && latestTopicsOpen && cameBack) {
                                                    // Nothing was chosen, so an open panel stays as it was.
                                                    settleGesture(
                                                        latestSettingsOpen,
                                                        targetTab = latestCurrentTab,
                                                    )
                                                } else {
                                                    val nextOpen = commitTarget(committed, latestSettingsOpen)
                                                    settleGesture(
                                                        nextOpen,
                                                        targetTab = committed,
                                                        layersOpen = false,
                                                    )
                                                }
                                            }
                                            activePull != null -> {
                                                val upward = -velocityTracker.calculateVelocity().y
                                                val open =
                                                    barPullOpens(activePull.progress, upward, metrics.flickVelocity)
                                                val nextOpen =
                                                    when {
                                                        open -> {
                                                            closeSettingsIfOpen()
                                                            setTopicsOpen(true)
                                                            if (tracker.crossed && model.satellite)
                                                                model.selectMap(false)
                                                            false
                                                        }
                                                        // The finger slid here from another tab and let go on Maps.
                                                        tracker.crossed ->
                                                            commitTarget(MapBarTab.Maps, latestSettingsOpen)
                                                        else -> {
                                                            setTopicsOpen(false)
                                                            latestSettingsOpen
                                                        }
                                                    }
                                                settleGesture(
                                                    nextOpen,
                                                    layersOpen = open,
                                                    layersVelocity = upward / metrics.pullRange,
                                                )
                                            }
                                            tracker.axis == BarDragAxis.Pending -> {
                                                val nextOpen =
                                                    applyOutcome(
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
                                            else ->
                                                settleGesture(
                                                    latestSettingsOpen,
                                                    targetTab = latestCurrentTab,
                                                )
                                        }
                                    } else {
                                        settleGesture(latestSettingsOpen, targetTab = latestCurrentTab)
                                    }
                                    break
                                }
                            }
                        } finally {
                            holdJob?.cancel()
                            hintJob.cancel()
                            if (isDraggingAcross || layersPanel.tracking || pressedTab != null) {
                                settleGesture(latestSettingsOpen, targetTab = latestCurrentTab)
                            }
                        }
                    }
                }

        // The 3-tab floating pill bar (60dp height, 32dp corner radius)
        BarPillSurface(
            palette = palette,
            overSheet = overSheet,
            reducedMotion = reducedMotion,
            gestureModifier = gestureModifier,
        ) { barPalette ->
            Box(Modifier.fillMaxSize()) {
                // .bar-cursor: the pill that slides to the chosen tab.
                Box(
                    Modifier.layout { measurable, constraints ->
                            val tabWidthPx = constraints.maxWidth / 3f
                            val w = tabWidthPx.roundToInt().coerceAtLeast(0)
                            val placeable = measurable.measure(constraints.copy(minWidth = w, maxWidth = w))
                            layout(placeable.width, placeable.height) {
                                placeable.placeRelative((tabWidthPx * cursorState.position).roundToInt(), 0)
                            }
                        }
                        .fillMaxHeight()
                        .padding(horizontal = 10.dp, vertical = 7.dp)
                        .graphicsLayer {
                            scaleX = cursorScaleXState.value
                            scaleY = cursorScaleYState.value
                        }
                        .testTag(BAR_CURSOR_TAG)
                        .clip(RoundedCornerShape(26.dp))
                        .background(barPalette.rowBg),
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
                    ) { tintProvider, isSel ->
                        SatelliteTabIcon(
                            selected = isSel,
                            tintProvider = tintProvider,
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
                    ) { tintProvider, isSel ->
                        MapsPinIcon(
                            selected = isSel,
                            chevronFlipped = chevronFlipped,
                            tintProvider = tintProvider,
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
                    ) { tintProvider, _ ->
                        val settingsPainter = painterResource(R.drawable.chrome_settings_bar)
                        Spacer(
                            modifier =
                                Modifier.size(24.dp).drawBehind {
                                    with(settingsPainter) {
                                        draw(size, colorFilter = ColorFilter.tint(tintProvider()))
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
private fun BarPillSurface(
    palette: ChromePalette,
    overSheet: Boolean,
    reducedMotion: Boolean,
    gestureModifier: Modifier,
    content: @Composable (barPalette: ChromePalette) -> Unit,
) {
    val surfaceStyle = remember(palette, overSheet) { mapBarSurfaceStyle(palette, overSheet) }
    val surfaceAnimMs = if (reducedMotion) 0 else 180
    val barBg by animateColorAsState(surfaceStyle.containerColor, tween(surfaceAnimMs), label = "barBg")
    val cursorBg by animateColorAsState(surfaceStyle.cursorColor, tween(surfaceAnimMs), label = "barCursorBg")
    val barBorderColor by animateColorAsState(surfaceStyle.borderColor, tween(surfaceAnimMs), label = "barBorderColor")
    val barBorderWidth by animateDpAsState(surfaceStyle.borderWidth, tween(surfaceAnimMs), label = "barBorderWidth")
    val barShadowElevation by animateDpAsState(surfaceStyle.shadowElevation, tween(surfaceAnimMs), label = "barShadow")
    val barPalette = remember(palette, barBg, cursorBg) { palette.copy(barBg = barBg, rowBg = cursorBg) }
    Surface(
        modifier = Modifier.fillMaxWidth().height(MAP_BAR_HEIGHT).testTag(BAR_SURFACE_TAG).then(gestureModifier),
        shape = RoundedCornerShape(32.dp),
        color = barBg,
        border = BorderStroke(barBorderWidth, barBorderColor),
        shadowElevation = barShadowElevation,
    ) {
        content(barPalette)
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
    icon: @Composable (tintProvider: () -> Color, selected: Boolean) -> Unit,
) {
    val tintState =
        animateColorAsState(
            targetValue = if (selected) palette.barText else palette.barSecondary,
            animationSpec = tween(if (reducedMotion) 0 else 140),
            label = "barTabTint",
        )
    val tintProvider = remember(tintState) { { tintState.value } }
    val pressProgressState =
        animateFloatAsState(
            targetValue = if (pressed && !reducedMotion) 1f else 0f,
            animationSpec = if (reducedMotion) tween(0) else tween(200, easing = ChromeSpringEasing),
            label = "barTabScale",
        )
    val label = tr(tab.label)
    Box(
        modifier =
            modifier
                .clip(RoundedCornerShape(30.dp))
                .barTabKeyboard(ring = palette.barText, onPress = onSemanticClick)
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
            modifier =
                Modifier.graphicsLayer {
                    val s = if (reducedMotion) 1f else 1f - 0.08f * pressProgressState.value
                    scaleX = s
                    scaleY = s
                },
            contentAlignment = Alignment.Center,
        ) {
            icon(tintProvider, selected)
        }
    }
}

private val SatelliteStroke = Stroke(width = 1.8f, cap = StrokeCap.Round, join = StrokeJoin.Round)
private val SatelliteWingCorner = CornerRadius(1.0f, 1.0f)
private val SatelliteBodyCorner = CornerRadius(1.4f, 1.4f)
private val SatelliteArcRadii = floatArrayOf(3.8f, 6.8f)

/**
 * Orbital satellite silhouette (solar wings, craft body, and downlink arcs) matching the bar's 1.8 stroke aesthetic so
 * the Satellite tab is never mistaken for Map layers.
 */
@Composable
private fun SatelliteTabIcon(
    selected: Boolean,
    tintProvider: () -> Color,
    modifier: Modifier = Modifier.size(24.dp),
) {
    Canvas(modifier.testTag(BAR_SATELLITE_ICON_TAG)) {
        val tint = tintProvider()
        val scale = size.minDimension / 24f
        withTransform({
            scale(scale, scale, pivot = Offset.Zero)
            rotate(degrees = -45f, pivot = Offset(12f, 12f))
        }) {
            val leftWingTopLeft = Offset(2.2f, 9.1f)
            val rightWingTopLeft = Offset(16.5f, 9.1f)
            val wingSize = Size(5.3f, 4.0f)
            if (selected) {
                drawRoundRect(tint, leftWingTopLeft, wingSize, SatelliteWingCorner, style = Fill)
                drawRoundRect(tint, rightWingTopLeft, wingSize, SatelliteWingCorner, style = Fill)
            }
            drawRoundRect(tint, leftWingTopLeft, wingSize, SatelliteWingCorner, style = SatelliteStroke)
            drawRoundRect(tint, rightWingTopLeft, wingSize, SatelliteWingCorner, style = SatelliteStroke)

            drawLine(tint, Offset(7.5f, 11.1f), Offset(9.5f, 11.1f), strokeWidth = 1.8f, cap = StrokeCap.Round)
            drawLine(tint, Offset(14.5f, 11.1f), Offset(16.5f, 11.1f), strokeWidth = 1.8f, cap = StrokeCap.Round)

            val bodyTopLeft = Offset(9.5f, 8.4f)
            val bodySize = Size(5.0f, 5.4f)
            if (selected) {
                drawRoundRect(tint, bodyTopLeft, bodySize, SatelliteBodyCorner, style = Fill)
            }
            drawRoundRect(tint, bodyTopLeft, bodySize, SatelliteBodyCorner, style = SatelliteStroke)

            val arcCenter = Offset(12f, 14.1f)
            for (radius in SatelliteArcRadii) {
                drawArc(
                    color = tint,
                    startAngle = 55f,
                    sweepAngle = 70f,
                    useCenter = false,
                    topLeft = Offset(arcCenter.x - radius, arcCenter.y - radius),
                    size = Size(radius * 2f, radius * 2f),
                    style = SatelliteStroke,
                )
            }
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
    val alphaStates: List<State<Float>?> = offsetsMs.mapIndexed { idx, offset ->
        infinite?.animateFloat(
            initialValue = 0.32f,
            targetValue = 1f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(600),
                    repeatMode = RepeatMode.Reverse,
                    initialStartOffset = StartOffset(offset),
                ),
            label = "satTile$idx",
        )
    }

    val fg = palette.barBg
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(20.dp),
        color = palette.barText,
        tonalElevation = 0.dp,
        shadowElevation = 6.dp,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val tileShape = RoundedCornerShape(1.5.dp)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Box(
                        Modifier.size(6.dp)
                            .graphicsLayer { alpha = alphaStates[0]?.value ?: 1f }
                            .clip(tileShape)
                            .background(fg),
                    )
                    Box(
                        Modifier.size(6.dp)
                            .graphicsLayer { alpha = alphaStates[1]?.value ?: 1f }
                            .clip(tileShape)
                            .background(fg),
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Box(
                        Modifier.size(6.dp)
                            .graphicsLayer { alpha = alphaStates[2]?.value ?: 1f }
                            .clip(tileShape)
                            .background(fg),
                    )
                    Box(
                        Modifier.size(6.dp)
                            .graphicsLayer { alpha = alphaStates[3]?.value ?: 1f }
                            .clip(tileShape)
                            .background(fg),
                    )
                }
            }
            Text(
                text = tr("Loading satellite imagery…"),
                color = fg,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * Map Layers popover (`#mapTopics`, index.html lines 343-369 & 2463-2469, apps/web/src/app/overlays.ts). Mirrors the
 * exact web switches: master Events/Places toggle (when add-on enabled), Live vehicles, 3D stations when tilted (when
 * add-on enabled), Buildings in 3D, plus individual community layer switches while master overlay toggle is on.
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
    val communityGroups =
        remember(settings.overlays, eventsEnabled, placesEnabled) {
            if (settings.overlays && (eventsEnabled || placesEnabled)) {
                PlaceCatalog.groups.filter { group ->
                    if (group.key == "events") eventsEnabled else placesEnabled
                }
            } else {
                emptyList()
            }
        }
    val rowCount =
        (if (overlayLabel != null) 1 else 0) +
            1 + // Live vehicles
            (if (station3dEnabled) 1 else 0) +
            1 + // Buildings in 3D
            communityGroups.size

    val scrollState = rememberScrollState()
    val screenHeight = LocalConfiguration.current.screenHeightDp.dp
    val maxListHeightNoCue =
        topicsPopoverMaxListHeight(
            screenHeight = screenHeight,
            reserveScrollCue = false,
        )
    val rowsFittingWithoutCue = (maxListHeightNoCue.value / TOPIC_ROW_MIN_HEIGHT.value).toInt()
    val measuredScrollable by
        remember(scrollState) {
            derivedStateOf { scrollState.maxValue in 1 until Int.MAX_VALUE }
        }
    val showScrollCue = rowCount > rowsFittingWithoutCue || measuredScrollable
    val maxListHeight =
        if (showScrollCue) {
            topicsPopoverMaxListHeight(
                screenHeight = screenHeight,
                reserveScrollCue = true,
            )
        } else {
            maxListHeightNoCue
        }
    val canScrollDown by
        remember(scrollState, rowCount, rowsFittingWithoutCue) {
            derivedStateOf {
                val max = scrollState.maxValue
                if (max == Int.MAX_VALUE) rowCount > rowsFittingWithoutCue else max > 0 && scrollState.value < max
            }
        }
    val outerSafetyCap = minOf(480.dp, screenHeight * 0.62f)

    Surface(
        modifier = modifier.fillMaxWidth().heightIn(max = outerSafetyCap).testTag(TOPICS_POPOVER_TAG),
        shape = RoundedCornerShape(25.dp),
        color = palette.barBg,
        border = BorderStroke(0.5.dp, palette.hair),
        tonalElevation = 0.dp,
        shadowElevation = 6.dp,
    ) {
        Column(
            modifier =
                Modifier.fillMaxWidth()
                    .padding(
                        start = 6.dp,
                        end = 6.dp,
                        top = TOPICS_CHROME_PADDING_TOP,
                        bottom =
                            if (showScrollCue) TOPICS_CHROME_PADDING_BOTTOM_WITH_CUE else TOPICS_CHROME_PADDING_BOTTOM,
                    ),
        ) {
            // .topic-head
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = tr("Map layers"),
                    color = palette.barText,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(end = 6.dp).semantics { heading() },
                )
                val openTerrain = {
                    onClose()
                    model.openTerrain()
                }
                TopicsHeaderActionButton(
                    description = tr("3D terrain"),
                    aimed = aimedKey == "terrain",
                    palette = palette,
                    onBounds = { onRegisterRow("terrain", it, openTerrain) },
                    onClick = openTerrain,
                    pillHorizontalMargin = 2.dp,
                    pillMinWidth = 44.dp,
                    pillContentPadding = PaddingValues(start = 9.dp, end = 5.dp, top = 4.dp, bottom = 4.dp),
                ) {
                    GlyphIcon(
                        path = WebIcons.Terrain,
                        tint = palette.accentInk,
                        modifier = Modifier.size(16.dp).offset(y = (-0.75).dp),
                        stroke = 2.0f,
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = "3D",
                        color = palette.accentInk,
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = palette.accentInk,
                    )
                }
                val openAddons = {
                    onClose()
                    model.push(Panel.Addons)
                }
                TopicsHeaderActionButton(
                    description = tr("Add-ons"),
                    aimed = aimedKey == "manage-addons",
                    palette = palette,
                    onBounds = { onRegisterRow("manage-addons", it, openAddons) },
                    onClick = openAddons,
                    pillHorizontalMargin = 7.dp,
                    pillMinWidth = 34.dp,
                    pillContentPadding = PaddingValues(0.dp),
                ) { highlighted ->
                    Icon(
                        painter = painterResource(R.drawable.chrome_addons),
                        contentDescription = null,
                        modifier = Modifier.size(19.dp),
                        tint = if (highlighted) palette.accentInk else palette.barSecondary,
                    )
                }
            }

            // .topic-list
            val scrollEdgeFade =
                if (showScrollCue) {
                    Modifier.graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithCache {
                        val h = size.height
                        val edgePx = minOf(10.dp.toPx(), h * 0.10f)
                        val topBrush =
                            if (edgePx > 0f) {
                                Brush.verticalGradient(
                                    colors = listOf(Color.Transparent, Color.Black),
                                    startY = 0f,
                                    endY = edgePx,
                                )
                            } else null
                        val bottomBrush =
                            if (edgePx > 0f) {
                                Brush.verticalGradient(
                                    colors = listOf(Color.Black, Color.Transparent),
                                    startY = h - edgePx,
                                    endY = h,
                                )
                            } else null
                        onDrawWithContent {
                            drawContent()
                            if (h <= 0f || edgePx <= 0f) return@onDrawWithContent
                            if (scrollState.value > 0 && topBrush != null) {
                                drawRect(
                                    brush = topBrush,
                                    topLeft = Offset.Zero,
                                    size = Size(size.width, edgePx),
                                    blendMode = BlendMode.DstIn,
                                )
                            }
                            val maxScroll = scrollState.maxValue
                            if (
                                maxScroll in 1 until Int.MAX_VALUE &&
                                    scrollState.value < maxScroll &&
                                    bottomBrush != null
                            ) {
                                drawRect(
                                    brush = bottomBrush,
                                    topLeft = Offset(0f, h - edgePx),
                                    size = Size(size.width, edgePx),
                                    blendMode = BlendMode.DstIn,
                                )
                            }
                        }
                    }
                } else {
                    Modifier
                }
            Column(
                modifier =
                    Modifier.fillMaxWidth()
                        .weight(1f, fill = false)
                        .heightIn(max = maxListHeight)
                        .clip(RoundedCornerShape(18.dp))
                        .then(scrollEdgeFade)
                        .verticalScroll(scrollState)
                        .testTag(TOPICS_LIST_TAG),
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

                val openStations3d = {
                    onClose()
                    model.push(Panel.Stations3d)
                }
                Row(
                    modifier =
                        Modifier.fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(if (aimedKey == "stations-3d-list") palette.rowBg else Color.Transparent)
                            .clickable(role = Role.Button, onClick = openStations3d)
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    TopicIconTile(palette.navy) {
                        Icon(
                            painter = painterResource(R.drawable.chrome_topic_stations3d),
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                            tint = Color.White,
                        )
                    }
                    Text(
                        text = tr("Stations in 3D"),
                        color = palette.barText,
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = palette.barSecondary,
                    )
                }

                // Individual community overlay layers when master overlays switch is enabled
                // (apps/web/src/app/overlays.ts:97)
                for (group in communityGroups) {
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

            if (showScrollCue) {
                val cueAlphaState =
                    animateFloatAsState(
                        targetValue = if (canScrollDown) 0.82f else 0f,
                        animationSpec = tween(if (reducedMotion) 0 else 160),
                        label = "topicsScrollCueAlpha",
                    )
                Box(
                    modifier =
                        Modifier.fillMaxWidth()
                            .height(TOPICS_SCROLL_CUE_HEIGHT)
                            .testTag(TOPICS_SCROLL_CUE_TAG)
                            .clearAndSetSemantics {},
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier =
                            Modifier.align(Alignment.TopCenter)
                                .fillMaxWidth()
                                .padding(horizontal = 18.dp)
                                .height(0.75.dp)
                                .background(palette.hair),
                    )
                    Icon(
                        painter = painterResource(R.drawable.chrome_chevron_down),
                        contentDescription = null,
                        modifier = Modifier.size(12.dp).graphicsLayer { alpha = cueAlphaState.value },
                        tint = palette.barSecondary,
                    )
                }
            }
        }
    }
}

private data class TopicsHeaderActionStyle(
    val fill: Color,
    val borderColor: Color,
    val borderWidth: Dp,
)

private fun topicsHeaderActionStyle(
    palette: ChromePalette,
    highlighted: Boolean,
): TopicsHeaderActionStyle =
    when {
        highlighted ->
            TopicsHeaderActionStyle(
                fill = palette.rowBg,
                borderColor = palette.accentInk,
                borderWidth = 1.5.dp,
            )
        palette.dark ->
            TopicsHeaderActionStyle(
                fill = palette.rowBg,
                borderColor = Color.White.copy(alpha = 0.20f),
                borderWidth = 1.dp,
            )
        else ->
            TopicsHeaderActionStyle(
                fill = palette.rowBg,
                borderColor = palette.barText.copy(alpha = 0.16f),
                borderWidth = 1.dp,
            )
    }

/**
 * Outlined translucent header action button for [MapTopicsPopover]. Keeps a compact 34dp visual capsule/circle centered
 * inside a >= 48dp touch, keyboard, and hold-to-scrub hit target.
 */
@Composable
private fun TopicsHeaderActionButton(
    description: String,
    aimed: Boolean,
    palette: ChromePalette,
    onBounds: (Rect) -> Unit,
    onClick: () -> Unit,
    pillHorizontalMargin: Dp,
    pillMinWidth: Dp,
    pillContentPadding: PaddingValues,
    modifier: Modifier = Modifier,
    content: @Composable RowScope.(highlighted: Boolean) -> Unit,
) {
    val inputMode = LocalInputModeManager.current
    var focused by remember { mutableStateOf(false) }
    val highlighted = aimed || (focused && inputMode.inputMode == InputMode.Keyboard)
    val style = topicsHeaderActionStyle(palette, highlighted)
    Box(
        modifier =
            modifier
                .widthIn(min = 48.dp)
                .heightIn(min = 48.dp)
                .onGloballyPositioned { onBounds(it.boundsInRoot()) }
                .clip(CircleShape)
                .onFocusChanged { focused = it.isFocused }
                .clickable(role = Role.Button, onClick = onClick)
                .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.padding(horizontal = pillHorizontalMargin, vertical = 7.dp)
                    .widthIn(min = pillMinWidth)
                    .heightIn(min = 34.dp)
                    .clip(CircleShape)
                    .background(style.fill)
                    .border(style.borderWidth, style.borderColor, CircleShape)
                    .padding(pillContentPadding),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            content(highlighted)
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
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = TOPIC_ROW_MIN_HEIGHT)
                .clip(RoundedCornerShape(17.dp))
                .then(
                    if (aimed) {
                        Modifier.background(palette.rowBg).border(1.5.dp, palette.accentInk, RoundedCornerShape(17.dp))
                    } else Modifier,
                )
                .onGloballyPositioned { onRegister(rowKey, it.boundsInRoot(), onToggle) }
                .toggleable(value = checked, role = Role.Switch, onValueChange = { onToggle() })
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
        ChromeSwitch(
            checked = checked,
            palette = palette,
            reducedMotion = reducedMotion,
        )
    }
}
