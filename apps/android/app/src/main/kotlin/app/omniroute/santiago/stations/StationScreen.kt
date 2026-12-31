package app.omniroute.santiago.stations

import android.opengl.GLSurfaceView
import android.os.Handler
import android.os.Looper
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateRotation
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Train
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.indoor.IndoorStation
import app.omniroute.santiago.indoor.RecentSign
import app.omniroute.santiago.indoor.SignMatch
import app.omniroute.santiago.indoor.rememberIndoorStation
import app.omniroute.santiago.ui.MapSystemBars
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.tan
import kotlinx.coroutines.delay

private val LightBackdrop = Color(0xFFF3F1EC)
private val DarkBackdrop = Color(0xFF141518)

/**
 * The 3D view of a station with the walk through it, full screen.
 *
 * @param stationId a model key ("bern"), a UIC number ("8507000") or the engine's station id
 *   ("st:Parentch:1:sloid:7000")
 * @param fromPlatform / [toPlatform] the walk's ends as platform names ("7", "7A-D", "Kante H"); either may be null,
 *   the traveller then picks it in the card. [from] / [to] take any end (an entrance, a position) and win over these.
 * @param stepFree the journey's step-free setting; the traveller can change it here too
 * @param onDepartures opens the departure board for this station
 */
@Composable
fun StationScreen(
    stationId: String,
    fromPlatform: String?,
    toPlatform: String?,
    stepFree: Boolean,
    onBack: () -> Unit,
    onDepartures: () -> Unit,
    modifier: Modifier = Modifier,
    from: StationPoint? = null,
    to: StationPoint? = null,
    fromSector: String? = null,
    toSector: String? = null,
    fewerStairs: Boolean = false,
    noEscalators: Boolean = false,
    wheelchair: Boolean = false,
    walkKmh: Double = StationRouter.Time.WALK_KMH,
    /** The day closures are evaluated for, "YYYY-MM-DD"; null = today. */
    day: String? = null,
    /** Shown until the model has loaded, and when it has none. */
    title: String? = null,
    /** Called when the traveller changes the step-free setting here. */
    onStepFreeChange: ((Boolean) -> Unit)? = null,
    /** Offer the first-person walk-through (the caller's setting; off by default, as in the web app). */
    firstPerson: Boolean = false,
    /**
     * Where you are, as the caller knows it (the phone's location or an indoor position): drawn as a puck where its
     * level is known, and a fix on the way sets the step at hand. Nothing is measured here.
     */
    here: StationPoint.Coordinate? = null,
    /** The accuracy of [here] in metres, if known (fixes worse than 40 m are not used for the step). */
    hereAccuracy: Double? = null,
    /**
     * Offer "Read a sign": the caller opens its own camera screen and, once the text is read, passes it in as
     * [signText]. Null: no button.
     */
    onScanSign: (() -> Unit)? = null,
    /**
     * The text of one sign read by the caller's camera (or typed); counted once as indoor evidence, then
     * [onSignConsumed].
     */
    signText: String? = null,
    /** Called once [signText] has been taken (or cannot be used, when the station has no 3D model): clear it then. */
    onSignConsumed: () -> Unit = {},
    /**
     * Your train's coaches at its platform (board's formation): drawn on the track where the model has the platform's
     * sectors, the recommended coaches marked, and the walk taken to their sector when it ends at that platform. Where
     * the model has no sectors for it, only the coach list is shown.
     */
    boarding: BoardingCoaches? = null,
    /** The vehicles of your journey here, the one to board first. */
    rides: List<StationTrain.Ride> = emptyList(),
    /**
     * Confirmed sign readings made shortly before this view ([app.omniroute.santiago.indoor.RecentStationSigns.take]).
     * Only the list handed in when this station opens is used, and only once a fresh, accurate fix puts you at this
     * station; a reading carries no place of its own.
     */
    recentSigns: List<RecentSign> = emptyList(),
    /** Live departures of this station, to read departure boards (direct and earlier readings). */
    departures: List<SignMatch.Departure> = emptyList(),
    /** How old [here] was when passed in, in ms; null: taken now. */
    hereAgeMs: Long? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val uic = StationCatalog.uicOf(stationId)
    val state =
        remember(stationId) {
            StationViewState(
                stationId,
                scope,
                from ?: fromPlatform?.takeIf { it.isNotBlank() }?.let { StationPoint.Platform(it, uic, fromSector) },
                to ?: toPlatform?.takeIf { it.isNotBlank() }?.let { StationPoint.Platform(it, uic, toSector) },
                StationRouter.Prefs(
                    stepFree = stepFree,
                    fewerStairs = fewerStairs,
                    noEscalators = noEscalators,
                    wheelchair = wheelchair,
                    walkKmh = walkKmh,
                    day = day,
                ),
                firstPersonOffered = firstPerson,
            )
        }
    // the indoor position (indoor/): GPS, signs, the journey's start and the motion sensors, all on the device. What it
    // shows replaces the plain fix only once something says you are really here, with a floor only when it is sure
    val indoor = rememberIndoorStation(state.loaded?.model, state.key, day)
    // earlier readings: only those handed in when this station opened; departures: always the latest
    val pendingSigns by rememberUpdatedState(recentSigns)
    val currentDepartures by rememberUpdatedState(departures)
    val hereTakenMs =
        remember(here, hereAccuracy, hereAgeMs) {
            android.os.SystemClock.elapsedRealtime() - (hereAgeMs ?: 0L).coerceAtLeast(0L)
        }
    LaunchedEffect(here, hereAccuracy, hereTakenMs, indoor) {
        if (here == null || indoor == null) return@LaunchedEffect
        indoor.gps(here.latitude, here.longitude, hereAccuracy, hereTakenMs)
        indoor.recentSigns(pendingSigns, currentDepartures)
    }
    LaunchedEffect(indoor, state.route) { state.route?.let { indoor?.journeyStart(it) } }
    LaunchedEffect(signText, indoor, state.loadError) {
        val text = signText ?: return@LaunchedEffect
        if (indoor != null) {
            indoor.sign(text, currentDepartures)
            onSignConsumed()
        } else if (state.loadError != null) {
            onSignConsumed()
        }
    }
    val indoorShown = indoor?.shown
    val shownHere = indoorShown?.let { StationPoint.Coordinate(it.lat, it.lng, it.level) } ?: state.placedHere ?: here
    val shownAccuracy = indoorShown?.accuracy ?: hereAccuracy
    LaunchedEffect(shownHere, shownAccuracy, state.route) { state.updateHere(shownHere, shownAccuracy) }

    // Back leaves first person, then a tapped platform's choice, then a selected coach, before closing the view
    BackHandler(enabled = state.pov) { state.setFirstPerson(false) }
    BackHandler(enabled = (state.tapped != null || state.tappedAt != null) && !state.pov) { state.clearTap() }
    BackHandler(enabled = state.selectedCoach != null && state.tapped == null && state.tappedAt == null && !state.pov) {
        state.clearCoach()
    }

    // your train: placed where the model has the platform's sectors; the walk to that platform goes to its sector
    var boardingRouted by remember(stationId, boarding?.platformLabel) { mutableStateOf(false) }
    LaunchedEffect(state.loaded, boarding, rides) {
        val m = state.loaded?.model ?: return@LaunchedEffect
        val b = boarding
        val ref = b?.let { boardingRef(m, it) }
        val nextTrain =
            if (b != null && ref != null) {
                StationTrain.layout(m, ref, b.coaches.map { it.toTrainCoach() }, b.sectors)
            } else null
        val trainChanged = state.train != nextTrain
        state.train = nextTrain
        state.rides =
            if (b != null && ref != null)
                listOf(
                    StationTrain.Ride(
                        "train",
                        b.stationUic ?: uic.orEmpty(),
                        ref,
                        b.sectors,
                        b.coaches.map { it.toTrainCoach() },
                    ),
                ) + rides
            else rides
        state.selectedCoach = null
        var routed = false
        if (b != null && ref != null && !boardingRouted) {
            boardingRouted = true
            val sector = StationTrain.targetSector(m, ref, b.pickSectors)
            val t = state.to
            when {
                t is StationPoint.Platform &&
                    StationTrain.samePlatform(t.ref, ref) &&
                    t.sector == null &&
                    sector != null -> {
                    state.setEnds(state.from, t.inSector(sector))
                    routed = true
                }
                t == null &&
                    !(state.from is StationPoint.Platform &&
                        StationTrain.samePlatform((state.from as StationPoint.Platform).ref, ref)) -> {
                    state.setEnds(state.from, StationPoint.Platform(ref, uic, sector))
                    routed = true
                }
            }
        }
        if (trainChanged && !routed) state.frameTick++
    }

    val reduceMotion = isReducedMotion
    val scheme = MaterialTheme.colorScheme
    val dark = scheme.background.luminance() < 0.4f
    val backdrop = if (dark) DarkBackdrop else LightBackdrop
    val palette =
        remember(dark, backdrop) {
            (if (dark) StationPalette.DARK else StationPalette.LIGHT).copy(background = backdrop.toArgb())
        }

    // the journey's step-free setting follows the caller
    LaunchedEffect(stepFree) {
        if (state.prefs.stepFree != stepFree) state.updatePrefs(state.prefs.copy(stepFree = stepFree))
    }

    // load the model and its 3D companion
    LaunchedEffect(stationId) {
        try {
            val key =
                stationKey(context, stationId)
                    ?: layoutKey(context, stationId)
                    ?: run {
                        state.loadError = "There is no 3D view of this station."
                        return@LaunchedEffect
                    }
            state.key = key
            state.loaded = StationCatalog.load(context, key)
            state.computeRoute()
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            android.util.Log.w("StationScreen", "3D view of $stationId", e)
            state.loadError = "The 3D view could not be loaded."
        }
    }
    // build the meshes off the main thread whenever the model, the colours, the buildings or the route change
    LaunchedEffect(state.loaded, palette, state.buildings, state.route) {
        val l = state.loaded ?: return@LaunchedEffect
        val r = state.route
        val hadScene = state.scene != null
        state.scene =
            try {
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                    stationScene(l.model, palette, state.buildings, r)
                }
            } catch (e: StationGeometryUnavailable) {
                android.util.Log.w("StationScreen", "3D scene of $stationId", e)
                state.loadError = "The 3D view could not be loaded."
                return@LaunchedEffect
            }
        if (!hadScene && r == null) state.frameTick++
    }

    StationScreenLayout(
        state = state,
        palette = palette,
        backdrop = backdrop,
        reduceMotion = reduceMotion,
        uic = uic,
        title = title,
        boarding = boarding,
        indoor = indoor,
        onBack = onBack,
        onDepartures = onDepartures,
        onStepFreeChange = onStepFreeChange,
        onScanSign = onScanSign,
        modifier = modifier,
        renderGlSurface = true,
        onPlacedHere = { hit -> indoor?.here(hit.level, hit.x, hit.y) },
    )
}

