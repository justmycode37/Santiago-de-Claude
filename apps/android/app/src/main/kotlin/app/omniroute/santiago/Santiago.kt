package app.omniroute.santiago

import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.updateTransition
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.offset
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.compose.rememberLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.camera.CameraScreen
import app.omniroute.santiago.community.CommunitySheet
import app.omniroute.santiago.community.communityPins
import app.omniroute.santiago.community.isCommunityPin
import app.omniroute.santiago.community.rememberCommunityLayers
import app.omniroute.santiago.explore.ExploreScreen
import app.omniroute.santiago.fares.FaresScreen
import app.omniroute.santiago.hiking.HikingSheet
import app.omniroute.santiago.intro.Introduction
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.journeys.rememberBoardingFormationSource
import app.omniroute.santiago.journeys.rememberFormedRides
import app.omniroute.santiago.journeys.rememberStationPlans
import app.omniroute.santiago.journeys.sameGuidedRoute
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.live.RefreshVisiblePlan
import app.omniroute.santiago.map.*
import app.omniroute.santiago.now.NowScreen
import app.omniroute.santiago.search.RetrySearchWhenBackOnline
import app.omniroute.santiago.search.SearchScreen
import app.omniroute.santiago.search.rememberCategoryPage
import app.omniroute.santiago.sports.SportsMapTap
import app.omniroute.santiago.sports.SportsSheet
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationScreen
import app.omniroute.santiago.storage.addonNames
import app.omniroute.santiago.storage.paces
import app.omniroute.santiago.terrain.TerrainScreen
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.HillMap
import app.omniroute.santiago.transfers.layoutWalkFrom
import app.omniroute.santiago.transfers.stationPoint
import app.omniroute.santiago.ui.*
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.log2
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext

internal val PageEase = CubicBezierEasing(.32f, .72f, 0f, 1f)
private val BarSpace = 78.dp
internal const val RELOCATED_ATTRIBUTION_TAG = "relocated-map-attribution"
internal const val BOTTOM_ATTRIBUTION_TAG = "bottom-map-attribution"
internal const val BAR_BOTTOM_SCRIM_TAG = "bar-bottom-scrim"

internal enum class MapAttributionPlacement {
    /** Built-in bottom-start attribution inside [SantiagoMap], clear of sheets and popovers. */
    BottomStart,
    /** Relocated top-start attribution below top chrome while the bottom Map layers popover is visible. */
    TopStart,
    /** Map is covered by an opaque page or full-height sheet leaving no room below the status bar. */
    Hidden,
}

internal data class MapControlsPlacement(
    val top: Dp,
    val warningSharesBand: Boolean,
)

/**
 * Places the trailing map controls (`•••`, Locate, North) below full-width top chrome (and any visible warning banner
 * when vertical room allows) whenever the top card shares horizontal span with the controls column. Separate wide
 * columns, side-by-side planner bars, and screens without top chrome keep controls pinned at the default 12dp top
 * inset.
 */
internal fun resolveMapControlsTop(
    topBarVisible: Boolean,
    separateColumn: Boolean,
    sharesHorizontalSpan: Boolean,
    barHeight: Dp,
    gap: Dp = 10.dp,
    warningVisible: Boolean = false,
    warningTop: Dp = 0.dp,
    warningHeight: Dp = 0.dp,
    usableHeight: Dp = Dp.Unspecified,
    sheetHeight: Dp = 0.dp,
): MapControlsPlacement {
    if (!topBarVisible || separateColumn || !sharesHorizontalSpan) {
        return MapControlsPlacement(top = 12.dp, warningSharesBand = false)
    }
    val belowCard = 12.dp + barHeight.coerceAtLeast(0.dp) + gap
    if (!warningVisible) {
        return MapControlsPlacement(top = belowCard, warningSharesBand = false)
    }
    val belowWarning = maxOf(belowCard, warningTop + warningHeight.coerceAtLeast(0.dp) + gap)
    val availableSpace =
        if (usableHeight != Dp.Unspecified && usableHeight.value.isFinite()) {
            usableHeight - sheetHeight
        } else {
            null
        }
    return if (availableSpace == null || availableSpace - belowWarning >= 44.dp) {
        MapControlsPlacement(top = belowWarning, warningSharesBand = false)
    } else {
        MapControlsPlacement(top = belowCard, warningSharesBand = true)
    }
}

internal fun mapAttributionHeightDp(hiking: Boolean, fontScale: Float): Dp {
    val safeScale = fontScale.coerceAtLeast(1f)
    val textLinesDp = if (hiking) 28f else 14f
    return (textLinesDp * safeScale + 12f).dp
}

/**
 * Whether the map's buttons, whose column ends at [bottom], stand clear of the appearance editor over a window of
 * [width] x [height]. Never beside a side sheet; over a bottom sheet only well above the 0.66 of the height it can
 * take.
 */
internal fun mapButtonsClearOfEditor(width: Dp, height: Dp, bottom: Dp): Boolean =
    appearanceSheetSide(width, height, 0.dp) == 0.dp && bottom + 16.dp <= height * (1f - .66f)

/**
 * True when the centered 304dp Map layers popover horizontally overlaps the start-edge map credit badge. On wide
 * displays without a side sheet the popover stays clear of the start corner, so bottom-start attribution never needs to
 * relocate or hide on short landscape screens.
 */
internal fun topicsPopoverOverlapsStartEdge(
    mapSafeWidth: Dp,
    fontScale: Float,
): Boolean {
    val slotWidth = (mapSafeWidth - 24.dp).coerceAtLeast(0.dp)
    val popoverWidth = minOf(304.dp, slotWidth)
    val popoverStart = 12.dp + (slotWidth - popoverWidth) / 2f
    val attributionEnd = (10f + 196f * fontScale.coerceAtLeast(1f) + 8f).dp
    return popoverStart < attributionEnd
}

internal fun resolveRelocatedAttributionTop(
    visibleTopChrome: Dp,
    topSlotFloor: Dp,
    attributionHeight: Dp,
    warningBottom: Dp = 0.dp,
): Dp {
    val baseTop =
        if (visibleTopChrome > 0.dp) {
            visibleTopChrome
        } else {
            (topSlotFloor - attributionHeight).coerceIn(2.dp, 10.dp)
        }
    if (warningBottom > baseTop) {
        val belowWarning = warningBottom + 6.dp
        if (topSlotFloor - belowWarning >= attributionHeight) {
            return belowWarning
        }
    }
    return baseTop
}

internal fun resolveMapAttributionPlacement(
    opaqueCovered: Boolean,
    topicsOverlayVisible: Boolean,
    usableHeight: Dp,
    sheetHeight: Dp,
    topChromeHeight: Dp,
    hiking: Boolean,
    fontScale: Float,
    topicsPopoverOverlapsStart: Boolean = true,
    topicsOverlayHeight: Dp = 0.dp,
): MapAttributionPlacement {
    if (opaqueCovered) return MapAttributionPlacement.Hidden
    val needed = mapAttributionHeightDp(hiking, fontScale)
    val roomBelowStatus = usableHeight - sheetHeight
    if (roomBelowStatus < needed || roomBelowStatus - topChromeHeight < needed) {
        return MapAttributionPlacement.Hidden
    }
    if (!topicsOverlayVisible || !topicsPopoverOverlapsStart) {
        return MapAttributionPlacement.BottomStart
    }
    if (topicsOverlayHeight > 0.dp) {
        val roomAbovePopover = usableHeight - topicsOverlayHeight
        val topSlotFloor = minOf(roomBelowStatus, roomAbovePopover)
        if (topSlotFloor - topChromeHeight < needed) {
            return MapAttributionPlacement.Hidden
        }
    }
    return MapAttributionPlacement.TopStart
}

private fun Panel?.isMapPage(category: Boolean): Boolean =
    when (this) {
        Panel.Settings,
        Panel.Saved,
        Panel.Now,
        is Panel.Explore,
        Panel.Addons,
        Panel.Options,
        Panel.Language,
        Panel.Privacy -> true
        is Panel.Addon -> id == "fares"
        is Panel.Search -> !category
        else -> false
    }

private data class AttributionOverlaySpec(
    val placement: MapAttributionPlacement,
    val dark: Boolean,
    val hiking: Boolean,
    val relief: Boolean,
    val pane: Dp,
    val topOffset: Dp,
    val bottomInset: Dp,
)

@Stable
private class MapControls {
    var topics by mutableStateOf(false)
    var topicsVisible by mutableStateOf(false)
    var topicsBarHeightFromNav by mutableStateOf(0.dp)
    var attributionOverlay by mutableStateOf<AttributionOverlaySpec?>(null)
    var menu by mutableStateOf(false)
    var preview by mutableStateOf<Boolean?>(null)
    val settingsPeek = SettingsPeekState()

    /** The sheet over the map in root pixels, on its way out too. It moves every frame: read it while drawing only. */
    var sheetBounds by mutableStateOf<Rect?>(null)
    private var topicsPanel: Panel? = null

    /** [at] is the panel in front right now, which can be ahead of the one on screen. */
    fun showTopics(open: Boolean, at: Panel?) {
        if (open) topicsPanel = at
        topics = open
    }

    /**
     * A change of panel closes what hangs over the map. Layers pulled up on the way out of Settings already belong to
     * the panel in front ([at]), so they stay however often and late the change arrives here.
     */
    fun navigated(at: Panel?, hasBar: Boolean) {
        menu = false
        if (!hasBar || topicsPanel != at) topics = false
    }

    fun dismiss() {
        menu = false
        topics = false
    }
}

