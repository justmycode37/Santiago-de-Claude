package app.omniroute.santiago.stations

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.indoor.IndoorStation
import app.omniroute.santiago.indoor.RecentSign
import app.omniroute.santiago.indoor.SignMatch
import app.omniroute.santiago.indoor.rememberIndoorStation
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.ui.MapSystemBars
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.santiagoColors
import kotlin.math.max
import kotlin.math.min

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
    /** The coach and the door chosen for the whole ride, of the train of [boarding] and of the one you come with. */
    boardPlan: StationTrain.Plan? = null,
    alightPlan: StationTrain.Plan? = null,
    /** The journey's walk through a station that has a layout only. */
    journeyWalk: StationJourneyWalk? = null,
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
                journeyWalk = journeyWalk,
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
    LaunchedEffect(shownHere, shownAccuracy) { state.updateHere(shownHere, shownAccuracy) }

    // Back leaves first person, then a tapped platform's choice, then a selected coach, before closing the view
    BackHandler(enabled = state.pov) { state.setFirstPerson(false) }
    BackHandler(enabled = (state.tapped != null || state.tappedAt != null) && !state.pov) { state.clearTap() }
    BackHandler(enabled = state.selectedCoach != null && state.tapped == null && state.tappedAt == null && !state.pov) {
        state.clearCoach()
    }

    // your train: placed where the model has the platform's sectors; the walk to that platform goes to the best door of
    // the recommended coaches, else to their sector
    var boardingRouted by remember(stationId, boarding?.platformLabel) { mutableStateOf(false) }
    LaunchedEffect(state.loaded, boarding, rides, boardPlan, alightPlan) {
        val m = state.loaded?.model ?: return@LaunchedEffect
        val b = boarding
        val ref = b?.let { boardingRef(m, it) }
        val nextTrain =
            if (b != null && ref != null) {
                StationTrain.boarded(m, ref, b.coaches.map { it.toTrainCoach() }, b.sectors, boardPlan)
            } else null
        val otherDoors = StationTrain.boardingDoors(state.train) != StationTrain.boardingDoors(nextTrain)
        // (the coaches of the other train may come later, and leave the choice in this one)
        state.board(nextTrain)
        state.rides =
            if (b != null && ref != null)
                listOf(
                    StationTrain.Ride(
                        "train",
                        b.stationUic ?: uic.orEmpty(),
                        ref,
                        b.sectors,
                        b.coaches.map { it.toTrainCoach() },
                        title = rides.firstOrNull { !it.arriving }?.title.orEmpty(),
                    ),
                ) + rides.arriving(alightPlan)
            else rides.arriving(alightPlan)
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
        if (!routed && otherDoors && state.goesToTrain) state.computeRoute(stays = true)
        state.arrive(
            rides
                .firstOrNull { it.arriving && it.service != null }
                ?.let { ride -> alightPlan?.end?.door?.let { Pair(ride.ref, it) } },
        )
    }

    LaunchedEffect(
        state.loaded,
        state.train,
        state.rides,
        state.route,
        state.selectedCoach,
        state.trainSector,
        boardPlan,
    ) {
        state.tellTrains(boardPlan)
    }

    val scheme = MaterialTheme.colorScheme
    val dark = scheme.background.luminance() < 0.4f
    val backdrop = if (dark) DarkBackdrop else LightBackdrop
    // the journey's step-free setting follows the caller
    LaunchedEffect(stepFree) {
        if (state.prefs.stepFree != stepFree) state.updatePrefs(state.prefs.copy(stepFree = stepFree))
    }

    LaunchedEffect(journeyWalk) {
        if (state.journeyWalk != journeyWalk) {
            state.journeyWalk = journeyWalk
            state.computeRoute()
        }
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
            state.open(key, StationCatalog.load(context, key))
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            android.util.Log.w("StationScreen", "3D view of $stationId", e)
            state.loadError = "The 3D view could not be loaded."
        }
    }
    StationScreenLayout(
        state = state,
        backdrop = backdrop,
        uic = uic,
        title = title,
        boarding = boarding,
        indoor = indoor,
        onBack = onBack,
        onDepartures = onDepartures,
        onStepFreeChange = onStepFreeChange,
        onScanSign = onScanSign,
        modifier = modifier,
        onPlacedHere = { at -> indoor?.here(at.level, at.xy.x, at.xy.y) },
    )
}