/**
 * Full-bleed station layout with floating Santiago header, right-hand floor rail & camera controls, safe label obstacle
 * insets, and responsive bottom/side guidance sheet. [renderGlSurface] may be disabled in JVM Compose tests.
 */
@Composable
internal fun StationScreenLayout(
    state: StationViewState,
    palette: StationPalette,
    backdrop: Color,
    reduceMotion: Boolean,
    uic: String?,
    title: String? = null,
    boarding: BoardingCoaches? = null,
    indoor: IndoorStation? = null,
    onBack: () -> Unit,
    onDepartures: () -> Unit,
    onStepFreeChange: ((Boolean) -> Unit)? = null,
    onScanSign: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    renderGlSurface: Boolean = true,
    onPlacedHere: (StationPick.Hit) -> Unit = {},
) {
    val colors = santiagoColors
    val density = LocalDensity.current
    val language = currentTranslationSnapshot().language
    val err = state.loadError ?: state.glError

    var snap by remember { mutableStateOf(StationSheetSnap.HALF) }
    var autoSnapSaved by remember { mutableStateOf<StationSheetSnap?>(null) }
    val busy = state.playing || state.pov
    LaunchedEffect(busy) {
        if (busy && snap != StationSheetSnap.PEEK) {
            autoSnapSaved = snap
            snap = StationSheetSnap.PEEK
        } else if (!busy && autoSnapSaved != null) {
            snap = autoSnapSaved!!
            autoSnapSaved = null
        }
    }

    var viewportOrigin by remember { mutableStateOf(Offset.Zero) }
    var topStartBounds by remember { mutableStateOf(Rect.Zero) }
    var topEndBounds by remember { mutableStateOf(Rect.Zero) }
    var rightRailBounds by remember { mutableStateOf(Rect.Zero) }
    var bottomCardBounds by remember { mutableStateOf(Rect.Zero) }

    val statusTopPx = WindowInsets.statusBars.getTop(density).toFloat()
    val navBottomPx = WindowInsets.navigationBars.getBottom(density).toFloat()
    val statusTopDp = with(density) { statusTopPx.toDp() }
    val navBottomDp = with(density) { navBottomPx.toDp() }

    BoxWithConstraints(
        modifier =
            modifier.fillMaxSize().background(backdrop).onGloballyPositioned {
                viewportOrigin = it.boundsInRoot().topLeft
            },
    ) {
        val viewportW = maxWidth
        val viewportH = maxHeight
        val isHorizontal = isHorizontalStationLayout(viewportW.value, viewportH.value)
        val viewportWidthPx = with(density) { viewportW.toPx() }
        val viewportHeightPx = with(density) { viewportH.toPx() }
        val viewportAspect = (viewportWidthPx / max(1f, viewportHeightPx)).toDouble()

        val localTopStartRect =
            remember(topStartBounds, viewportOrigin) {
                expandObstacleRect(topStartBounds, viewportOrigin, 0f)
            }
        val localTopEndRect =
            remember(topEndBounds, viewportOrigin) {
                expandObstacleRect(topEndBounds, viewportOrigin, 0f)
            }
        val localBottomRect =
            remember(bottomCardBounds, viewportOrigin, err) {
                if (err != null) Rect.Zero else expandObstacleRect(bottomCardBounds, viewportOrigin, 0f)
            }
        val railTopDp =
            maxOf(
                statusTopDp + 62.dp,
                if (localTopEndRect.isEmpty) 0.dp else with(density) { localTopEndRect.bottom.toDp() + 8.dp },
            )
        val cardCoversRightEdge =
            !localBottomRect.isEmpty && localBottomRect.right > viewportWidthPx - with(density) { 132.dp.toPx() }
        val railBottomDp =
            if (cardCoversRightEdge) {
                with(density) { (viewportHeightPx - localBottomRect.top).coerceAtLeast(navBottomPx).toDp() + 10.dp }
            } else {
                navBottomDp + 12.dp
            }
        val railAvailableDp = (viewportH - railTopDp - railBottomDp).coerceAtLeast(0.dp)
        val showRightControls = err == null && state.scene != null && railAvailableDp >= 56.dp
        val localRightRailRect =
            remember(rightRailBounds, viewportOrigin, showRightControls) {
                if (!showRightControls) Rect.Zero else expandObstacleRect(rightRailBounds, viewportOrigin, 0f)
            }
        val cameraInsets =
            remember(
                viewportWidthPx,
                viewportHeightPx,
                localTopStartRect,
                localTopEndRect,
                localRightRailRect,
                localBottomRect,
                isHorizontal,
                statusTopPx,
                navBottomPx,
            ) {
                computeCameraViewportInsets(
                    viewportWidthPx = viewportWidthPx,
                    viewportHeightPx = viewportHeightPx,
                    topStartRect = localTopStartRect,
                    topEndRect = localTopEndRect,
                    rightRailRect = localRightRailRect,
                    bottomCardRect = localBottomRect,
                    isHorizontal = isHorizontal,
                    statusBarTopPx = statusTopPx,
                    navBarBottomPx = navBottomPx,
                )
            }
        val clearancePx = with(density) { 6.dp.toPx() }
        val labelObstacles =
            remember(
                topStartBounds,
                topEndBounds,
                rightRailBounds,
                bottomCardBounds,
                viewportOrigin,
                clearancePx,
                showRightControls,
                err,
            ) {
                buildList {
                    add(topStartBounds)
                    add(topEndBounds)
                    if (showRightControls) add(rightRailBounds)
                    if (err == null) add(bottomCardBounds)
                }
                    .map { expandObstacleRect(it, viewportOrigin, clearancePx) }
                    .filter { !it.isEmpty }
            }

        if (err != null) {
            Column(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    text = trStation(err),
                    style = MaterialTheme.typography.bodyLarge,
                    color = colors.barText,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                Spacer(Modifier.size(16.dp))
                StationPillButton(onClick = onDepartures, primary = true) {
                    Text(
                        trStation("Departures"),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        } else {
            val scene = state.scene
            if (scene == null) {
                Column(
                    modifier = Modifier.align(Alignment.Center),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    CircularProgressIndicator(color = colors.userBlue)
                    Spacer(Modifier.size(12.dp))
                    Text(
                        text = trStation("Loading the station…"),
                        color = colors.barText,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
            } else {
                StationViewport(
                    state = state,
                    scene = scene,
                    palette = palette,
                    reduceMotion = reduceMotion,
                    cameraInsets = cameraInsets,
                    labelObstacles = labelObstacles,
                    renderGlSurface = renderGlSurface,
                )
            }
        }

        MapSystemBars()

        // Top-start floating close button, station card, and active manoeuvre / boarding cue signs
        Column(
            modifier =
                Modifier.align(Alignment.TopStart)
                    .statusBarsPadding()
                    .widthIn(max = if (isHorizontal) minOf(416.dp, maxOf(268.dp, viewportW * 0.46f)) else 560.dp)
                    .padding(start = 10.dp, top = 10.dp, end = if (isHorizontal) 12.dp else 64.dp)
                    .onGloballyPositioned { topStartBounds = it.boundsInRoot() },
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StationTopHeader(
                state = state,
                titleFallback = title,
                indoorShown = indoor?.shown,
                onBack = onBack,
            )
            if (err == null && state.scene != null) {
                state.cue()?.let { CueSign(it) }
                val t = state.train
                val r = state.route
                val atTrain =
                    t != null &&
                        (state.to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
                val cue = if (t != null && atTrain) StationTrain.boardingCue(t, state.trainSector) else null
                if (
                    t != null &&
                        cue != null &&
                        state.selectedCoach == null &&
                        ((r != null && state.step == r.steps.size - 1) || r == null)
                ) {
                    BoardingCueSign(t, cue)
                }
                if (state.pov) {
                    PovSchematicNote()
                } else {
                    val liftedByStepOrTrain =
                        state.trainFloor != null || (state.currentStep != null && state.focus.second < 9999f)
                    val liftedByFocusDuringStep = state.focusLevel != null && state.currentStep != null
                    if (liftedByStepOrTrain || liftedByFocusDuringStep) {
                        ViewportNote(trStation("The floors above are lifted away."))
                    }
                }
            }
        }

        StationCircleButton(
            icon = Icons.Filled.Train,
            description = trStation("Departures"),
            onClick = onDepartures,
            modifier =
                Modifier.align(Alignment.TopEnd)
                    .statusBarsPadding()
                    .padding(top = 10.dp, end = 10.dp)
                    .onGloballyPositioned { topEndBounds = it.boundsInRoot() },
        )

        if (err == null) {
            val model = state.loaded?.model
            val levelWord = trStation("Level {1}")
            val activeFloorLevel =
                remember(state.focusLevel, state.currentStep, state.trainFloor, state.to, state.from, model) {
                    when {
                        state.focusLevel != null -> state.focusLevel
                        state.currentStep != null -> state.realFloor(state.currentStep!!.level)
                        state.trainFloor != null -> state.realFloor(state.trainFloor!!)
                        else -> {
                            val pt = (state.to ?: state.from) as? StationPoint.Platform
                            pt?.let { p ->
                                model
                                    ?.stops
                                    ?.firstOrNull { it.isTrain && StationTrain.samePlatform(it.ref, p.ref) }
                                    ?.level
                                    ?.let(state::realFloor)
                            }
                        }
                    }
                }
            val railFloors =
                remember(model, state.route, state.focusLevel, activeFloorLevel, indoor?.shown, language, levelWord) {
                    selectRailFloors(
                        levels = model?.levels.orEmpty(),
                        route = state.route,
                        focusLevel = state.focusLevel,
                        indoorShown = indoor?.shown,
                        showAll = false,
                        language = language,
                        levelTemplate = levelWord,
                        activeFloorLevel = activeFloorLevel,
                    )
                }
            val cameraControlsEstimate =
                if (state.pov) 92.dp else if (state.train?.cars?.isNotEmpty() == true) 176.dp else 134.dp
            val wantFloorRail = !state.pov && !state.playing && railFloors.isNotEmpty()

            if (showRightControls) {
                val railModifier =
                    Modifier.align(Alignment.TopEnd)
                        .padding(top = railTopDp, end = 10.dp)
                        .heightIn(max = railAvailableDp)
                        .onGloballyPositioned { rightRailBounds = it.boundsInRoot() }
                if (isHorizontal && wantFloorRail && railAvailableDp < cameraControlsEstimate + 104.dp) {
                    Row(
                        modifier = railModifier,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        StationFloorRail(
                            state = state,
                            floors = railFloors,
                            maxHeight = railAvailableDp,
                        )
                        StationCameraControls(
                            state = state,
                            reduceMotion = reduceMotion,
                            viewportAspect = viewportAspect,
                            viewportInsets = cameraInsets,
                            maxHeight = railAvailableDp,
                        )
                    }
                } else {
                    Column(
                        modifier = railModifier,
                        horizontalAlignment = Alignment.End,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (wantFloorRail && railAvailableDp >= cameraControlsEstimate + 88.dp) {
                            StationFloorRail(
                                state = state,
                                floors = railFloors,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                        }
                        StationCameraControls(
                            state = state,
                            reduceMotion = reduceMotion,
                            viewportAspect = viewportAspect,
                            viewportInsets = cameraInsets,
                            maxHeight = railAvailableDp,
                        )
                    }
                }
            }

            // Single foreground bottom/side card slot: tapped platform -> selected coach -> guidance sheet
            val topHeaderHeightDp =
                with(density) {
                    if (localTopStartRect.isEmpty) statusTopDp.value + 64f
                    else localTopStartRect.bottom.coerceAtLeast(56f).toDp().value
                }
            val sheetMaxH =
                computeSheetMaxHeightDp(
                        viewportHeightDp = viewportH.value,
                        topReservedDp =
                            if (isHorizontal) topHeaderHeightDp + 12f
                            else maxOf(topHeaderHeightDp + 8f, statusTopDp.value + 64f),
                        snap = snap,
                        isHorizontal = isHorizontal,
                    )
                    .dp

            val cardAlignment = if (isHorizontal) Alignment.BottomStart else Alignment.BottomCenter
            val sideCardWidth = minOf(396.dp, maxOf(268.dp, viewportW * 0.45f))
            val sheetWidthMod =
                if (isHorizontal) {
                    Modifier.width(sideCardWidth).navigationBarsPadding().padding(start = 10.dp, bottom = 10.dp)
                } else {
                    Modifier.widthIn(max = 560.dp).fillMaxWidth()
                }

            val overlayCardMaxH = (viewportH - topHeaderHeightDp.dp - 12.dp).coerceAtLeast(136.dp)
            val selectedCar = state.selectedCar
            val trainLayout = state.train
            when {
                state.tapped != null || state.tappedAt != null -> {
                    TappedPlatformCard(
                        state = state,
                        refs = state.tapped.orEmpty(),
                        uic = uic,
                        onPlacedHere = onPlacedHere,
                        maxHeight = overlayCardMaxH,
                        modifier =
                            Modifier.align(cardAlignment)
                                .then(if (isHorizontal) Modifier.width(sideCardWidth + 12.dp) else Modifier)
                                .onGloballyPositioned { bottomCardBounds = it.boundsInRoot() },
                    )
                }
                !state.pov && trainLayout != null && selectedCar != null -> {
                    SelectedCoachOverlayCard(
                        state = state,
                        t = trainLayout,
                        car = selectedCar,
                        uic = uic,
                        maxHeight = overlayCardMaxH,
                        modifier =
                            Modifier.align(cardAlignment)
                                .then(if (isHorizontal) Modifier.width(sideCardWidth + 12.dp) else Modifier)
                                .onGloballyPositioned { bottomCardBounds = it.boundsInRoot() },
                    )
                }
                else -> {
                    StationGuidanceSheet(
                        state = state,
                        snap = snap,
                        onSnapChange = { next ->
                            autoSnapSaved = null
                            snap = next
                        },
                        maxHeight = sheetMaxH,
                        isHorizontal = isHorizontal,
                        onStepFreeChange = onStepFreeChange,
                        boarding = boarding,
                        uic = uic,
                        indoor = indoor,
                        onScanSign = onScanSign,
                        modifier =
                            Modifier.align(cardAlignment).then(sheetWidthMod).onGloballyPositioned {
                                bottomCardBounds = it.boundsInRoot()
                            },
                    )
                }
            }
        }
    }
}

/** The GL view, the prioritized labels over it, and the 3D orbit / first-person touch gestures. */
@Composable
private fun StationViewport(
    state: StationViewState,
    scene: StationScene,
    palette: StationPalette,
    reduceMotion: Boolean,
    cameraInsets: StationViewportInsets,
    labelObstacles: List<Rect>,
    renderGlSurface: Boolean,
) {
    val renderer = remember { StationRenderer() }
    var view by remember { mutableStateOf<GLSurfaceView?>(null) }
    var size by remember { mutableStateOf(IntSize(1, 1)) }
    val model = state.loaded?.model ?: return
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    if (renderGlSurface) {
        // the GL thread's news to the main thread: a shader the device cannot make, the first frame drawn
        DisposableEffect(renderer) {
            val main = Handler(Looper.getMainLooper())
            val first = AtomicBoolean(false)
            renderer.onError = { msg ->
                android.util.Log.w("StationScreen", "3D view: $msg")
                main.post { state.glError = "The 3D view could not be shown" }
            }
            renderer.onDrawn = { if (first.compareAndSet(false, true)) main.post { state.drawn = true } }
            onDispose {
                renderer.onError = null
                renderer.onDrawn = null
                main.removeCallbacksAndMessages(null)
            }
        }
        // the activity in the background: the play-through stops and the GL thread pauses
        DisposableEffect(lifecycle, view) {
            val v = view
            val obs = LifecycleEventObserver { _, e ->
                when (e) {
                    Lifecycle.Event.ON_PAUSE -> {
                        state.pause()
                        v?.onPause()
                    }
                    Lifecycle.Event.ON_RESUME -> {
                        v?.onResume()
                        v?.requestRender()
                    }
                    else -> {}
                }
            }
            lifecycle.addObserver(obs)
            onDispose { lifecycle.removeObserver(obs) }
        }

        // meshes to the renderer (built off the main thread)
        LaunchedEffect(scene) {
            renderer.scene = scene
            view?.requestRender()
        }
        LaunchedEffect(state.train, palette, state.selectedCoach, state.trainSector) {
            val selected = state.selectedCoach
            val sector = state.trainSector
            val solid = state.loaded?.solid
            renderer.train =
                state.train?.let { train ->
                    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                        StationTrain.mesh(model, train, palette, selected, sector, solid)
                    }
                }
            view?.requestRender()
        }
        LaunchedEffect(state.route, state.train, state.rides, palette) {
            val route = state.route
            val own = state.train
            val rides = state.rides
            val solid = state.loaded?.solid
            renderer.usual =
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                    StationTrain.others(model, route, own, rides)
                        .map { StationTrain.mesh(model, it, palette, solid = solid) }
                        .takeIf { it.isNotEmpty() }
                        ?.let(MeshData::joined)
                }
            view?.requestRender()
        }
        LaunchedEffect(renderer) {
            renderer.car = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) { liftCar() }
            view?.requestRender()
        }
        LaunchedEffect(palette) {
            renderer.walker = MarkerMesh.walker(palette)
            renderer.here = MarkerMesh.here(palette)
            view?.requestRender()
        }
        LaunchedEffect(state.walk, state.step, palette, state.pov, state.train, state.selectedCoach) {
            val walk = state.walk
            val step = state.step
            val pov = state.pov
            val train = state.train
            val door = walk?.let { StationTrain.doorway(train, it.route, state.selectedCoach) }
            renderer.route = walk?.let {
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                    it.mesh(
                        palette,
                        step,
                        done = step?.let(it.route::distanceOfStep) ?: 0.0,
                        firstPerson = pov,
                        door,
                        train?.level ?: 0.0,
                    )
                }
            }
            view?.requestRender()
        }
        // every change of what is shown → one on-demand frame
        LaunchedEffect(renderer) {
            snapshotFlow {
                val (lo, hi) = state.focus
                val pov = state.pov
                StationFrame(
                    state.camera,
                    state.stretch,
                    lo,
                    hi,
                    state.buildings && !pov,
                    state.walkerPosition(),
                    palette.background,
                    fogNear = if (pov) StationFirstPerson.FOG_NEAR.toFloat() else 0f,
                    fogFar = if (pov) StationFirstPerson.FOG_FAR.toFloat() else 0f,
                    xray = if (pov) null else xrayPoint(state, model),
                    xrayRadius = if (pov) 0f else XRAY_R,
                    here = state.herePosition(),
                    walkerHeading = state.heading.toFloat(),
                    lift = state.liftPosition(),
                )
            }
                .collect {
                    renderer.frame = it
                    view?.requestRender()
                }
        }
    }

    // first person: the camera is the eye
    LaunchedEffect(state.pov, size) {
        if (!state.pov) return@LaunchedEffect
        snapshotFlow { Triple(state.povEye(), state.povLook, size) }
            .collect { (eye, look, sz) ->
                if (eye != null) {
                    state.camera =
                        StationFirstPerson.camera(
                            eye,
                            look,
                            StationFirstPerson.fovFor(sz.width.toDouble() / max(1, sz.height)),
                        )
                }
            }
    }
    // framing: the step at hand, else the chosen floor, else your train/coach, else the way, else the station
    val latestInsets by rememberUpdatedState(cameraInsets)
    val quantizedInsets = remember(cameraInsets) { cameraInsets.quantized(0.02) }
    var lastFramedTick by remember { mutableIntStateOf(Int.MIN_VALUE) }
    var userAdjustedCamera by remember { mutableStateOf(false) }

    LaunchedEffect(state.frameTick, quantizedInsets, size, state.stretched, state.pov, reduceMotion) {
        if (state.playing || state.pov || size.width <= 1 || size.height <= 1) return@LaunchedEffect
        val tickChanged = state.frameTick != lastFramedTick
        if (tickChanged) {
            lastFramedTick = state.frameTick
            userAdjustedCamera = false
        } else if (userAdjustedCamera) {
            return@LaunchedEffect
        }
        val target = framingFor(state, scene, model, size, latestInsets)
        if (!state.hasInitialFrame || (renderGlSurface && !state.drawn)) {
            state.hasInitialFrame = true
            state.snapCamera(target)
        } else {
            state.beginFly(target, reduceMotion)
        }
    }
    LaunchedEffect(state.fly, state.playing, state.pov) {
        val transition = state.fly ?: return@LaunchedEffect
        if (state.playing || state.pov) {
            state.cancelFly()
            return@LaunchedEffect
        }
        val t0 = withFrameNanos { it }
        while (state.fly === transition) {
            val elapsed = (withFrameNanos { it } - t0) / 1e6
            if (state.fly !== transition) break
            state.camera = transition.atElapsedMs(elapsed)
            if (transition.isDone(elapsed)) state.cancelFly()
        }
    }
    // the play-through
    LaunchedEffect(state.playing) {
        if (!state.playing) return@LaunchedEffect
        if (reduceMotion) {
            while (state.playing) {
                val r = state.route ?: break
                val n = (state.step ?: -1) + 1
                if (n >= r.steps.size) {
                    state.pause()
                    break
                }
                if (state.pov) state.povJump(n)
                else {
                    state.step = n
                    state.playTime = state.clock?.timeOfStep(n) ?: 0.0
                    state.camera = framingFor(state, scene, model, size, latestInsets)
                }
                delay(3500)
            }
            return@LaunchedEffect
        }
        var last = withFrameNanos { it }
        while (state.playing) {
            val now = withFrameNanos { it }
            val dt = (now - last) / 1e9
            val going = state.advance(dt)
            last = now
            if (!state.pov) {
                state.walkerPosition()?.let { w ->
                    val c = state.camera
                    val h = state.heading
                    val k = 1 - exp(-min(0.1, dt) * 2.5)
                    val aspect = size.width.toDouble() / max(1, size.height)
                    val ins = latestInsets
                    val half = tan(Math.toRadians(c.fovDeg) / 2.0)
                    val yaw = atan2(-kotlin.math.cos(h), kotlin.math.sin(h))
                    val sy = sin(yaw)
                    val cy = kotlin.math.cos(yaw)
                    val sp = sin(CHASE_E)
                    val cp = kotlin.math.cos(CHASE_E)
                    val offX = ins.centerNdcX * CHASE_D * half * aspect
                    val offY = ins.centerNdcY * CHASE_D * half
                    val want =
                        StationCamera(
                            w[0] - offX * cy - offY * (-sp * sy),
                            w[2] * state.stretch - offY * cp,
                            -w[1] - offX * (-sy) - offY * (-sp * cy),
                            CHASE_D,
                            yaw,
                            CHASE_E,
                            c.fovDeg,
                        )
                    state.camera = lerp(c, want, k)
                }
            }
            if (!going) break
        }
        if (!state.pov) state.frameTick++
    }

    val pov = state.pov
    val description = buildString {
        append(trStation("3D view of")).append(' ').append(model.name).append(". ")
        state.currentStep?.let { append(trStep(it.text)).append(". ") }
        append(
            if (pov) trStation("Drag to look round.")
            else
                trStation("Drag to turn, pinch to zoom") +
                    ". " +
                    trStation("Tap a platform to start or end the walk there.") +
                    " " +
                    trStation("Tap where you are to place yourself."),
        )
    }

    Box(Modifier.fillMaxSize().onSizeChanged { size = it }) {
        if (renderGlSurface) {
            AndroidView(
                factory = { ctx ->
                    GLSurfaceView(ctx).apply {
                        val lowMemory =
                            ctx.getSystemService(android.app.ActivityManager::class.java)?.isLowRamDevice == true
                        StationGlSetup.configure(this, renderer, lowMemory)
                        view = this
                    }
                },
                onRelease = { it.onPause() },
                modifier = Modifier.fillMaxSize(),
            )
        }
        LabelOverlay(state, scene, size, labelObstacles)
        // gestures: one finger turns (in first person: looks round), two fingers move, pinch zooms and twist turns
        Box(
            Modifier.fillMaxSize()
                .semantics { contentDescription = description }
                .pointerInput(Unit) {
                    detectTapGestures(
                        onTap = { o ->
                            if (!state.playing) state.tap(o.x, o.y, size.width.toFloat(), size.height.toFloat())
                        },
                        onDoubleTap = { if (!state.pov) state.reframe() },
                    )
                }
                .pointerInput(Unit) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        do {
                            val event = awaitPointerEvent()
                            val pressed = event.changes.count { it.pressed }
                            val pan = event.calculatePan()
                            val moved = pan.getDistance() > 0.5f
                            if (state.playing && moved) state.pause()
                            if (state.pov) {
                                if (moved) {
                                    val l = state.povLook
                                    state.povLook =
                                        StationFirstPerson.Look.of(
                                            l.yaw - pan.x * 0.004,
                                            (l.pitch + pan.y * 0.004).coerceIn(
                                                -StationCamera.POV_PITCH,
                                                StationCamera.POV_PITCH,
                                            ),
                                        )
                                    state.lookedRound = true
                                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                                }
                                continue
                            }
                            val aspect = size.width.toDouble() / max(1, size.height)
                            val ins = latestInsets
                            var c = state.camera
                            if (pressed == 1 && moved) {
                                c =
                                    c.orbited(
                                        dYaw = -pan.x * 0.006,
                                        dPitch = pan.y * 0.005,
                                        aspect = aspect,
                                        pivotNdcX = ins.centerNdcX,
                                        pivotNdcY = ins.centerNdcY,
                                    )
                            } else if (pressed >= 2) {
                                val zoom = event.calculateZoom()
                                val rot = event.calculateRotation()
                                val centroid = event.calculateCentroid(useCurrent = true)
                                val pivotX =
                                    if (centroid != Offset.Unspecified && size.width > 1) {
                                        (2.0 * centroid.x / size.width - 1.0).coerceIn(-1.0, 1.0)
                                    } else ins.centerNdcX
                                val pivotY =
                                    if (centroid != Offset.Unspecified && size.height > 1) {
                                        (1.0 - 2.0 * centroid.y / size.height).coerceIn(-1.0, 1.0)
                                    } else ins.centerNdcY
                                val mpp = 2.0 * c.distance * tan(Math.toRadians(c.fovDeg) / 2.0) / max(1, size.height)
                                c = c.panned(-pan.x * mpp, pan.y * mpp / max(0.3, sin(c.pitch)))
                                if (abs(rot) > 0.01f) {
                                    c = c.orbited(-rot * PI / 180.0, 0.0, aspect, pivotX, pivotY)
                                }
                                if (abs(zoom - 1f) > 0.002f) {
                                    c = c.zoomed(1.0 / max(0.2f, zoom).toDouble(), aspect, pivotX, pivotY)
                                }
                            }
                            if (c != state.camera) {
                                userAdjustedCamera = true
                                state.cancelFly()
                                state.camera = c.clamped()
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } while (event.changes.any { it.pressed })
                    }
                },
        )
        if (renderGlSurface && !state.drawn) {
            CircularProgressIndicator(
                modifier = Modifier.align(Alignment.Center).size(28.dp),
                strokeWidth = 2.dp,
                color = santiagoColors.userBlue,
            )
        }
    }
}

@Composable
private fun ViewportNote(text: String) {
    val colors = santiagoColors
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = colors.barBg.copy(alpha = 0.88f),
        contentColor = colors.barSecondary,
        border = BorderStroke(0.5.dp, colors.hair),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = colors.barSecondary,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        )
    }
}