@Composable
internal fun Santiago(
    model: Planner,
    dark: Boolean,
    mapState: SantiagoMapState = rememberSantiagoMapState(),
) {
    val panel = if (model.pinTarget == null) model.panel else null
    // Search may cross from the floating field to the bottom sheet. Outgoing and
    // incoming pages coexist during that animation, but there is just one request.
    val search =
        if (panel is Panel.Info && model.category != null) model.stack.getOrNull(model.stack.size - 2) as? Panel.Search
        else panel as? Panel.Search
    if (search != null) {
        LaunchedEffect(
            search,
            model.query,
            model.category,
            model.searchArea,
            model.searchAttempt,
            model.searchAgain,
        ) {
            model.performSearch()
        }
    }
    RetrySearchWhenBackOnline(model, inSight = search != null)
    val settings = model.settings
    val prefs = settings.prefs
    val follow by Follow.state.collectAsStateWithLifecycle()
    // The window manager honors this flag only while the activity is visible.
    val view = androidx.compose.ui.platform.LocalView.current
    if (follow != null)
        DisposableEffect(view) {
            val previous = view.keepScreenOn
            view.keepScreenOn = true
            onDispose { view.keepScreenOn = previous }
        }
    val announcedJourney =
        when (panel) {
            Panel.Details -> model.joinPreview?.shown(follow) ?: model.active
            Panel.FollowRide -> follow?.journey
            else -> null
        }
    if (announcedJourney != null) {
        app.omniroute.santiago.accessibility.LiveAnnouncements(
            announcedJourney,
            follow?.takeIf { it.journey.sameGuidedRoute(announcedJourney) }?.riding.orEmpty(),
        )
    }
    if (model.joinPreview == null)
        RefreshVisiblePlan(model, follow?.takeIf { it.journey.sameGuidedRoute(model.active) })
    val application = LocalContext.current.applicationContext
    // Wait until the first map frame lands (or a fallback timeout when no map runtime is active)
    // before running post-startup IPCs, widget/shortcut refreshes, and non-critical asset loads.
    var startupSettled by remember { mutableStateOf(false) }
    LaunchedEffect(model.ready, model.mapReady, model.mapError, panel) {
        if (!model.ready || startupSettled) return@LaunchedEffect
        if (model.mapReady || model.mapError != null || panel == Panel.Intro) {
            startupSettled = true
            model.onStartupSettled()
        } else {
            delay(1500)
            startupSettled = true
            model.onStartupSettled()
        }
    }
    LaunchedEffect(startupSettled, settings.language) {
        if (startupSettled)
            withContext(Dispatchers.IO) {
                app.omniroute.santiago.widget.WidgetLocalization.onLanguageChanged(application)
            }
    }
    val shortcuts =
        remember(model.library.recents, model.library.places, prefs.searchHistory) {
            if (prefs.searchHistory) recentTargets(model.library.recents, model.library.places) else emptyList()
        }
    LaunchedEffect(startupSettled, shortcuts) {
        if (startupSettled) {
            delay(650)
            withContext(Dispatchers.IO) { application.recentShortcuts(shortcuts) }
        }
    }
    // Sync immediately when actively following a trip; otherwise wait until after the first map frame.
    val syncFollowPrefs = model.ready && (follow != null || startupSettled)
    val options = remember(prefs, syncFollowPrefs) { if (syncFollowPrefs) prefs.options() else null }
    LaunchedEffect(syncFollowPrefs, prefs.tripNotice, prefs.alightBuzz, prefs.autoSpeed, options) {
        if (syncFollowPrefs)
            Follow.preferences(prefs.tripNotice, prefs.alightBuzz, prefs.autoSpeed, application, options)
    }
    DisposableEffect(settings) {
        Follow.onSpeed = { measured ->
            val current = settings.prefs
            if (current.autoSpeed && measured.isFinite())
                settings.update(current.copy(walkKmh = Follow.presetFor(measured, current.walkKmh, paces)))
        }
        Follow.onRide = model::tell
        onDispose {
            Follow.onSpeed = {}
            Follow.onRide = {}
        }
    }
    BackHandler(
        enabled = model.explorer.active || model.panel != null || model.pinTarget != null || model.waitingFor != null,
    ) {
        if (
            !model.explorer.active && model.panel is Panel.Search && model.category != null && model.pinTarget == null
        ) {
            model.closeCategory()
        } else model.back()
    }
    model.offeredAddon?.let { next ->
        AlertDialog(
            onDismissRequest = { model.offeredAddon = null },
            title = { Text(tr("Enable {1}?").replace("{1}", tr(addonNames.getValue(next.id)))) },
            text = { Text(tr("This link opens with an add-on. You can turn it off later in Settings.")) },
            confirmButton = { TextButton(model::acceptAddonLink) { Text(tr("Enable and open")) } },
            dismissButton = { TextButton({ model.offeredAddon = null }) { Text(tr("Cancel")) } },
        )
    }
    model.viaQuestion?.let { ViaQuestionDialog(it.via, it.answer, model::dismissViaQuestion) }
    if (model.editingVias && model.askedVias.isNotEmpty()) ViaStopsSheet(model) { model.editingVias = false }
    val controls = remember { MapControls() }
    // Pin mode and the line explorer take the bar away, but neither has to change [panel].
    val pinning = model.pinTarget != null
    val exploring = model.explorer.active
    LaunchedEffect(panel, pinning, exploring, prefs.alternativeSettings) {
        controls.navigated(
            at = if (model.pinTarget == null) model.panel else null,
            hasBar = prefs.alternativeSettings && model.pinTarget == null && !model.explorer.active,
        )
    }
    ProvideLiquidGlassPreference(settings) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            val full = Modifier.fillMaxSize().safeDrawingPadding()
            when {
                !model.ready ->
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                panel == Panel.Intro -> Introduction(model, full)
                else -> {
                    val choosingTime = panel == Panel.Time
                    val coveringMap = panel.overMap && !choosingTime
                    val behind = if (panel.overMap) model.stack.lastOrNull { !it.overMap } else panel
                    // Pause the underlying board, live feed and map engine together. Preserve the
                    // actual sheet and its scroll state, so Back returns to the row that opened 3D.
                    val owner =
                        rememberLifecycleOwner(if (coveringMap) Lifecycle.State.CREATED else Lifecycle.State.RESUMED)
                    CompositionLocalProvider(LocalLifecycleOwner provides owner) {
                        Box(
                            if (panel.overMap) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier,
                        ) {
                            MapAndPages(model, behind, follow, dark, mapState, controls, coveringMap)
                        }
                    }
                    if (coveringMap)
                        Dialog(
                            onDismissRequest = { if (model.panel == panel) model.back() },
                            properties =
                                DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
                        ) {
                            // Give the station GL surface or the camera preview its own window.
                            if (panel is Panel.Station) StationNavigation(model, panel)
                            else
                                CameraScreen(
                                    model.client,
                                    model.joinPreview?.shown(follow) ?: follow?.engineJourney ?: model.active,
                                    follow?.legIndex ?: model.highlightedLeg ?: 0,
                                    model.fix?.point,
                                    model.heading,
                                    onStop = {
                                        model.back()
                                        model.show(it, localOnly = true)
                                    },
                                    onTrip = {
                                        model.back()
                                        model.trip = null
                                        model.push(Panel.TripInfo(it, localOnly = true))
                                    },
                                    onBack = { model.back() },
                                    modifier = Modifier.fillMaxSize(),
                                    accuracyMeters = model.fix?.accuracy,
                                    positionAgeMillis = model.fix?.ageMillis,
                                    onLiveSignConfirmed = model::confirmLiveSign,
                                )
                        }
                    TravelTimeOverlay(model, choosingTime)
                }
            }
        }
    }
}

@Composable
private fun TravelTimeOverlay(model: Planner, visible: Boolean) {
    // Skip creating the transition subtree on cold start; seed MutableTransitionState with false so
    // the very first open still animates in identically.
    val initiallyVisible = remember { visible }
    var mounted by remember { mutableStateOf(visible) }
    if (visible && !mounted) mounted = true
    if (!mounted) return
    val visibleState = remember { MutableTransitionState(initiallyVisible) }
    visibleState.targetState = visible
    val reduced = isReducedMotion
    AnimatedVisibility(visibleState = visibleState, enter = EnterTransition.None, exit = ExitTransition.None) {
        val duration = if (reduced) 0 else 300
        val name = tr("Choose travel time")
        fun dismiss() {
            if (model.panel == Panel.Time) model.back()
        }
        BackHandler { dismiss() }
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
            Box(
                Modifier.fillMaxSize()
                    .animateEnterExit(enter = fadeIn(tween(duration)), exit = fadeOut(tween(duration)))
                    .background(Color.Black.copy(alpha = .35f))
                    .clickable(interactionSource = null, indication = null, onClick = ::dismiss)
                    .clearAndSetSemantics {},
            )
            Surface(
                Modifier.safeDrawingPadding()
                    .padding(8.dp)
                    .widthIn(max = 460.dp)
                    .fillMaxWidth()
                    .animateEnterExit(
                        enter =
                            slideInVertically(tween(duration, easing = SantiagoMotion.SpringEasing)) { it * 13 / 10 },
                        exit =
                            slideOutVertically(tween(duration, easing = SantiagoMotion.SpringEasing)) { it * 13 / 10 },
                    )
                    .semantics { paneTitle = name },
                shape = RoundedCornerShape(28.dp),
                shadowElevation = 10.dp,
            ) {
                TimeScreen(model, Modifier.padding(top = 8.dp))
            }
        }
    }
}