/**
 * Full-bleed station layout with floating Santiago header, right-hand floor rail & camera controls, and responsive
 * bottom/side guidance sheet over the engine's surface. Compose tests on the JVM have no engine ([hasEngine]).
 */
@Composable
internal fun StationScreenLayout(
    state: StationViewState,
    backdrop: Color,
    uic: String?,
    title: String? = null,
    boarding: BoardingCoaches? = null,
    indoor: IndoorStation? = null,
    onBack: () -> Unit,
    onDepartures: () -> Unit,
    onStepFreeChange: ((Boolean) -> Unit)? = null,
    onScanSign: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    hasEngine: Boolean = true,
    onPlacedHere: (StationSpot) -> Unit = {},
) {
    val colors = santiagoColors
    val density = LocalDensity.current
    val language = currentTranslationSnapshot().language
    val err = state.loadError
    var surface by remember { mutableStateOf<StationSurface?>(null) }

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
        val showRightControls = err == null && state.loaded != null && railAvailableDp >= 56.dp
        val localRightRailRect =
            remember(rightRailBounds, viewportOrigin, showRightControls) {
                if (!showRightControls) Rect.Zero else expandObstacleRect(rightRailBounds, viewportOrigin, 0f)
            }
        val covered =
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
                coveredEdges(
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
            if (state.loaded != null) StationViewport(state, backdrop, covered, hasEngine) { surface = it }
            if (!state.shown.ready && (hasEngine || state.loaded == null)) {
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
            if (err == null && state.loaded != null) {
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
                } else if (state.trainFloor != null) {
                    ViewportNote(trStation("The floors above are lifted away."))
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
                            onZoom = { surface?.zoom(it) },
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
                            onZoom = { surface?.zoom(it) },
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

/** The station as the engine draws it. */
@Composable
private fun StationViewport(
    state: StationViewState,
    backdrop: Color,
    covered: List<Int>,
    hasEngine: Boolean,
    onSurface: (StationSurface?) -> Unit,
) {
    val model = state.loaded?.model ?: return
    val language = currentTranslationSnapshot().language
    val style = if (backdrop == DarkBackdrop) BaseMap.NIGHT else BaseMap.DAY
    val fontScale = LocalDensity.current.fontScale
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
    val seen = Modifier.fillMaxSize().semantics { contentDescription = description }
    if (!hasEngine) return Box(seen)

    var view by remember { mutableStateOf<StationSurface?>(null) }
    AndroidView(
        factory = { context ->
            StationSurface(context, style, state).also {
                view = it
                onSurface(it)
            }
        },
        onRelease = {
            onSurface(null)
            it.close()
        },
        update = {
            it.show(style)
            it.cover(covered.toIntArray())
            // (until there is a picture: a surface shows black)
            if (state.shown.ready) it.background = null else it.setBackgroundColor(backdrop.toArgb())
        },
        modifier = seen,
    )
    LaunchedEffect(fontScale) { state.textSize(fontScale) }
    val isReady = state.shown.ready
    LaunchedEffect(view, language, isReady) { if (isReady) view?.speak(language) }
    // what nobody sees is not drawn
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, view) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    state.pause()
                    view?.running(false)
                }
                Lifecycle.Event.ON_RESUME -> view?.running(true)
                else -> {}
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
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

/** "45 s", "3 min". */
internal fun fmtDuration(s: Int): String = if (s < 60) "$s s" else "${(s + 30) / 60} min"

/**
 * The model's platform ref for the boarding platform ("7", "7A-D", "Gleis 7"), or null when the model has no such
 * platform.
 */
internal fun boardingRef(model: Station3D.Model, b: BoardingCoaches): String? =
    model.platformRefs.firstOrNull { StationTrain.samePlatform(it, b.platformLabel) }

/** With the coach marked that you arrive in. */
private fun List<StationTrain.Ride>.arriving(plan: StationTrain.Plan?) = map { ride ->
    val mine = plan?.end?.index
    if (mine == null || !ride.arriving) ride
    else ride.copy(coaches = ride.coaches.mapIndexed { i, c -> c.copy(recommended = i == mine) })
}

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