/**
 * Compact first-person schematic-walls badge with one-tap accessible disclosure for the full height/wall explanation,
 * keeping narrow and large-type viewports unobstructed while touches outside the pill pass straight to controls and 3D
 * look.
 */
@Composable
internal fun PovSchematicNote(modifier: Modifier = Modifier) {
    val colors = santiagoColors
    var expanded by remember { mutableStateOf(false) }
    val shortText = trStation("Schematic walls")
    val fullText = trStation("First person: heights from the model; walls and rooms are schematic.")
    val actionLabel = trStation(if (expanded) "Hide details" else "Show details")
    val shape = RoundedCornerShape(12.dp)
    Surface(
        shape = shape,
        color = colors.barBg.copy(alpha = if (expanded) 0.94f else 0.88f),
        contentColor = colors.barSecondary,
        border = BorderStroke(0.5.dp, colors.hair),
        modifier =
            modifier
                .clip(shape)
                .clickable(role = Role.Button, onClickLabel = actionLabel) { expanded = !expanded }
                .semantics {
                    if (expanded) {
                        collapse(label = actionLabel) {
                            expanded = false
                            true
                        }
                    } else {
                        expand(label = actionLabel) {
                            expanded = true
                            true
                        }
                    }
                },
    ) {
        Row(
            modifier = Modifier.defaultMinSize(minHeight = 34.dp).padding(horizontal = 9.dp, vertical = 5.dp),
            verticalAlignment = if (expanded) Alignment.Top else Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.Info,
                contentDescription = null,
                tint = colors.barSecondary,
                modifier = Modifier.padding(top = if (expanded) 2.dp else 0.dp).size(14.dp),
            )
            Text(
                text = if (expanded) fullText else shortText,
                style = MaterialTheme.typography.labelSmall,
                color = if (expanded) colors.barText else colors.barSecondary,
                maxLines = if (expanded) 6 else 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** The sign for what comes next ("In 25 m · Turn left", "Lift ↓ −4"), matching `.sx-beacon` in `station-view.css`. */
@Composable
private fun CueSign(c: StationCue) {
    val text = cueText(c)
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = Color(0xFFFFC928),
        contentColor = Color(0xFF14161A),
        border = BorderStroke(1.5.dp, Color(0xFF14161A)),
        shadowElevation = 4.dp,
        modifier = Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                stationStepIcon(c.kind),
                contentDescription = null,
                tint = Color(0xFF14161A),
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.width(6.dp))
            Text(
                text,
                color = Color(0xFF14161A),
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Bold,
            )
        }
    }
}