@Composable
private fun MapAndPages(
    model: Planner,
    panel: Panel?,
    follow: FollowState?,
    dark: Boolean,
    mapState: SantiagoMapState,
    controls: MapControls,
    paused: Boolean,
) {
    val alternative = model.settings.prefs.alternativeSettings
    val covered = panel.isMapPage(model.category != null)
    val showBar =
        alternative &&
            (panel == Panel.Settings ||
                !covered &&
                    model.pinTarget == null &&
                    !model.explorer.active &&
                    (panel as? Panel.Addon)?.id !in setOf("ski", "mtb"))
    // Don't create a hidden map for a cold shortcut to Settings or during onboarding.
    var mounted by remember { mutableStateOf(false) }
    if (!covered && !mounted) SideEffect { mounted = true }
    val touch = remember { ScreenTouch() }
    BoxWithConstraints(Modifier.fillMaxSize().watchTouch(touch)) {
        val page = panel.takeIf { covered }
        val reduced = rememberReducedMotion()
        val peek = controls.settingsPeek
        val peekScope = rememberCoroutineScope()
        remember {
            if (page == Panel.Settings) peek.snap(true)
            true
        }
        var previousPage by remember { mutableStateOf(page) }
        LaunchedEffect(page, alternative, reduced) {
            val from = previousPage
            previousPage = page
            when {
                !alternative -> peek.snap(open = page == Panel.Settings)
                page == Panel.Settings -> {
                    if (from != null) peek.snap(open = true)
                    else peek.settleTo(open = true, reducedMotion = reduced, scope = peekScope)
                }
                page != null -> peek.snap(open = Panel.Settings in model.stack)
                from == Panel.Settings || peek.settling -> {
                    if (!peek.peeking) peek.settleTo(open = false, reducedMotion = reduced, scope = peekScope)
                }
                !peek.peeking -> peek.snap(open = false)
            }
        }
        val keepSettingsForPeek by
            remember(alternative, peek, reduced) {
                derivedStateOf {
                    alternative &&
                        (peek.peeking ||
                            !reduced && (peek.settling || previousPage == Panel.Settings && peek.slide > 0f))
                }
            }
        val target = page ?: Panel.Settings.takeIf { keepSettingsForPeek }
        val pages = updateTransition(target, label = "Map pages")
        // Search is no page of its own: it stands on the planner's bar, under the pages. One of those that opens over
        // it slides across it, so Search stays until that page has arrived; going back uncovers it where it was.
        val searchPage = page as? Panel.Search
        val underPage = !reduced && page != null && searchPage == null && pages.currentState is Panel.Search
        val fromPage = pages.currentState != null && pages.currentState !is Panel.Search
        val searchOpen = searchPage != null || underPage
        val shell = rememberSearchShell(open = searchPage != null)
        val shellScope = rememberCoroutineScope()
        SideEffect { shell.aim(open = searchOpen, animate = !reduced && !fromPage, scope = shellScope) }
        // Settings slides over the map and all that stands on it. Until it covers them they stay as they are, only out
        // of reach; at rest the map goes back to drawing nothing but itself.
        val settingsMoving by
            remember(peek, reduced) {
                derivedStateOf { peek.peeking || !reduced && (peek.settling || peek.slide < 1f) }
            }
        val belowSettings = if (page == Panel.Settings) model.levelBelowSettings() else -1
        val beneath = model.stack.getOrNull(belowSettings)
        val crossing =
            page == Panel.Settings &&
                !paused &&
                !beneath.isMapPage(model.category != null) &&
                // Guidance without a ride only leaves, once, and has to do that as the panel in front.
                !(beneath == Panel.FollowRide && follow == null) &&
                (if (alternative) settingsMoving else !reduced && pages.currentState == null)
        // Tuning the glass takes Settings away for a while, without leaving it.
        var tuning by rememberSaveable { mutableStateOf(false) }
        LaunchedEffect(page) { if (page != Panel.Settings) tuning = false }
        val editor = rememberAppearanceOverlay(tuning && page == Panel.Settings && !paused, reduced)
        val previewing = editor.present && page == Panel.Settings && !paused
        val inSight = crossing || previewing
        val focus = LocalFocusManager.current
        // The layers' scrim takes every touch on what the bar stands on, so the keyboard has to pass it by too. The
        // scrim does that for TalkBack itself: nothing it covers completely is offered there.
        val layersUp = showBar && controls.topics
        // Whether the keyboard is on the map [0] or on a page [1]. Only a focus left there is taken away: one on the
        // bar stays, so the key that opened the layers closes them again.
        val focusUnder = remember { BooleanArray(2) }
        LaunchedEffect(layersUp) { if (layersUp && (focusUnder[0] || focusUnder[1])) focus.clearFocus() }
        if (inSight && !mounted) SideEffect { mounted = true }
        val hosted = mounted || !covered || inSight
        // The bar's glass outlasts it on the map, so its picture stays there until that is gone, unless a page covers
        // both. Said here, before the workspace shows it: this composition takes the bar away.
        val barExit = rememberGlassExit()
        barExit.follow(showBar, handOver = hosted && !paused && !editor.present && (!covered || searchOpen))
        val keyboardLeaving = rememberKeyboardLeaving(searching = searchOpen)
        if (hosted) {
            Box(
                (if (covered) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)
                    .onFocusChanged { focusUnder[0] = it.hasFocus }
                    .keyboardOutOfReach(page == Panel.Settings || layersUp),
            ) {
                // The search field floats above a visible map. Stopping and
                // restarting its GL surface reallocates buffers just as category
                // results slide in. Keep the map, but suspend live requests and
                // hide the underlying controls and accessibility tree as usual.
                val under = crossing && !previewing
                MapWorkspace(
                    model,
                    if (!covered) panel else beneath.takeIf { under },
                    follow,
                    dark,
                    mapState,
                    controls,
                    windowWidth = this@BoxWithConstraints.maxWidth,
                    windowHeight = this@BoxWithConstraints.maxHeight,
                    covered = covered || paused,
                    transparentCover = !paused && covered && searchOpen,
                    keepSurface = !paused && covered && (searchOpen || inSight || showBar && panel == Panel.Settings),
                    shell = shell,
                    searchOpen = searchOpen,
                    inSight = inSight,
                    previewing = previewing,
                    level = if (under) belowSettings else model.stack.lastIndex,
                    barExit = barExit.takeUnless { showBar },
                )
            }
            if (inSight) Box(Modifier.fillMaxSize().pointerInput(Unit) {})
            // Newer than any handler of the sheet or menu below, so Back means the page on top.
            if (crossing) BackHandler { model.back() }
        }
        if (searchPage != null) {
            // One place in the composition for every search: start, destination and home share one field and keyboard.
            Surface(Modifier.fillMaxSize(), color = Color.Transparent) {
                SearchScreen(
                    model,
                    searchPage,
                    Modifier.fillMaxSize().safeDrawingPadding(),
                    category = null,
                    shell = shell,
                    plated = hosted,
                    pageAbove = fromPage && !reduced,
                )
            }
        } else if (shell.visible) {
            SearchGhost(shell, if (underPage) Modifier.pointerInput(Unit) {} else Modifier)
        }
        val sheetShown by remember(controls) { derivedStateOf { controls.sheetBounds != null } }
        if (showBar && sheetShown && LocalLiquidGlassEnabled.current) {
            // On the sheet and under the pages: Settings slides over it like over everything else.
            BarBottomScrim(
                color = if (dark) Color(0xFF202226) else Color(0xFFF5F7FA),
                fadeAboveBar = 14.dp,
                modifier = Modifier.align(Alignment.BottomCenter).onSheetOnly { controls.sheetBounds },
                peakAlpha = 0.90f,
            )
        }
        val pagesModifier =
            Modifier.fillMaxSize()
                .concealedBy(editor)
                .onFocusChanged { focusUnder[1] = it.hasFocus }
                .keyboardOutOfReach(editor.open || layersUp)
        pages.AnimatedContent(
            modifier = pagesModifier,
            contentKey = {
                if (it is Panel.Search) Panel.Search::class else it
            },
            transitionSpec = {
                val horizontalSettingsRoot =
                    alternative &&
                        (initialState == null && targetState == Panel.Settings ||
                            initialState == Panel.Settings && targetState == null)
                val back =
                    targetState == null ||
                        targetState is Panel.Search ||
                        targetState == Panel.Settings && initialState != null
                val root = targetState == null || initialState == null
                val enter =
                    when {
                        horizontalSettingsRoot -> EnterTransition.None
                        reduced -> fadeIn(tween(0))
                        targetState == null || targetState is Panel.Search -> EnterTransition.None
                        root -> slideInVertically(tween(320, easing = PageEase)) { it }
                        else ->
                            fadeIn(tween(185)) +
                                slideInHorizontally(tween(290, easing = PageEase)) {
                                    if (back) -it / 5 else it
                                }
                    }
                val exit =
                    when {
                        horizontalSettingsRoot -> ExitTransition.None
                        reduced -> fadeOut(tween(0))
                        initialState == null || initialState is Panel.Search -> ExitTransition.None
                        root -> slideOutVertically(tween(295, easing = PageEase)) { it }
                        else ->
                            slideOutHorizontally(tween(285, easing = PageEase)) {
                                if (back) it else -it / 5
                            } + fadeOut(tween(220))
                    }
                // Pages fill the viewport. Animating the size of the empty slot as well can
                // shift an interrupted horizontal preview vertically on its next opening.
                (enter togetherWith exit).apply { if (back) targetContentZIndex = -1f }.using(null)
            },
        ) { current ->
            if (current != null && current !is Panel.Search && (!reduced || current == target)) {
                val full = Modifier.fillMaxSize().safeDrawingPadding()
                val surfaceModifier =
                    if (current == Panel.Settings) {
                        Modifier.fillMaxSize()
                            .settingsPeekSurface(
                                peek = peek,
                                alternative = alternative,
                                settingsCommittedOpen = page == Panel.Settings,
                                isCurrentTarget = current == target,
                                reducedMotion = reduced,
                            )
                    } else {
                        val a11y =
                            if (current == target) Modifier
                            else Modifier.clearAndSetSemantics { hideFromAccessibility() }
                        a11y.fillMaxSize()
                    }
                Surface(surfaceModifier, color = MaterialTheme.colorScheme.background) {
                    when (current) {
                        Panel.Addons -> AddonsScreen(model, full)
                        Panel.Settings ->
                            Box(Modifier.fillMaxSize()) {
                                SettingsScreen(
                                    model,
                                    full,
                                    onAppearance = {
                                        if (model.panel == Panel.Settings) {
                                            // A name being edited keeps its text, but not the keyboard over the editor.
                                            focus.clearFocus()
                                            tuning = true
                                        }
                                    },
                                )
                                if (alternative && LocalLiquidGlassEnabled.current) {
                                    BarBottomScrim(
                                        color = santiagoColors.settingsBg,
                                        fadeAboveBar = 24.dp,
                                        modifier = Modifier.align(Alignment.BottomCenter),
                                        peakAlpha = 0.96f,
                                    )
                                }
                            }
                        Panel.Saved -> SavedScreen(model, full)
                        Panel.Now -> if (current == target) NowScreen(model, full)
                        is Panel.Explore -> ExploreScreen(model, current.state, full, model::exploreDirections)
                        Panel.Options -> OptionsScreen(model, full)
                        Panel.Language -> LanguageScreen(model, full)
                        Panel.Privacy -> PrivacyScreen(model, full)
                        is Panel.Addon ->
                            FaresScreen(
                                model.active,
                                model.plannedFrom,
                                model.plannedTo,
                                model.settings.prefs.fareTracking,
                                { model.settings.update(model.settings.prefs.copy(fareTracking = it)) },
                                { model.back() },
                                Modifier.fillMaxSize(),
                            )
                        else -> Unit
                    }
                }
            }
        }
        if (showBar) {
            val side =
                if (maxWidth >= 700.dp && panel != null && panel != Panel.Settings && model.sheetFraction > .18f)
                    minOf(maxWidth * .46f, 425.dp)
                else 0.dp
            // Settings commits or closes as the finger lifts. The bar follows from there instead of jumping.
            val shownSide = rememberBarSide(side, maxWidth, touch, reduced)
            // Only the plain bar still asks for this; its glass follows the sheet's and the page's edges itself.
            // Short-circuit before reading peek.slide when no sheet is open so dragging Settings on the home map
            // never recomposes MapAndPages at 50%.
            val overSheet by
                remember(peek, panel, covered, side) {
                    derivedStateOf { panel != null && !covered && side == 0.dp && peek.slide < 0.5f }
                }
            val sheetBehindBar = remember(controls) { { controls.sheetBounds } }
            if (controls.topics) {
                val layersName = tr("Map layers")
                Box(
                    Modifier.fillMaxSize()
                        .clickable(indication = null, interactionSource = null, onClickLabel = tr("Close")) {
                            controls.dismiss()
                        }
                        .semantics { contentDescription = layersName },
                )
            }
            val activeOverlay =
                controls.attributionOverlay?.takeIf { overlay ->
                    !covered &&
                        !paused &&
                        when (overlay.placement) {
                            MapAttributionPlacement.TopStart -> controls.topics || controls.topicsVisible
                            MapAttributionPlacement.BottomStart -> controls.topics
                            MapAttributionPlacement.Hidden -> false
                        }
                }
            if (activeOverlay != null) {
                when (activeOverlay.placement) {
                    MapAttributionPlacement.TopStart ->
                        MapAttribution(
                            modifier =
                                Modifier.align(Alignment.TopStart)
                                    .windowInsetsPadding(
                                        WindowInsets.safeDrawing.only(
                                            WindowInsetsSides.Top + WindowInsetsSides.Horizontal,
                                        ),
                                    )
                                    .padding(start = activeOverlay.pane + 10.dp, top = activeOverlay.topOffset)
                                    .testTag(RELOCATED_ATTRIBUTION_TAG),
                            dark = activeOverlay.dark,
                            hiking = activeOverlay.hiking,
                            relief = activeOverlay.relief,
                            stationCredits = mapState.stationCredits,
                            contentAlignment = Alignment.TopStart,
                            labelPadding = PaddingValues(top = 2.dp),
                        )
                    MapAttributionPlacement.BottomStart -> {
                        val systemBottom = WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
                        MapAttribution(
                            modifier =
                                Modifier.align(Alignment.BottomStart)
                                    .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Start))
                                    .padding(
                                        start = activeOverlay.pane + 10.dp,
                                        bottom = maxOf(systemBottom, activeOverlay.bottomInset),
                                    )
                                    .testTag(BOTTOM_ATTRIBUTION_TAG),
                            dark = activeOverlay.dark,
                            hiking = activeOverlay.hiking,
                            relief = activeOverlay.relief,
                            stationCredits = mapState.stationCredits,
                            onCreditSize = { if (mapState.creditSize != it) mapState.creditSize = it },
                        )
                    }
                    MapAttributionPlacement.Hidden -> Unit
                }
            }
            val barDensity = LocalDensity.current
            GlassExitScope(barExit) {
                MapBottomBar(
                    model = model,
                    modifier =
                        Modifier.align(Alignment.BottomCenter)
                            .concealedBy(editor)
                            .keyboardOutOfReach(editor.open)
                            .glassSafePadding(keyboardLeaving)
                            .barSideInset(shownSide)
                            .padding(start = 12.dp, end = 12.dp, bottom = 10.dp, top = 8.dp)
                            .onSizeChanged { size ->
                                val measured = with(barDensity) { size.height.toDp() } + 10.dp
                                if (controls.topicsBarHeightFromNav != measured) {
                                    controls.topicsBarHeightFromNav = measured
                                }
                            }
                            .glassExitPicture(barExit),
                    // The map draws its glass whatever the bar's opacity is. A bar that fades has to give it up first,
                    // which cannot be seen while Settings is still behind all of it.
                    overSheet = overSheet || editor.present && LocalLiquidGlassEnabled.current,
                    topicsExpanded = controls.topics,
                    onTopicsExpandedChange = { open ->
                        controls.showTopics(open, at = if (model.pinTarget == null) model.panel else null)
                    },
                    onTopicsOverlayVisibleChange = { controls.topicsVisible = it },
                    satelliteLoading = model.satellite && !model.mapReady,
                    onPreviewMapView = { controls.preview = it },
                    peekState = peek,
                    peekScope = peekScope,
                    sheetBounds = if (editor.present) null else sheetBehindBar,
                )
            }
        }
        AppearanceEditorHost(
            editor,
            model.settings,
            onClose = {
                model.settings.previewGlassAppearance(null)
                tuning = false
            },
        )
    }
}