@Composable
internal fun cueText(c: StationCue): String {
    val what =
        when (c.kind) {
            StationRouter.StepKind.WALK ->
                when (c.turn) {
                    StationRouter.Turn.LEFT -> "← " + trStation("Turn left")
                    StationRouter.Turn.RIGHT -> "→ " + trStation("Turn right")
                    StationRouter.Turn.BEAR_LEFT -> "↖ " + trStation("Bear left")
                    StationRouter.Turn.BEAR_RIGHT -> "↗ " + trStation("Bear right")
                    StationRouter.Turn.AROUND -> "↩ " + trStation("Turn around")
                    else -> trStation("Straight on")
                }
            StationRouter.StepKind.ARRIVE -> trStation("Arrive")
            else -> {
                val name =
                    when (c.kind) {
                        StationRouter.StepKind.ELEVATOR -> trStation("Lift")
                        StationRouter.StepKind.ESCALATOR -> trStation("Escalator")
                        StationRouter.StepKind.STAIRS -> trStation("Stairs")
                        else -> trStation("Ramp")
                    }
                val arrow =
                    when (c.dir) {
                        "up" -> " ↑"
                        "down" -> " ↓"
                        else -> ""
                    }
                "$name$arrow ${RouterWords.levelShort(c.toNumber)}"
            }
        }
    return if (c.metres >= 1) trf("In {1} m", c.metres) + " · " + what else what
}

/**
 * At your train's platform: the coaches to board and the sector, as the formation gives them. Where they stop within
 * the sector is not known, so the sign says to wait by the sector sign rather than at a door.
 */
@Composable
private fun BoardingCueSign(t: StationTrain.Layout, cue: StationTrain.BoardingCue) {
    val colors = santiagoColors
    val nums = cue.numbers.joinToString(", ")
    val secs = StationTrain.sectorRange(t, cue.sectors)
    val head =
        listOfNotNull(
                if (nums.isNotEmpty())
                    (if (cue.numbers.size == 1) trf("Your coach: {1}", nums) else trf("Your coaches: {1}", nums))
                else null,
                if (secs.isNotEmpty()) trf("Sector {1}", secs) else null,
            )
            .joinToString(" · ")
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = colors.barBg,
        contentColor = colors.barText,
        border = BorderStroke(1.5.dp, Color(0xFFFFC928)),
        shadowElevation = 4.dp,
        modifier = Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
    ) {
        Column(
            Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    Icons.Filled.Train,
                    contentDescription = null,
                    tint = colors.userBlue,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    head,
                    color = colors.barText,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                )
            }
            Text(
                text =
                    if (cue.inSector) trf("Wait by the sector {1} sign. Exact door locations are unknown.", secs)
                    else trStation("Wait by your sector sign. Exact door locations are unknown."),
                color = colors.barSecondary,
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

/** The web view's see-through hole: 9 m round the line from the eye to the step at hand (or the walker). */
private const val XRAY_R = 9f
private const val CHASE_D = 80.0
private val CHASE_E = Math.toRadians(56.0)

/**
 * The point the see-through hole looks at (world, stretched): the walker in the play-through, else the top of the step
 * at hand; none for the whole way.
 */
private fun xrayPoint(state: StationViewState, model: Station3D.Model): FloatArray? {
    val s = state.stretch
    state
        .walkerPosition()
        ?.takeIf { state.playing }
        ?.let { w ->
            return floatArrayOf(w[0].toFloat(), (w[2] * s).toFloat(), (-w[1]).toFloat())
        }
    val r = state.route ?: return null
    val st = state.currentStep ?: return null
    val a = min(st.from, r.points.size - 1)
    val b = min(max(st.to, st.from), r.points.size - 1)
    var top = Double.NEGATIVE_INFINITY
    var sx = 0.0
    var sy = 0.0
    var n = 0
    for (k in a..b) {
        val p = r.points[k]
        top = max(top, model.z(p.level))
        sx += p.x
        sy += p.y
        n++
    }
    if (n == 0) return null
    return floatArrayOf((sx / n).toFloat(), (top * s).toFloat(), (-sy / n).toFloat())
}

/**
 * A step, notice or label the station router built in English: the offline de/fr/it templates first
 * ([translateStationStep]), then the dictionary. Reads the active language, so it recomposes when it changes.
 */
@Composable
internal fun trStep(english: String): String {
    val language = currentTranslationSnapshot().language
    return translateStationStep(english, language) ?: trStation(english)
}

/** A translated text with its {1}, {2} … filled in (the web app's dictionary form). */
@Composable
internal fun trf(english: String, vararg args: Any): String {
    var out = trStation(english)
    args.forEachIndexed { i, a -> out = out.replace("{${i + 1}}", a.toString()) }
    return out
}

/** How an end of the walk is named in the card. */
@Composable
internal fun pointLabel(p: StationPoint?): String =
    when (p) {
        null -> trStation("Choose")
        is StationPoint.Platform -> trf("Platform {1}", p.ref) + (p.sector?.let { " " + trf("· sector {1}", it) } ?: "")
        is StationPoint.Entrance -> trEntranceName(p.name)
        is StationPoint.Coordinate ->
            when (val label = p.label?.trim().orEmpty()) {
                "" -> trStation("Where you are")
                "Entrance",
                "Start",
                "Destination",
                "Your location",
                "Dropped pin",
                "Map centre" -> trStation(label)
                else -> trEntranceName(label)
            }
    }

private fun lerp(a: StationCamera, b: StationCamera, t: Double): StationCamera {
    var dy = b.yaw - a.yaw
    while (dy > PI) dy -= 2 * PI
    while (dy < -PI) dy += 2 * PI
    fun l(x: Double, y: Double) = x + (y - x) * t
    return StationCamera(
        l(a.targetX, b.targetX),
        l(a.targetY, b.targetY),
        l(a.targetZ, b.targetZ),
        l(a.distance, b.distance),
        a.yaw + dy * t,
        l(a.pitch, b.pitch),
        b.fovDeg,
    )
}

/**
 * Deterministic 3D camera framing across all station views (whole station / show all, selected floor, chosen coach,
 * boarding train, active step, route overview, single endpoint, and initial station open), fitted cleanly inside the
 * unobstructed sub-viewport [insets] below floating headers and above/beside foreground sheets.
 */
@JvmOverloads
internal fun framingFor(
    state: StationViewState,
    scene: StationScene,
    model: Station3D.Model,
    size: IntSize,
    insets: StationViewportInsets = StationViewportInsets.NONE,
): StationCamera {
    val s = state.stretch.toDouble()
    val aspect = size.width.toDouble() / max(1, size.height)
    val c = state.camera
    val solid = state.loaded?.solid

    if (state.frameWhole) {
        val pts = wholeStationFramingPoints(solid, model, scene, s)
        return StationCamera.fittingPoints(
            points = pts,
            aspect = aspect,
            yaw = c.yaw,
            pitch = c.pitch.coerceIn(0.55, 1.15),
            margin = FRAME_MARGIN,
            insets = insets,
        )
    }

    state.focusLevel?.let { fl ->
        val pts = floorFramingPoints(solid, model, scene, fl, s)
        return StationCamera.fittingPoints(
            points = pts,
            aspect = aspect,
            yaw = c.yaw,
            pitch = c.pitch.coerceIn(0.68, 1.18),
            margin = FRAME_MARGIN,
            insets = insets,
        )
    }

    trainFraming(state, model, aspect, insets)?.let {
        return it
    }

    val r = state.route
    if (r != null && r.points.isNotEmpty()) {
        val pts = routeFramingPoints(state, model, r, s)
        return StationCamera.fittingPoints(
            points = pts,
            aspect = aspect,
            yaw = c.yaw,
            pitch = c.pitch.coerceIn(0.55, 1.18),
            margin = FRAME_MARGIN,
            insets = insets,
        )
    }

    val singleEnd = state.to ?: state.from
    if (singleEnd != null) {
        endpointFramingPoints(model, singleEnd, s)?.let { endPts ->
            return StationCamera.fittingPoints(
                points = endPts,
                aspect = aspect,
                yaw = c.yaw,
                pitch = c.pitch.coerceIn(0.58, 1.12),
                margin = FRAME_MARGIN,
                insets = insets,
            )
        }
    }

    val corePts = coreStationFramingPoints(solid, model, scene, s)
    return StationCamera.fittingPoints(
        points = corePts,
        aspect = aspect,
        yaw = c.yaw,
        pitch = c.pitch.coerceIn(0.58, 1.15),
        margin = FRAME_MARGIN,
        insets = insets,
    )
}

/** A share of the usable half-view kept free round what is framed. */
private const val FRAME_MARGIN = 0.14

/**
 * The view of your train, when it is what is at hand: asked for (Show the train, a coach chosen), opened for boarding
 * without a walk yet, or the walk's last step at the train's platform.
 */
@JvmOverloads
internal fun trainFraming(
    state: StationViewState,
    model: Station3D.Model,
    aspect: Double,
    insets: StationViewportInsets? = null,
): StationCamera? {
    val t = state.train?.takeIf { it.cars.isNotEmpty() } ?: return null
    val r = state.route
    val atTrain = (state.to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
    val lastStep = r != null && state.step == r.steps.size - 1 && atTrain && state.trainSector != null
    val opening = r == null && atTrain
    if (!state.frameOnTrain && !lastStep && !opening) return null
    return StationFly.trainCamera(
        model = model,
        train = t,
        aspect = aspect,
        stretch = state.stretch.toDouble(),
        sector = state.trainSector,
        selectedCoach = state.selectedCoach,
        frameOnTrain = state.frameOnTrain,
        currentCamera = state.camera,
        margin = FRAME_MARGIN,
        insets = insets,
    )
}

private fun boxCorners(box: DoubleArray, stretch: Double): List<DoubleArray> {
    val out = ArrayList<DoubleArray>(8)
    for (i in 0 until 8) {
        out.add(
            doubleArrayOf(
                if (i and 1 == 0) box[0] else box[3],
                (if (i and 2 == 0) box[1] else box[4]) * stretch,
                if (i and 4 == 0) box[2] else box[5],
            ),
        )
    }
    return out
}

private fun addPaddedPlanPoint(
    out: MutableList<DoubleArray>,
    x: Double,
    y: Double,
    h0: Double,
    h1: Double,
    pad: Double,
) {
    for (dx in listOf(-pad, pad)) {
        for (dy in listOf(-pad, pad)) {
            out.add(doubleArrayOf(x + dx, h0, -(y + dy)))
            out.add(doubleArrayOf(x + dx, h1, -(y + dy)))
        }
    }
}

private fun ringAreaSqM(ring: List<XY>): Double {
    if (ring.size < 3) return 0.0
    var a = 0.0
    for (i in ring.indices) {
        val p = ring[i]
        val q = ring[(i + 1) % ring.size]
        a += p.x * q.y - q.x * p.y
    }
    return abs(a) * 0.5
}

private fun wholeStationFramingPoints(
    solid: StationSolid?,
    model: Station3D.Model,
    scene: StationScene,
    stretch: Double,
): List<DoubleArray> {
    val out = ArrayList<DoubleArray>()
    if (solid != null) {
        for (sl in solid.slabs) {
            val ring = sl.rings.firstOrNull() ?: continue
            if (ring.size < 3) continue
            val h0 = sl.z * stretch
            val h1 = (sl.z + 3.0) * stretch
            for (p in ring) {
                out.add(doubleArrayOf(p.x, h0, -p.y))
                out.add(doubleArrayOf(p.x, h1, -p.y))
            }
        }
        if (model.layoutNote != null) {
            for (tr in solid.tracks) {
                val h = tr.z * stretch
                for (p in tr.line) out.add(doubleArrayOf(p.x, h, -p.y))
            }
            for (lb in solid.labels) out.add(doubleArrayOf(lb.x, lb.z * stretch, -lb.y))
        }
    }
    return if (out.size >= 3) out else boxCorners(scene.box, stretch)
}

private fun floorFramingPoints(
    solid: StationSolid?,
    model: Station3D.Model,
    scene: StationScene,
    focusLevel: Double,
    stretch: Double,
): List<DoubleArray> {
    val h0 = model.z(focusLevel) * stretch
    val h1 = (model.z(focusLevel) + 3.5) * stretch
    val slabs =
        solid?.slabs?.filter { abs(it.level - focusLevel) < 0.26 && (it.rings.firstOrNull()?.size ?: 0) >= 3 }.orEmpty()
    if (slabs.isNotEmpty()) {
        val major = slabs.filter { ringAreaSqM(it.rings[0]) >= 350.0 }
        val chosen =
            if (major.isNotEmpty() && major.size < slabs.size) {
                var mx0 = Double.POSITIVE_INFINITY
                var mx1 = Double.NEGATIVE_INFINITY
                var my0 = Double.POSITIVE_INFINITY
                var my1 = Double.NEGATIVE_INFINITY
                for (sl in major) for (p in sl.rings[0]) {
                    mx0 = min(mx0, p.x)
                    mx1 = max(mx1, p.x)
                    my0 = min(my0, p.y)
                    my1 = max(my1, p.y)
                }
                slabs
                    .filter { sl ->
                        if (ringAreaSqM(sl.rings[0]) >= 350.0) true
                        else {
                            val c = sl.rings[0]
                            val cx = c.sumOf { it.x } / c.size
                            val cy = c.sumOf { it.y } / c.size
                            cx in (mx0 - 120.0)..(mx1 + 120.0) && cy in (my0 - 120.0)..(my1 + 120.0)
                        }
                    }
                    .ifEmpty { major }
            } else slabs
        val out = ArrayList<DoubleArray>()
        for (sl in chosen) {
            val sh0 = sl.z * stretch
            val sh1 = (sl.z + 3.5) * stretch
            for (p in sl.rings[0]) {
                out.add(doubleArrayOf(p.x, sh0, -p.y))
                out.add(doubleArrayOf(p.x, sh1, -p.y))
            }
        }
        if (out.size >= 3) return out
    }

    val areas = model.areas.filter { abs(it.level - focusLevel) < 0.26 && it.ring.size >= 3 }
    if (areas.isNotEmpty()) {
        val out = ArrayList<DoubleArray>()
        for (a in areas) for (p in a.ring) {
            out.add(doubleArrayOf(p.x, h0, -p.y))
            out.add(doubleArrayOf(p.x, h1, -p.y))
        }
        if (out.size >= 3) return out
    }

    val out = ArrayList<DoubleArray>()
    for (n in model.graph.nodes) if (abs(n.level - focusLevel) < 0.45) addPaddedPlanPoint(out, n.x, n.y, h0, h1, 14.0)
    for (st in model.stops) if (abs(st.level - focusLevel) < 0.45)
        addPaddedPlanPoint(out, st.xy.x, st.xy.y, h0, h1, 18.0)
    for (en in model.entrances) if (abs(en.level - focusLevel) < 0.45)
        addPaddedPlanPoint(out, en.xy.x, en.xy.y, h0, h1, 18.0)
    if (out.size >= 3) return out

    val b = scene.box
    return listOf(
        doubleArrayOf(b[0], h0, b[2]),
        doubleArrayOf(b[3], h0, b[2]),
        doubleArrayOf(b[0], h0, b[5]),
        doubleArrayOf(b[3], h0, b[5]),
        doubleArrayOf(b[0], h1, b[2]),
        doubleArrayOf(b[3], h1, b[2]),
        doubleArrayOf(b[0], h1, b[5]),
        doubleArrayOf(b[3], h1, b[5]),
    )
}

private fun routeFramingPoints(
    state: StationViewState,
    model: Station3D.Model,
    route: StationRouter.Route,
    stretch: Double,
): List<DoubleArray> {
    val st = state.currentStep
    val out = ArrayList<DoubleArray>()
    if (st != null) {
        val isConn =
            st.kind != StationRouter.StepKind.WALK &&
                st.kind != StationRouter.StepKind.ARRIVE &&
                st.kind != StationRouter.StepKind.ELEVATOR
        val i0 = if (isConn) min(st.from, route.points.size - 1) else max(0, min(st.from, route.points.size - 1) - 1)
        val i1 =
            if (isConn) min(max(st.to, st.from) + 1, route.points.size)
            else min(max(st.to, st.from) + 2, route.points.size)
        val pad = if (isConn) 6.0 else 8.0
        for (p in route.points.subList(i0, max(i0 + 1, i1))) {
            val h = model.z(p.level) * stretch
            addPaddedPlanPoint(out, p.x, p.y, h, h + 3.2 * stretch, pad)
        }
        return out
    }
    for (p in route.points) {
        val h = model.z(p.level) * stretch
        addPaddedPlanPoint(out, p.x, p.y, h, h + 3.2 * stretch, 8.0)
    }
    val t = state.train
    val atTrain =
        t != null &&
            t.cars.isNotEmpty() &&
            (state.to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
    if (t != null && atTrain) {
        val endPt = route.points.last()
        val f = StationTrain.focus(t, state.trainSector, null)
        if (f != null && f.points.any { hypot(it.x - endPt.x, it.y - endPt.y) <= 65.0 }) {
            val th = model.z(t.level) * stretch
            val topClear = (if (t.narrow) 4.3 else 5.0) * stretch
            for (fp in f.points) {
                out.add(doubleArrayOf(fp.x, th, -fp.y))
                out.add(doubleArrayOf(fp.x, th + topClear, -fp.y))
            }
        }
    }
    return out
}

private fun endpointFramingPoints(
    model: Station3D.Model,
    point: StationPoint,
    stretch: Double,
): List<DoubleArray>? {
    val out = ArrayList<DoubleArray>()
    when (point) {
        is StationPoint.Platform -> {
            val key = StationRouter.platformKey(point.ref)
            if (key.isEmpty()) return null
            val stop =
                model.stops.firstOrNull { it.isTrain && StationRouter.platformKey(it.ref) == key }
                    ?: model.stops.firstOrNull { StationRouter.platformKey(it.ref) == key }
            val lv = stop?.level ?: 0.0
            val h0 = model.z(lv) * stretch
            val h1 = (model.z(lv) + 4.5) * stretch
            val secKey = point.sector?.let { StationTrain.sectorKey(it) }?.takeIf { it.isNotEmpty() }
            if (secKey != null) {
                val spans =
                    model.sectorSpans.filter {
                        StationRouter.platformKey(it.ref) == key && StationTrain.sectorKey(it.name) == secKey
                    }
                for (sp in spans) {
                    addPaddedPlanPoint(out, sp.a.x, sp.a.y, h0, h1, 20.0)
                    addPaddedPlanPoint(out, sp.b.x, sp.b.y, h0, h1, 20.0)
                }
                if (out.isEmpty()) {
                    val marks =
                        model.sectors.filter {
                            StationRouter.platformKey(it.ref) == key &&
                                StationTrain.sectorKey(it.name) == secKey &&
                                it.xy != null
                        }
                    for (mk in marks) addPaddedPlanPoint(out, mk.xy!!.x, mk.xy.y, h0, h1, 26.0)
                }
            }
            if (out.isEmpty()) {
                val platAreas =
                    model.areas.filter {
                        it.kind == Station3D.AreaKind.PLATFORM &&
                            it.ring.size >= 3 &&
                            it.refs.any { r -> StationRouter.platformKey(r) == key }
                    }
                for (a in platAreas) {
                    val ah0 = model.z(a.level) * stretch
                    val ah1 = (model.z(a.level) + 4.5) * stretch
                    for (p in a.ring) {
                        out.add(doubleArrayOf(p.x, ah0, -p.y))
                        out.add(doubleArrayOf(p.x, ah1, -p.y))
                    }
                }
            }
            if (out.isEmpty() && stop != null) {
                addPaddedPlanPoint(out, stop.xy.x, stop.xy.y, h0, h1, 32.0)
            }
        }
        is StationPoint.Entrance -> {
            val matches = model.entrances.filter { it.name.equals(point.name, ignoreCase = true) }
            for (en in matches) {
                val h0 = model.z(en.level) * stretch
                addPaddedPlanPoint(out, en.xy.x, en.xy.y, h0, h0 + 4.0 * stretch, 28.0)
            }
        }
        is StationPoint.Coordinate -> {
            val xy = model.toLocal(point.latitude, point.longitude)
            if (hypot(xy.x, xy.y) <= 1200.0) {
                val h0 = model.z(point.level ?: 0.0) * stretch
                addPaddedPlanPoint(out, xy.x, xy.y, h0, h0 + 4.0 * stretch, 28.0)
            }
        }
    }
    return out.takeIf { it.size >= 2 }
}

private fun coreStationFramingPoints(
    solid: StationSolid?,
    model: Station3D.Model,
    scene: StationScene,
    stretch: Double,
): List<DoubleArray> {
    val trainStops = model.stops.filter { it.isTrain }
    if (trainStops.isEmpty()) return wholeStationFramingPoints(solid, model, scene, stretch)
    var tx0 = Double.POSITIVE_INFINITY
    var tx1 = Double.NEGATIVE_INFINITY
    var ty0 = Double.POSITIVE_INFINITY
    var ty1 = Double.NEGATIVE_INFINITY
    for (st in trainStops) {
        tx0 = min(tx0, st.xy.x)
        tx1 = max(tx1, st.xy.x)
        ty0 = min(ty0, st.xy.y)
        ty1 = max(ty1, st.xy.y)
    }
    val out = ArrayList<DoubleArray>()
    for (st in trainStops) {
        val h0 = model.z(st.level) * stretch
        addPaddedPlanPoint(out, st.xy.x, st.xy.y, h0, h0 + 4.5 * stretch, 32.0)
    }
    for (en in model.entrances) {
        if (en.xy.x in (tx0 - 95.0)..(tx1 + 95.0) && en.xy.y in (ty0 - 95.0)..(ty1 + 95.0)) {
            val h0 = model.z(en.level) * stretch
            addPaddedPlanPoint(out, en.xy.x, en.xy.y, h0, h0 + 3.5 * stretch, 16.0)
        }
    }
    if (solid != null) {
        for (sl in solid.slabs) {
            val ring = sl.rings.firstOrNull() ?: continue
            if (ring.size < 3) continue
            val cx = ring.sumOf { it.x } / ring.size
            val cy = ring.sumOf { it.y } / ring.size
            if (cx in (tx0 - 110.0)..(tx1 + 110.0) && cy in (ty0 - 110.0)..(ty1 + 110.0)) {
                val h0 = sl.z * stretch
                val h1 = (sl.z + 3.0) * stretch
                for (p in ring) {
                    if (p.x in (tx0 - 150.0)..(tx1 + 150.0) && p.y in (ty0 - 150.0)..(ty1 + 150.0)) {
                        out.add(doubleArrayOf(p.x, h0, -p.y))
                        out.add(doubleArrayOf(p.x, h1, -p.y))
                    }
                }
            }
        }
    }
    return if (out.size >= 3) out else wholeStationFramingPoints(solid, model, scene, stretch)
}

/** Whether a name's box (left, top, right, bottom) lies wholly inside a view w × h. */
internal fun labelFits(left: Float, top: Float, right: Float, bottom: Float, w: Float, h: Float): Boolean =
    left >= 0f && top >= 0f && right <= w && bottom <= h

/**
 * Prioritized, multilingual 3D labels over the view (`.sx-labels` in `station-view.css`):
 * - rail destination/origin platforms highlighted in route gold, other rail platforms in crisp dark pills;
 * - floor slabs labeled at their outer edge;
 * - bus/tram bays on unused roofs (`W..R`) and distant entrances on unrelated buildings culled during rail walks;
 * - never overlaps another label OR any floating button, header, floor rail, or bottom card ([obstacles]).
 */
@Composable
private fun LabelOverlay(
    state: StationViewState,
    scene: StationScene,
    size: IntSize,
    obstacles: List<Rect>,
) {
    val measurer = rememberTextMeasurer(cacheSize = 256)
    val colors = santiagoColors
    val density = LocalDensity.current
    val language = currentTranslationSnapshot().language

    val styles =
        remember(colors) {
            mapOf(
                "platform-selected" to
                    TextStyle(fontSize = 13.5.sp, fontWeight = FontWeight.ExtraBold, color = Color(0xFF14161A)),
                "platform" to TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "bay" to TextStyle(fontSize = 11.5.sp, fontWeight = FontWeight.Bold, color = colors.barText),
                "level" to TextStyle(fontSize = 11.5.sp, fontWeight = FontWeight.Bold, color = colors.barSecondary),
                "entrance-selected" to TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "entrance" to TextStyle(fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = Color.White),
                "endpoint-start" to TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "endpoint-end" to TextStyle(fontSize = 12.5.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "place" to TextStyle(fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = colors.barText),
                "room" to TextStyle(fontSize = 11.sp, fontWeight = FontWeight.Medium, color = colors.barSecondary),
                "sector" to TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "coach" to TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFFBDF0FF)),
                "coach-pick" to TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Bold, color = Color.White),
                "coach-selected" to
                    TextStyle(fontSize = 14.sp, fontWeight = FontWeight.ExtraBold, color = Color(0xFF14161A)),
            )
        }
    val backs =
        remember(colors) {
            mapOf(
                "platform-selected" to Color(0xFFFFCA28),
                "platform" to Color(0xFF14161A),
                "bay" to colors.barBg.copy(alpha = 0.92f),
                "level" to colors.barBg.copy(alpha = 0.86f),
                "entrance-selected" to Color(0xFF197A41),
                "entrance" to Color(0xFF197A41),
                "endpoint-start" to Color(0xFF197A41),
                "endpoint-end" to Color(0xFFD6293D),
                "place" to colors.barBg.copy(alpha = 0.90f),
                "room" to colors.barBg.copy(alpha = 0.80f),
                "sector" to Color(0xFF1F3A8A),
                "coach" to Color(0xD9082838),
                "coach-pick" to colors.userBlue,
                "coach-selected" to Color(0xFFFFCA28),
            )
        }

    val model = state.loaded?.model
    val train = state.train
    val selected = state.selectedCoach
    val trainLabels =
        remember(train, model, selected) {
            if (train != null && model != null) StationTrain.labels(model, train, selected) else emptyList()
        }
    val boardingFloor = state.trainFloor
    val ordered =
        remember(
            scene,
            trainLabels,
            boardingFloor,
            model,
            state.route,
            state.from,
            state.to,
            state.focusLevel,
            state.allFloors,
            state.frameWhole,
            state.step,
            state.playing,
            state.pov,
            language,
        ) {
            prepareDisplayLabels(
                sceneLabels = scene.labels,
                trainLabels = trainLabels,
                model = model,
                route = state.route,
                from = state.from,
                to = state.to,
                focusLevel = state.focusLevel,
                allFloors = state.allFloors,
                frameWhole = state.frameWhole,
                step = state.step,
                playing = state.playing,
                pov = state.pov,
                language = language,
                boardingFloor = boardingFloor,
            )
        }

    val layouts =
        remember(scene, styles, density.density, density.fontScale, language) {
            HashMap<String, TextLayoutResult>()
        }
    val padX = with(density) { 6.dp.toPx() }
    val padY = with(density) { 3.dp.toPx() }
    val edgePad = with(density) { 6.dp.toPx() }
    val gapPad = with(density) { 3.dp.toPx() }
    val markerGap = with(density) { 6.dp.toPx() }
    val markerBodyPad = with(density) { 6.dp.toPx() }
    val markerHaloPad = with(density) { 24.dp.toPx() }
    val projected = remember { FloatArray(3) }
    val strokePx = with(density) { 1.dp.toPx() }
    val sight = remember(ordered, state.walk) { StationSight(state.walk, ordered) }
    val cap = labelCapForState(state.route != null, state.frameWhole, state.step, state.playing, state.pov)
    val hairColor = colors.hair

    Canvas(Modifier.fillMaxSize().clipToBounds()) {
        val w = size.width.toFloat()
        val h = size.height.toFloat()
        if (w <= 2f * edgePad || h <= 2f * edgePad) return@Canvas
        val cam = state.camera
        val m = cam.viewProjection(w, h)
        val (lo, hi) = state.focus
        val stretch = state.stretch
        val markerZones =
            buildEndpointMarkerZones(
                route = state.route,
                model = model,
                camera = cam,
                stretch = stretch,
                viewportWidthPx = w,
                viewportHeightPx = h,
                bodyPadPx = markerBodyPad,
                haloPadPx = markerHaloPad,
                viewProj = m,
                scratch = projected,
            )
        val hasActiveRouteEnds = state.route != null && !state.route!!.same
        val manualFloorCap = state.focusLevel != null || state.trainFloor != null
        val taken = ArrayList<Rect>(cap)
        var shown = 0
        val eye = if (cam.firstPerson) cam.eye() else null
        val eyeLevel = if (eye != null) state.povPose()?.point?.level else null
        val hidden = if (eye != null && eyeLevel != null) sight.hidden(XY(eye[0], -eye[2]), eyeLevel) else null

        for ((i, l) in ordered.withIndex()) {
            val isRouteEndpoint = hasActiveRouteEnds && l.endpointRole != ENDPOINT_ROLE_NONE
            if (eye != null) {
                if (eyeLevel != null && abs(l.level - eyeLevel) > 0.5) continue
                val d = kotlin.math.sqrt((l.x - eye[0]) * (l.x - eye[0]) + (l.z - eye[2]) * (l.z - eye[2]))
                if (d > (if (l.visualKind == "room") 45.0 else StationSight.FAR) || hidden?.get(i) == true) continue
            } else {
                if (l.level > hi + 0.01 && (manualFloorCap || !isRouteEndpoint)) continue
                val isPrimaryPlat = l.visualKind == "platform" || l.visualKind == "platform-selected"
                if (l.level < lo - 0.01 && !isPrimaryPlat && !isRouteEndpoint) continue
                if (cam.distance > l.maxDistance) continue
            }
            val p = StationCamera.project(m, l.x.toFloat(), (l.y * stretch).toFloat(), l.z.toFloat(), w, h, projected)
            if (
                (!isRouteEndpoint || !l.baseY.isFinite()) &&
                    (p == null || p[2] > 1f || p[0] < -50f || p[0] > w + 50f || p[1] < -20f || p[1] > h + 20f)
            )
                continue

            val tl =
                layouts.getOrPut(l.layoutKey) {
                    measurer.measure(l.shownText, styles[l.visualKind] ?: styles.getValue("place"))
                }
            val rw = tl.size.width + 2f * padX
            val rh = tl.size.height + 2f * padY
            val rect =
                chooseLabelRect(
                    label = l,
                    viewProj = m,
                    stretch = stretch,
                    labelWidthPx = rw,
                    labelHeightPx = rh,
                    viewportWidthPx = w,
                    viewportHeightPx = h,
                    edgePadPx = edgePad,
                    gapPadPx = gapPad,
                    markerGapPx = markerGap,
                    obstacles = obstacles,
                    taken = taken,
                    markerZones = markerZones,
                    projected = p,
                ) ?: continue
            taken.add(Rect(rect.left - gapPad, rect.top - gapPad, rect.right + gapPad, rect.bottom + gapPad))

            val faint = !cam.firstPerson && l.level < lo - 0.01 && !isRouteEndpoint
            val corner = CornerRadius(if (isPillLabel(l.visualKind)) rh / 2f else 6.dp.toPx())
            val alpha = if (faint) 0.48f else 1f
            drawRoundRect(
                color = backs[l.visualKind] ?: colors.barBg,
                topLeft = rect.topLeft,
                size = Size(rw, rh),
                cornerRadius = corner,
                alpha = alpha,
            )
            val borderCol =
                when (l.visualKind) {
                    "platform-selected",
                    "coach-selected" -> Color(0xFF14161A)
                    "place",
                    "level",
                    "bay",
                    "room" -> hairColor
                    else -> null
                }
            if (borderCol != null) {
                drawRoundRect(
                    color = borderCol,
                    topLeft = rect.topLeft,
                    size = Size(rw, rh),
                    cornerRadius = corner,
                    style = Stroke(width = strokePx),
                    alpha = alpha,
                )
            }
            drawText(tl, topLeft = Offset(rect.left + padX, rect.top + padY), alpha = if (faint) 0.55f else 1f)
            if (++shown >= cap) break
        }
    }
}

private fun isPillLabel(visualKind: String): Boolean =
    visualKind == "platform" ||
        visualKind == "platform-selected" ||
        visualKind == "coach-selected" ||
        visualKind == "coach-pick" ||
        visualKind == "endpoint-start" ||
        visualKind == "endpoint-end"

/** "45 s", "3 min". */
internal fun fmtDuration(s: Int): String = if (s < 60) "$s s" else "${(s + 30) / 60} min"

/**
 * The model's platform ref for the boarding platform ("7", "7A-D", "Gleis 7"), or null when the model has no such
 * platform.
 */
internal fun boardingRef(model: Station3D.Model, b: BoardingCoaches): String? =
    model.platformRefs.firstOrNull { StationTrain.samePlatform(it, b.platformLabel) }

internal fun app.omniroute.santiago.board.BoardingCoach.toTrainCoach() =
    StationTrain.Coach(
        number,
        travelClass,
        sectors,
        recommended,
        wheelchair,
        bike,
        closed,
        StationTrain.CoachKind.valueOf(kind.name),
        lengthM.toDouble(),
        declassed,
        family,
    )