/** Where the panel under Settings is in the stack, or -1 for the bare map. */
private fun Planner.levelBelowSettings(): Int =
    (stack.lastIndexOf(Panel.Settings) - 1 downTo 0).firstOrNull { !stack[it].overMap } ?: -1

@Composable
private fun StationNavigation(model: Planner, panel: Panel.Station) {
    val prefs = model.settings.prefs
    val fix = model.fix?.takeIf { it.ageMillis < 60_000 }
    var scanning by remember(panel) { mutableStateOf(false) }
    var sign by remember(panel) { mutableStateOf<String?>(null) }
    var recent by remember(panel) { mutableStateOf(model.recentSigns.take()) }
    LaunchedEffect(panel) {
        while (recent.isNotEmpty()) {
            val cutoff = recent.first().readMs + app.omniroute.santiago.indoor.RecentStationSigns.TTL_MS
            delay((cutoff - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0))
            recent = recent.drop(1)
        }
    }
    val board = remember(panel, sign) { app.omniroute.santiago.board.cachedSignDepartures(panel.id) }
    val localOnly = panel.localOnly || model.localSelection
    val day = model.active?.let { formatSwissDate(it.dep, "yyyy-MM-dd", "en") }
    val plans =
        rememberStationPlans(
            panel.boarding,
            panel.journey,
            panel.rides,
            rememberBoardingFormationSource(model.client, localOnly, wheelchair = prefs.wheelchair),
            StationRouter.Prefs(
                stepFree = prefs.needsStepFree,
                fewerStairs = prefs.fewerStairs,
                noEscalators = prefs.noEscalators,
                wheelchair = prefs.wheelchair,
                walkKmh = prefs.walkKmh,
                day = day,
            ),
        )
    val context = LocalContext.current
    val journeyWalk by
        produceState(panel.journeyWalk, panel) {
            if (value == null) value = layoutWalkFrom(context, model.client, fix?.point, panel.toQuay, prefs.options())
        }
    StationScreen(
        panel.id,
        panel.from,
        panel.to,
        prefs.needsStepFree,
        onBack = { model.back() },
        onDepartures = { model.openStationDepartures(panel.id) },
        modifier = Modifier.fillMaxSize(),
        from = panel.fromPoint ?: panel.fromQuay?.stationPoint(),
        to = panel.toPoint ?: panel.toQuay?.stationPoint(),
        fromSector = panel.fromSector,
        toSector = panel.toSector,
        fewerStairs = prefs.fewerStairs,
        noEscalators = prefs.noEscalators,
        wheelchair = prefs.wheelchair,
        walkKmh = prefs.walkKmh,
        day = day,
        firstPerson = prefs.firstPerson,
        here = fix?.let { StationPoint.Coordinate(it.point.lat, it.point.lon) },
        hereAccuracy = fix?.accuracy?.toDouble(),
        onScanSign = { scanning = true },
        signText = sign,
        onSignConsumed = { sign = null },
        boarding = plans.boarding,
        rides = rememberFormedRides(panel.rides, model.client, localOnly),
        boardPlan = plans.board,
        alightPlan = plans.alight,
        journeyWalk = journeyWalk,
        recentSigns = recent,
        departures = board,
        hereAgeMs = fix?.ageMillis,
    )

    // Keep the indoor filter, selected platforms and the current walking step
    // alive while reviewing a sign. Neither the image nor OCR text is saved.
    if (scanning)
        Dialog(
            onDismissRequest = { scanning = false },
            properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) {
            CameraScreen(
                model.client,
                null,
                0,
                fix?.point,
                model.heading,
                onStop = {},
                onTrip = {},
                onBack = { scanning = false },
                modifier = Modifier.fillMaxSize(),
                accuracyMeters = fix?.accuracy,
                positionAgeMillis = fix?.ageMillis,
                onSignText = {
                    sign = it
                    scanning = false
                },
            )
        }
}

/** How the planner stood when Search covered the map: it is still in sight while the two change places. */
private class PlannerLook(var pane: Dp, var end: Dp, var planOpen: Boolean, var journey: Boolean)

/**
 * Padding at the end that is read while laying out, so that animating [end] never recomposes [MapWorkspace]. It stays
 * one object while [end] does: a new one would lay out and draw the whole window again with every location fix.
 */
@Composable
private fun Modifier.animatedEndPadding(end: () -> Dp): Modifier =
    this then
        remember(end) {
            Modifier.layout { measurable, constraints ->
                val endPx = end().roundToPx().coerceAtLeast(0)
                val placeable = measurable.measure(constraints.offset(horizontal = -endPx))
                layout(constraints.constrainWidth(placeable.width + endPx), placeable.height) {
                    placeable.placeRelative(0, 0)
                }
            }
        }

/** The same at the top, for [MapButtons]. */
@Composable
private fun Modifier.animatedTopPadding(top: () -> Dp): Modifier =
    this then
        remember(top) {
            Modifier.layout { measurable, constraints ->
                val topPx = top().roundToPx().coerceAtLeast(0)
                val placeable = measurable.measure(constraints.offset(vertical = -topPx))
                layout(placeable.width, constraints.constrainHeight(placeable.height + topPx)) {
                    placeable.placeRelative(0, topPx)
                }
            }
        }

/**
 * The map with its controls and sheet. While [covered] it asks for nothing new and shows the bare map, unless it is
 * [inSight]: then everything on it is drawn as before. [previewing]: only for the look of the controls. [level] is
 * where [panel] is in the stack, which is not the top while Settings slides over it. [barExit]: what is left of the
 * bottom bar, null while it is there.
 */
@Composable
private fun MapWorkspace(
    model: Planner,
    panel: Panel?,
    follow: FollowState?,
    dark: Boolean,
    mapState: SantiagoMapState,
    controls: MapControls,
    windowWidth: Dp,
    windowHeight: Dp,
    covered: Boolean,
    transparentCover: Boolean,
    keepSurface: Boolean,
    shell: SearchShellState,
    searchOpen: Boolean,
    inSight: Boolean,
    previewing: Boolean,
    level: Int,
    barExit: GlassExit?,
) {
    val hidden = covered && !inSight
    val sheetFraction =
        if (level in 0 until model.stack.lastIndex) model.stack.fractionAt(level) else model.sheetFraction
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val prefs = model.settings.prefs
    val addons = model.settings.addons
    val addon = (panel as? Panel.Addon)?.id
    val hiking = addon == "hiking"
    val sports = addon == "ski" || addon == "mtb"
    val community = addon == "events" || addon == "places"
    val enteringPin = model.pinTarget != null
    val guidance = follow?.takeIf { panel == Panel.FollowRide }
    val join = model.joinPreview
    val shownJourney = if (sports || hiking) null else guidance?.journey ?: join?.shown(follow) ?: model.active
    val fix = model.fix
    val exploring = model.explorer.active
    var terrainBounds by remember(model.terrainOpen) { mutableStateOf<BBox?>(null) }
    val viewingSearch = panel is Panel.Search || panel is Panel.Info && model.stack.getOrNull(level - 1) is Panel.Search
    // Threshold crossings only: pan/zoom camera frames must not recompose MapWorkspace.
    val overlayZoom by remember(model) { derivedStateOf { model.zoom >= 12.5 } }
    val liveZoom by remember(model) { derivedStateOf { model.zoom >= 10.2 } }
    val overlays =
        model.settings.overlays &&
            model.destination == null &&
            overlayZoom &&
            !enteringPin &&
            panel != Panel.FollowRide &&
            !viewingSearch
    val live =
        if (model.terrainOpen) prefs.liveVehicles && terrainBounds != null
        else exploring || (prefs.liveVehicles && liveZoom && !sports && !hiking)
    val home = panel == null && !enteringPin
    val pinDrag =
        rememberPinDragController(
            onDragStart = {
                controls.dismiss()
                mapState.popup.dismiss()
                model.mapGesture()
            },
            onEdgePan = mapState::panBy,
            onDrop = { start, tip -> mapState.unproject(tip)?.let { model.dropped(it, start) } },
        )
    val showBar = home || panel == Panel.Results || panel == Panel.Details || exploring || guidance != null
    val topBarKind =
        when {
            exploring -> 1
            guidance != null -> 2
            showBar -> 3
            else -> 0
        }
    var barHeight by
        remember(topBarKind) {
            mutableStateOf(
                when (topBarKind) {
                    1 -> 188.dp
                    2 -> 54.dp
                    3 -> 46.dp
                    else -> 0.dp
                },
            )
        }
    val alternative = prefs.alternativeSettings
    val dockHeight = if (alternative && !sports && !enteringPin && !exploring) BarSpace else 0.dp
    // Only remember an explicit request to edit the empty planner. A full sheet
    // removes PlannerBar from composition, so it cannot reset this on Close.
    val showingJourney = panel == Panel.Results || panel == Panel.Details
    var planning by remember(showingJourney) { mutableStateOf(false) }
    val hasPlan = model.origin != null || model.onboard != null || model.destination != null || model.time != null
    val planOpen = planning || hasPlan || showingJourney
    var sportsHeight by remember { mutableStateOf(0.dp) }
    var mapTap by remember(addon) { mutableStateOf<SportsMapTap?>(null) }
    var skiFrom by remember(addon) { mutableStateOf<Place?>(null) }
    var skiTo by remember(addon) { mutableStateOf<Place?>(null) }
    // During typing the dropdown owns the results. Only publish the list when
    // the person asks to see it on the map. An individual card gets one badge.
    val directPins = home && !exploring && overlays
    val searchPins = viewingSearch && (model.category != null || panel is Panel.Info)
    val dropdown = viewingSearch && model.category == null
    val overlayPins =
        remember(model.pins, model.community, community, sports, hiking, overlays, directPins, dropdown) {
            when {
                hiking || sports || dropdown -> emptyList()
                directPins || community || !overlays -> model.pins
                else -> (model.pins + model.community).distinctBy { it.id.ifBlank { it.name } }
            }
        }

    // Terrain and the line explorer already keep their own stable search areas.
    val fixedArea = exploring || model.terrainOpen
    // Whoever reads on in a sheet up to the top sees no vehicles, so the radio may rest. They are asked for again as
    // soon as the sheet comes down.
    val sheetHides = sheetHidesMap(panel, exploring, windowWidth.value, sheetFraction)
    var reading by remember { mutableStateOf(false) }
    LaunchedEffect(sheetHides) {
        if (sheetHides) delay(10_000)
        reading = sheetHides
    }
    val localOnly = model.privateViewport || fix != null || follow != null || join != null
    LaunchedEffect(live, fixedArea, lifecycle, covered || reading, localOnly) {
        if (covered || reading) return@LaunchedEffect
        if (!live) {
            model.live = null
            model.liveError = false
            return@LaunchedEffect
        }
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val viewport = VehicleViewport()
            snapshotFlow { if (model.terrainOpen) terrainBounds else model.explorer.queryBounds(model.bounds) }
                .map { if (fixedArea) it else viewport.cover(it) }
                .distinctUntilChanged()
                .collectLatest { box ->
                    if (box == null) {
                        model.live = null
                        model.liveError = false
                    } else {
                        delay(300)
                        model.vehicles(box, localOnly = localOnly)
                    }
                }
        }
    }
    val eventWords = if (overlays && addons["events"] == true) currentTranslationSnapshot().words else emptyMap()
    val layers =
        if (overlays && (addons["events"] == true || addons["places"] == true)) rememberCommunityLayers(context)
        else null
    LaunchedEffect(community, addons, sports, hiking, layers, eventWords, covered) {
        if (covered) return@LaunchedEffect
        if (community || sports || hiking) return@LaunchedEffect
        val events = addons["events"] == true && layers?.events == true
        val places = addons["places"] == true && layers?.places == true
        if (!events && !places) {
            model.community = emptyList()
            return@LaunchedEffect
        }
        // A switch click refreshes the current viewport immediately, even with
        // the picker still open. Only subsequent camera changes need debouncing.
        var first = true
        snapshotFlow { model.bounds }
            .collectLatest { box ->
                if (!first || box == null) delay(180)
                first = false
                model.community = communityPins(context, model.center, box, events, places, eventWords)
            }
    }
    LaunchedEffect(guidance?.position, guidance?.bearing, model.lockPosition, model.faceForward) {
        if (guidance != null && model.lockPosition && guidance.position != null) {
            model.move(
                guidance.position,
                if (guidance.onBoard) 15.5 else 17.5,
                if (model.faceForward) guidance.bearing?.toDouble() else 0.0,
            )
        }
    }

    fun tapped(point: Coord) {
        model.cancelNearestBoard()
        when {
            controls.menu || controls.topics -> controls.dismiss()
            mapState.popup.point != null -> mapState.popup.dismiss()
            exploring -> model.explorer.close()
            enteringPin -> model.dropped(point, model.pinTarget)
            sports -> mapTap = SportsMapTap((mapTap?.id ?: 0L) + 1, point)
            panel is Panel.Info || panel is Panel.Board -> model.back()
            panel == Panel.Results || panel == Panel.Details ->
                if (model.sheetFraction > .18f) model.collapse() else model.expand()
            panel == null && planning && !hasPlan -> planning = false
            // Long press offers a choice without changing the current trip.
            panel == null -> Unit
        }
    }
    fun select(place: Place) {
        model.cancelNearestBoard()
        when {
            controls.menu || controls.topics -> controls.dismiss()
            sports -> tapped(place.pos)
            home && !exploring && overlays && isCommunityPin(place) -> mapState.popup.show(place)
            else -> model.placeTapped(place)
        }
    }

    Box(Modifier.fillMaxSize()) {
        val density = LocalDensity.current
        val system = WindowInsets.safeDrawing.asPaddingValues()
        val status = system.calculateTopPadding()
        val navigation = system.calculateBottomPadding()
        val compact = windowWidth >= 700.dp
        // In landscape keep the list beside the map. Reducing the map's viewport also
        // makes route fitting, taps and viewport searches use only the visible region.
        val side = compact && !enteringPin && !exploring && panel != null && !sports && sheetFraction > .18f
        val barInset = if (side) 0.dp else dockHeight
        val usable = (windowHeight - status - navigation - barInset).coerceAtLeast(100.dp)
        val pane = if (side) minOf(windowWidth * .46f, 425.dp) else 0.dp
        val inset =
            if (side) pane + system.calculateStartPadding(androidx.compose.ui.platform.LocalLayoutDirection.current)
            else 0.dp
        val top =
            when {
                enteringPin -> 68.dp
                showBar -> barHeight + 18.dp
                else -> 0.dp
            }
        val peek =
            when (panel) {
                Panel.Results,
                Panel.Details,
                Panel.FollowRide -> 116f + 42f * (density.fontScale - 1f).coerceIn(0f, 1f)
                else -> 115f
            }
        val followPanel = panel == Panel.FollowRide
        val middle =
            if (!compact && (panel == Panel.Results || panel == Panel.Details))
                journeyMiddleFraction(usable.value, peek, top.value)
            else .5f
        val stops =
            remember(usable, peek, followPanel, middle) {
                // The web sheet rests halfway up the screen during navigation, leaving
                // room for the full next instruction above the pinned action buttons.
                SheetPositions(usable.value, peek, middle, if (followPanel) 74f else 12f)
            }
        val sheet =
            when {
                exploring || side || home || enteringPin -> 0.dp
                sports -> sportsHeight
                else -> stops.height(sheetFraction).dp
            }
        val bottom = sheet + navigation + barInset
        val room = ((usable - sheet - top).value / 62f).toInt()
        val safeHorizontalInsets =
            system.calculateLeftPadding(androidx.compose.ui.unit.LayoutDirection.Ltr) +
                system.calculateRightPadding(androidx.compose.ui.unit.LayoutDirection.Ltr)
        val mapSafeWidth = (windowWidth - pane - safeHorizontalInsets).coerceAtLeast(0.dp)
        val topBarVisible = exploring || guidance != null || (showBar && (side || home || sheetFraction < .8f))
        val visibleTopChrome =
            when {
                enteringPin -> 68.dp
                topBarVisible -> barHeight + 18.dp
                else -> 0.dp
            }
        val hikingLayer = hiking && model.hikePins == null
        val topicsOverlayVisible = controls.topics || controls.topicsVisible
        val topicsOverlapsStart = topicsPopoverOverlapsStartEdge(mapSafeWidth, density.fontScale)
        val activeTopicsOverlayHeight =
            if (topicsOverlayVisible) {
                (controls.topicsBarHeightFromNav - barInset).coerceAtLeast(0.dp)
            } else {
                0.dp
            }
        val attributionPlacement =
            resolveMapAttributionPlacement(
                opaqueCovered = hidden && !transparentCover,
                topicsOverlayVisible = topicsOverlayVisible,
                usableHeight = usable,
                sheetHeight = sheet,
                topChromeHeight = visibleTopChrome,
                hiking = hikingLayer,
                fontScale = density.fontScale,
                topicsPopoverOverlapsStart = topicsOverlapsStart,
                topicsOverlayHeight = activeTopicsOverlayHeight,
            )
        val elevateBottomAttribution =
            controls.topics && !covered && attributionPlacement == MapAttributionPlacement.BottomStart
        DisposableEffect(controls) {
            onDispose { controls.attributionOverlay = null }
        }
        // Android Studio previews have no OpenGL context or native MapLibre library.
        if (!LocalInspectionMode.current)
            key(model.retryMap) {
                val gpsCourse = if (guidance?.gps == true) fix?.course else null
                val headingProvider =
                    remember(model, gpsCourse) {
                        { gpsCourse ?: model.heading }
                    }
                SantiagoMap(
                    state = mapState,
                    publicView = !localOnly,
                    explorer = model.explorer,
                    selectedPlace = (panel as? Panel.Addon)?.selected ?: (panel as? Panel.Info)?.place,
                    platformStationId = (panel as? Panel.Board)?.station?.id,
                    selectedPlatform = (panel as? Panel.Board)?.filter,
                    modifier =
                        Modifier.padding(start = inset).fillMaxSize().onGloballyPositioned {
                            pinDrag.updateMapBounds(it.boundsInRoot())
                        },
                    dark = dark,
                    satellite = controls.preview ?: model.satellite,
                    foreground = (!covered || keepSurface) && !model.terrainOpen,
                    covered = hidden && !transparentCover,
                    origin =
                        when {
                            sports -> skiFrom
                            hiking -> model.hikePins?.start
                            else -> join?.from ?: model.origin
                        },
                    destination =
                        when {
                            sports -> skiTo
                            hiking -> model.hikePins?.end
                            else -> join?.to ?: model.destination
                        },
                    hikePins = model.hikePins.takeUnless { sports },
                    journey = shownJourney,
                    friend = join?.friend,
                    vias = if (sports || hiking || join != null) emptyList() else model.askedVias,
                    trip = model.trip.takeIf { panel is Panel.TripInfo },
                    userLocation = fix?.point,
                    headingProvider = headingProvider,
                    follow = guidance,
                    onFollowVehicle = { model.tell(it) },
                    accuracy = guidance?.accuracyM ?: fix?.accuracy,
                    vehicles = if (live && !model.terrainOpen) model.live?.vehiclesList.orEmpty() else emptyList(),
                    places = overlayPins,
                    communityPins = if (directPins) model.community else emptyList(),
                    searchPins = searchPins,
                    camera = model.camera,
                    topInset = status + top,
                    bottomInset = bottom,
                    sheetHeight = if (sheet > 0.dp) bottom else 0.dp,
                    showAttribution = attributionPlacement == MapAttributionPlacement.BottomStart,
                    renderAttribution =
                        attributionPlacement == MapAttributionPlacement.BottomStart && !elevateBottomAttribution,
                    onTap = ::tapped,
                    onPlace = ::select,
                    onVehicle = { if (!enteringPin) model.inspectVehicle(it) },
                    onViewport = { box, zoom ->
                        model.bounds = box
                        model.zoom = zoom
                    },
                    onGesture = {
                        controls.dismiss()
                        model.mapGesture()
                    },
                    onFailure = { model.mapError = it },
                    onLongPress = { point ->
                        when {
                            pinDrag.isDragging -> Unit
                            sports -> tapped(point)
                            enteringPin -> model.dropped(point, model.pinTarget)
                            exploring -> Unit
                            !point.inSwitzerland() -> model.tell("Pins can only be placed in Switzerland.")
                            else -> {
                                controls.dismiss()
                                mapState.popup.press(point)
                            }
                        }
                    },
                    onMapReady = {
                        model.mapReady = true
                        model.mapError = null
                    },
                    onCameraChanged = { point, zoom, bearing, pitch ->
                        model.center = point
                        model.zoom = zoom
                        model.bearing = bearing
                        model.tilt = pitch
                    },
                    trails = model.trails,
                    onPlatform = { stop, platform ->
                        if (enteringPin || sports) select(stop) else model.show(stop, platform)
                    },
                    onBaseStop =
                        if (enteringPin || sports || exploring || controls.menu || controls.topics) null
                        else model::mapStation,
                    onPinMove = if (sports || hiking || join != null) null else model::movePin,
                    vehicleTime = model.live?.t,
                    rotateGestures = prefs.twoFingerTurn,
                    activeLeg = model.highlightedLeg,
                    buildings = prefs.buildings3d,
                    hiking = hiking && model.hikePins == null,
                    stations3d = prefs.stations3dMap && addons["station-3d"] == true,
                )
            }
        // Right on the map whose glass they stand on: Search, sheets and every fresh control come over them.
        val controlsExit = rememberGlassExit()
        if (hidden) {
            controlsExit.follow(false, handOver = transparentCover && !model.terrainOpen) {
                controlsInk(shell.progress)
            }
            GlassExitGhost(controlsExit, shell)
        }
        if (barExit != null) GlassExitGhost(barExit, shell)
        // Search hides the map controls but leaves the map visible through its
        // transparent page. Keep the clock and gesture handle clear of labels.
        MapSystemBars()
        val floatingWidth = if (compact) 420.dp else 700.dp
        val separateColumn = compact && mapSafeWidth >= floatingWidth + 80.dp
        val reduced = rememberReducedMotion()
        val sharesControlsColumn = exploring || guidance != null || (alternative && !planOpen)
        val rightState =
            animateDpAsState(
                if (separateColumn || sharesControlsColumn) 12.dp else 68.dp,
                tween(if (reduced) 0 else 200, easing = PageEase),
                label = "Space beside search",
            )
        val reportBar = Modifier.onSizeChanged {
            val measured = with(density) { it.height.toDp() }
            // Ignore sub-pixel dp rounding (e.g. 46dp -> 121px -> 46.095dp at 420dpi) so initial layout
            // does not recompose MapWorkspace or trigger a 280ms controls animation on cold start.
            if (abs(measured.value - barHeight.value) >= 0.5f) barHeight = measured
        }
        // The planner and Search share one plate. It is composed here, whether the map is covered or not, so that
        // its glass is the same surface all the way into Search and back.
        val plannerShown = !hidden && topBarVisible && !exploring && guidance == null && join == null
        val editorSide = if (previewing) appearanceSheetSide(windowWidth, windowHeight, safeHorizontalInsets) else 0.dp
        val look = remember {
            PlannerLook(pane, Snapshot.withoutReadObservation { rightState.value }, planOpen, showingJourney)
        }
        if (!hidden) {
            look.pane = pane
            look.planOpen = planOpen
            look.journey = showingJourney
            SideEffect { shell.anchored = plannerShown }
        }
        val plannerOpen = look.planOpen
        val plannerJourney = look.journey
        if (plannerShown || searchOpen || shell.visible)
            Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                SearchShell(
                    shell = shell,
                    live = (!hidden || transparentCover) && !model.terrainOpen,
                    dragging = { pinDrag.isDragging },
                    modifier =
                        Modifier.align(if (compact) Alignment.TopStart else Alignment.TopCenter)
                            .padding(start = look.pane)
                            .padding(start = 12.dp, top = 12.dp)
                            .animatedEndPadding {
                                if (hidden) look.end else maxOf(rightState.value, editorSide).also { look.end = it }
                            }
                            .widthIn(max = floatingWidth)
                            .fillMaxWidth(),
                    planner =
                        if (plannerShown || covered && shell.anchored && !shell.settledOpen) {
                            {
                                PlannerBar(
                                    model,
                                    reportBar,
                                    planExpanded = plannerOpen,
                                    onPlanExpandedChange = { planning = it },
                                    pinDrag = pinDrag,
                                    shell = shell,
                                    journeyMode = plannerJourney,
                                )
                            }
                        } else null,
                )
            }
        if (hidden) {
            SideEffect {
                if (controls.attributionOverlay != null) controls.attributionOverlay = null
            }
            return@Box
        }
        Box(Modifier.fillMaxSize().safeDrawingPadding()) {
            val bar =
                Modifier.align(if (compact) Alignment.TopStart else Alignment.TopCenter)
                    .padding(start = pane)
                    .padding(start = 12.dp, top = 12.dp)
                    .animatedEndPadding { rightState.value }
                    .widthIn(max = floatingWidth)
                    .fillMaxWidth()
                    .then(reportBar)
            if (exploring) {
                val localTrip = if (panel is Panel.Board || panel is Panel.TripInfo) model.localSelection else localOnly
                VehicleExplorerCard(
                    model.explorer,
                    model.client,
                    model.live,
                    model.center,
                    model.bounds,
                    fix?.takeIf { it.current }?.point,
                    { id, date -> model.ride(id, date, localOnly = localTrip) },
                    { model.show(it, localOnly = localTrip) },
                    bar,
                    localOnly = localTrip,
                )
            } else if (guidance != null)
                JourneyProgressPill(
                    guidance,
                    onEdit = { openGuidanceDetails(model, guidance) },
                    onTimeClick = { arrive ->
                        val seconds =
                            if (arrive) guidance.arrivalMs?.let { (it / 1000).toInt() } ?: guidance.journey.shownArr
                            else guidance.journey.dep
                        model.editJourneyTime(seconds, arrive, guidance)
                    },
                    onLegClick = { model.focusLeg(it) },
                    modifier = bar,
                )
            if (home && !exploring && follow != null && !previewing) {
                FilledTonalButton(
                    onClick = { model.openGuidance() },
                    modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = dockHeight + 32.dp),
                ) {
                    Icon(Icons.Rounded.Navigation, null)
                    Spacer(Modifier.width(8.dp))
                    Text(tr("Resume"))
                }
            }
            if (enteringPin)
                Surface(
                    modifier = Modifier.padding(12.dp).align(Alignment.TopCenter),
                    shape = RoundedCornerShape(25.dp),
                    shadowElevation = 5.dp,
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        ActionIcon(Icons.Rounded.Close, "Cancel") { model.back() }
                        Text(
                            tr(
                                when {
                                    model.pinRole == VIA_ROLE -> "Tap the map to set the via stop"
                                    model.pinTarget == true -> "Choose a starting point"
                                    else -> "Choose a destination"
                                },
                            ),
                            modifier = Modifier.padding(end = 16.dp),
                        )
                    }
                }
            if (controls.menu)
                Box(
                    Modifier.fillMaxSize()
                        .clickable(indication = null, interactionSource = null) {
                            controls.dismiss()
                        }
                        .clearAndSetSemantics {},
                )
            val warning =
                when {
                    model.waitingFor != null -> "Waiting for your location"
                    model.mapError == NO_MAP_RUNTIME -> NO_MAP_RUNTIME
                    model.mapError != null -> "Could not load the map. Check your connection."
                    (panel == Panel.Results || panel == Panel.Details) && model.liveStaleAt != null ->
                        tr("Last live update {1}")
                            .replace(
                                "{1}",
                                formatted((EngineClock.fromPhone(model.liveStaleAt!!) / 1000L).toInt(), "HH:mm"),
                            )
                    live && model.liveError -> "Live vehicles are unavailable"
                    else -> null
                }
            val activeWarning = warning?.takeIf { room > 0 }
            val warningVisible = activeWarning != null
            var warningHeight by remember(warningVisible) { mutableStateOf(if (warningVisible) 44.dp else 0.dp) }
            val warningTop = top + 5.dp
            val controlsPlacement =
                resolveMapControlsTop(
                    topBarVisible = topBarVisible,
                    separateColumn = separateColumn,
                    sharesHorizontalSpan = sharesControlsColumn,
                    barHeight = barHeight,
                    gap = if (exploring || guidance != null) 10.dp else 8.dp,
                    warningVisible = warningVisible,
                    warningTop = warningTop,
                    warningHeight = warningHeight,
                    usableHeight = usable,
                    sheetHeight = sheet,
                )
            val controlsTopState =
                animateDpAsState(
                    targetValue = controlsPlacement.top,
                    animationSpec = tween(if (reduced) 0 else 280, easing = PageEase),
                    label = "Map control position",
                )
            // The control column sits beside the planner. Subtracting the planner
            // height again put Locate on top of Swap when the chips wrapped.
            val controlsHeight = usable - sheet - controlsPlacement.top
            // Search's results stood where these are. They come back once the results have made room.
            // MapButtons goes by the panel in front: under Settings it would add Locate to a ride that has none.
            val ridden = covered && guidance != null
            // In the appearance preview they do nothing, so they give way wherever the editor would cut into them.
            val underEditor =
                previewing &&
                    !mapButtonsClearOfEditor(
                        windowWidth,
                        windowHeight,
                        bottom = status + controlsPlacement.top + if (alternative) 98.dp else 152.dp,
                    )
            // Back before their picture was gone, they take its place at once and go on from its opacity.
            val buttonsShown =
                !ridden &&
                    !underEditor &&
                    (!shell.coversControls || controlsExit.visible) &&
                    controlsHeight >= 44.dp &&
                    (!sports || room >= 2)
            controlsExit.follow(buttonsShown)
            val buttonsWhole by
                remember(shell, controlsExit) {
                    derivedStateOf { mayHaveGlass(maxOf(controlsInk(shell.progress), controlsExit.ink)) }
                }
            if (buttonsShown)
                GlassExitScope(controlsExit) {
                    MapButtons(
                        model,
                        Modifier.align(Alignment.TopEnd)
                            .padding(end = 12.dp)
                            .animatedTopPadding { controlsTopState.value }
                            .underSearch(shell)
                            .graphicsLayer {
                                compositingStrategy = CompositingStrategy.ModulateAlpha
                                alpha = maxOf(controlsInk(shell.progress), controlsExit.ink)
                            }
                            .glassExitPicture(controlsExit),
                        menuExpanded = controls.menu,
                        onMenuExpandedChange = { controls.menu = it },
                        availableHeight = controlsHeight,
                        liveBackdrop = !LocalLiquidGlassEnabled.current || buttonsWhole,
                        levelsProvider = { mapState.levels },
                        onToggleLevels = { mapState.toggleLevelsExpanded() },
                        onChooseLevel = { mapState.chooseLevel(it) },
                        onCloseLevels = { mapState.closeLevelsExpanded() },
                    )
                }
            val activeSatellite = controls.preview ?: model.satellite
            val nextAttributionOverlay =
                when {
                    attributionPlacement == MapAttributionPlacement.TopStart -> {
                        val topSlotFloor =
                            if (activeTopicsOverlayHeight > 0.dp) {
                                minOf(usable - sheet, usable - activeTopicsOverlayHeight)
                            } else {
                                usable - sheet
                            }
                        val relocatedTop =
                            resolveRelocatedAttributionTop(
                                visibleTopChrome = visibleTopChrome,
                                topSlotFloor = topSlotFloor,
                                attributionHeight = mapAttributionHeightDp(hikingLayer, density.fontScale),
                                warningBottom = if (warningVisible) warningTop + warningHeight else 0.dp,
                            )
                        AttributionOverlaySpec(
                            placement = MapAttributionPlacement.TopStart,
                            dark = dark || activeSatellite,
                            hiking = hikingLayer,
                            relief = !activeSatellite,
                            pane = pane,
                            topOffset = relocatedTop,
                            bottomInset = bottom,
                        )
                    }
                    elevateBottomAttribution ->
                        AttributionOverlaySpec(
                            placement = MapAttributionPlacement.BottomStart,
                            dark = dark || activeSatellite,
                            hiking = hikingLayer,
                            relief = !activeSatellite,
                            pane = pane,
                            topOffset = 0.dp,
                            bottomInset = bottom,
                        )
                    else -> null
                }
            SideEffect {
                if (controls.attributionOverlay != nextAttributionOverlay) {
                    controls.attributionOverlay = nextAttributionOverlay
                }
            }
            if (activeWarning != null) {
                val targetControlsHeight = usable - sheet - controlsPlacement.top
                val warningEnd =
                    if (controlsPlacement.warningSharesBand) {
                        if (!alternative && targetControlsHeight < 98.dp) 122.dp else 68.dp
                    } else {
                        16.dp
                    }
                Surface(
                    Modifier.align(Alignment.TopCenter)
                        .padding(top = warningTop, start = pane + 16.dp, end = warningEnd)
                        .onSizeChanged {
                            val measured = with(density) { it.height.toDp() }
                            if (measured != warningHeight) warningHeight = measured
                        },
                    shape = RoundedCornerShape(16.dp),
                    shadowElevation = 5.dp,
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            tr(activeWarning),
                            Modifier.weight(1f, fill = false).padding(12.dp).semantics {
                                liveRegion = LiveRegionMode.Polite
                            },
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        if (model.waitingFor != null) ActionIcon(Icons.Rounded.Close, "Cancel") { model.back() }
                        else if (model.mapError == NO_MAP_RUNTIME) {
                            if (home && !exploring)
                                TextButton(onClick = model::launchDepartures) { Text(tr("Departures")) }
                        } else if (model.mapError != null)
                            TextButton(
                                onClick = {
                                    model.mapError = null
                                    model.retryMap++
                                    model.move(model.center, model.zoom, model.bearing, model.tilt, animate = false)
                                },
                            ) {
                                Text(tr("Retry"))
                            }
                    }
                }
            }
            if (sports) {
                val selectedSport = panel
                val next = selectedSport.transport
                key(selectedSport.sportsMemory) {
                    SportsSheet(
                        addon == "mtb",
                        model.center,
                        model.bounds,
                        { model.trails = it },
                        model::sportDirections,
                        { model.back() },
                        Modifier.fillMaxSize(),
                        fix?.point,
                        mapTap,
                        onFit = { model.fitArea(it) },
                        onEnds = { a, b ->
                            skiFrom = a
                            skiTo = b
                        },
                        onHeight = { sportsHeight = it },
                        trip = selectedSport.sportsTrip,
                        onTransport =
                            if (next == null) null
                            else {
                                { model.transportConnection(selectedSport) }
                            },
                        transportTime = next?.let { formatted(it.dep, "HH:mm") }.orEmpty(),
                        memory = selectedSport.sportsMemory,
                        skiDay =
                            if (addon == "ski")
                                app.omniroute.santiago.sports.SkiDayHost(
                                    model.client,
                                    model.settings.prefs.options(),
                                    model.settings.prefs.lessOutside,
                                    model.origin,
                                    model::showSkiJourney,
                                )
                            else null,
                    )
                }
            }
        }
        if (!sports) {
            val layoutDirection = androidx.compose.ui.platform.LocalLayoutDirection.current
            Box(
                Modifier.fillMaxSize()
                    .padding(
                        top = status,
                        start = system.calculateStartPadding(layoutDirection),
                        end = system.calculateEndPadding(layoutDirection),
                    ),
            ) {
                val category = if (viewingSearch) rememberCategoryPage(model) else null
                val sheetBottom = barInset + navigation
                val target =
                    panel
                        ?.takeUnless { exploring }
                        ?.let {
                            val catPage = if (it is Panel.Search) category else null
                            remember(it, sheetFraction, stops, pane, sheetBottom, catPage) {
                                SheetTarget(it, sheetFraction, stops, pane, sheetBottom, categoryPage = catPage)
                            }
                        }
                MapSheet(
                    target,
                    onAdjust = { if (panel == model.panel) model.sheetFraction = it },
                    pinDrag = pinDrag,
                    onSurfaceBounds = { controls.sheetBounds = it },
                ) { current, modifier ->
                    SheetBody(model, current, follow, modifier, mapState.hills.map)
                }
            }
        }
        if (home && !exploring && overlays && !controls.menu && !controls.topics && !previewing) {
            PinPreview(model, mapState.popup, top = top, bottom = barInset + 18.dp)
        }
        if (!exploring && !sports && !enteringPin && !controls.menu && !controls.topics && !previewing) {
            key(panel) {
                MapPressMenu(
                    model,
                    mapState.popup,
                    top = top,
                    bottom = sheet + barInset + 8.dp,
                    modifier = Modifier.padding(start = inset).fillMaxSize(),
                )
            }
        }
        PinDragOverlay(pinDrag)
        // Retain the map and the open sport or hiking sheet so their selected trail survives.
        // A separate window also keeps the two OpenGL surfaces from occluding one another.
        if (model.terrainOpen && !LocalInspectionMode.current) {
            Dialog(
                onDismissRequest = { model.terrainOpen = false },
                properties =
                    DialogProperties(
                        usePlatformDefaultWidth = false,
                        decorFitsSystemWindows = false,
                        dismissOnClickOutside = false,
                    ),
            ) {
                TerrainScreen(
                    model.center,
                    model.zoom,
                    model.bearing,
                    model.satellite,
                    model.trails,
                    shownJourney,
                    guidance?.position ?: fix?.takeIf { it.current }?.point,
                    onBack = { model.terrainOpen = false },
                    modifier = Modifier.fillMaxSize(),
                    initialPitch = model.tilt.takeIf { it > 10.0 } ?: 55.0,
                    buildings = prefs.buildings3d,
                    onBoard = guidance?.onBoard == true,
                    traffic = if (live) model.live else null,
                    tunnels = mapState.tunnelSnapshot(),
                    focusTripId =
                        guidance?.let {
                            it.journey.legsList.getOrNull(it.legIndex)?.takeIf { leg -> leg.hasRide() }?.ride?.tripId
                        },
                    onStation = { station -> model.show(station) },
                    onTrafficBounds = if (prefs.liveVehicles) { area -> terrainBounds = area } else null,
                    publicView = !localOnly,
                    onSatelliteChange = model::selectMap,
                    onCameraChange = { point, zoom, heading ->
                        model.move(point, zoom, heading, model.tilt, animate = false)
                    },
                )
            }
        }
    }
}

/**
 * Soft theme-matched vertical fade behind the opt-in Liquid Glass bottom bar over Settings and opaque portrait sheets
 * so scrolling rows feather out smoothly instead of looking abruptly severed around the floating capsule.
 * Non-interactive and hidden from accessibility.
 */
@Composable
private fun BarBottomScrim(
    color: Color,
    fadeAboveBar: Dp,
    modifier: Modifier = Modifier,
    peakAlpha: Float = 0.96f,
) {
    val navBottom = WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
    val barZone = MAP_BAR_HEIGHT + MAP_BAR_BOTTOM_MARGIN + navBottom
    val totalHeight = barZone + fadeAboveBar
    val totalDp = totalHeight.value.coerceAtLeast(1f)
    val fadeStop = (fadeAboveBar.value / totalDp).coerceIn(0.05f, 0.5f)
    val midBarStop = ((fadeAboveBar.value + MAP_BAR_HEIGHT.value * 0.45f) / totalDp).coerceIn(fadeStop + 0.05f, 0.92f)
    val brush =
        remember(color, fadeStop, midBarStop, peakAlpha) {
            Brush.verticalGradient(
                0f to color.copy(alpha = 0f),
                fadeStop to color.copy(alpha = peakAlpha * 0.42f),
                midBarStop to color.copy(alpha = peakAlpha * 0.92f),
                1f to color.copy(alpha = peakAlpha),
            )
        }
    Box(
        modifier =
            modifier
                .fillMaxWidth()
                .height(totalHeight)
                .background(brush)
                .testTag(BAR_BOTTOM_SCRIM_TAG)
                .clearAndSetSemantics { hideFromAccessibility() },
    )
}

private fun Planner.fitArea(box: BBox) {
    val sw = box.southWest
    val ne = box.northEast
    val span = maxOf(abs(ne.lat - sw.lat) * 1.55, abs(ne.lon - sw.lon), .0002)
    move(
        coord((ne.lat + sw.lat) / 2, (ne.lon + sw.lon) / 2),
        log2(185.0 / span).coerceIn(6.0, 17.0),
        direction = 0.0,
        pitch = 0.0,
    )
}

@Composable
private fun SheetBody(model: Planner, target: SheetTarget, follow: FollowState?, content: Modifier, hillMap: HillMap?) {
    val panel = target.panel
    when (panel) {
        Panel.Stations3d -> Stations3dSheet(model, content)
        Panel.Nearby -> NearbySheet(model, content)
        Panel.Onboard -> OnboardSheet(model, content)
        Panel.Time -> Unit // TravelTimeOverlay
        Panel.Results -> ResultsScreen(model, content)
        Panel.Details -> DetailScreen(model, follow, content)
        Panel.FollowRide -> Guidance(model, follow, content, hillMap)
        is Panel.Info -> PlaceSheet(model, panel.place, content)
        is Panel.Board -> Board(model, panel, content)
        is Panel.TripInfo -> TripInfo(model, panel, content)
        is Panel.Search -> SearchScreen(model, panel, content, target.categoryPage?.category, target.categoryPage)
        is Panel.Addon ->
            when (panel.id) {
                "station-3d" -> ModelList(model, content)
                "hiking" ->
                    HikingSheet(
                        model.center,
                        model.bounds,
                        onRoutes = {
                            val first = model.trails.isEmpty()
                            model.trails = it
                            if (first && it.isNotEmpty()) model.move(fit = true)
                        },
                        onDirections = { model.choose(it) },
                        onClose = { model.back() },
                        modifier = content,
                        language = model.settings.language,
                        initialHikeId = panel.hikeId,
                        fix =
                            model.fix
                                ?.takeIf { it.current }
                                ?.let {
                                    app.omniroute.santiago.hiking.HikeFix(it.point, it.accuracy, it.elapsed)
                                },
                        walkKmh = model.settings.prefs.walkKmh,
                        onEndpoints = { start, end ->
                            model.hikePins = if (start != null && end != null) HikePins(start, end) else null
                        },
                        onScrubMarker = { at -> model.hikePins = model.hikePins?.copy(cursor = at) },
                    )
                "events",
                "places" ->
                    CommunitySheet(
                        panel.id == "events",
                        model.center,
                        model.bounds,
                        onPlaces = { model.pins = it },
                        onDirections = { model.choose(it) },
                        onClose = { model.back() },
                        modifier = content,
                        selected = panel.selected,
                        newcomer = model.settings.prefs.newcomer,
                        seedPins = model.community,
                        onNewcomer = { model.settings.update(model.settings.prefs.copy(newcomer = it)) },
                    )
                else -> Unit
            }
        else -> Unit
    }
}
