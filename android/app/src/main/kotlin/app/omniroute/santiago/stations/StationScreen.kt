package app.omniroute.santiago.stations

import android.opengl.GLSurfaceView
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateRotation
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.automirrored.filled.NavigateBefore
import androidx.compose.material.icons.automirrored.filled.NavigateNext
import androidx.compose.material.icons.automirrored.filled.TrendingUp
import androidx.compose.material.icons.automirrored.filled.Accessible
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Apartment
import androidx.compose.material.icons.filled.CenterFocusStrong
import androidx.compose.material.icons.filled.Elevator
import androidx.compose.material.icons.filled.Escalator
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Height
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.OpenInBrowser
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.Stairs
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Train
import androidx.compose.material.icons.automirrored.filled.DirectionsBike
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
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
import app.omniroute.santiago.indoor.IndoorStatus
import app.omniroute.santiago.indoor.RecentSign
import app.omniroute.santiago.indoor.SignMatch
import app.omniroute.santiago.indoor.rememberIndoorStation
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kotlinx.coroutines.delay
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.exp
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.tan

/**
 * The 3D view of a station with the walk through it, full screen (the caller applies `safeDrawingPadding`).
 *
 * @param stationId a model key ("bern"), a UIC number ("8507000") or the engine's station id ("st:Parentch:1:sloid:7000")
 * @param fromPlatform / [toPlatform] the walk's ends as platform names ("7", "7A-D", "Kante H"); either may be null, the
 *   traveller then picks it in the card. [from] / [to] take any end (an entrance, a position) and win over these.
 * @param stepFree the journey's step-free setting; the traveller can change it here too
 * @param onOpenWeb opens the web app's station view (the fallback when this one cannot draw)
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StationScreen(
    stationId: String,
    fromPlatform: String?,
    toPlatform: String?,
    stepFree: Boolean,
    onBack: () -> Unit,
    onOpenWeb: () -> Unit,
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
     * Where you are, as the caller knows it (the phone's location or an indoor position): drawn as a puck where its level
     * is known, and a fix on the way sets the step at hand. Nothing is measured here.
     */
    here: StationPoint.Coordinate? = null,
    /** The accuracy of [here] in metres, if known (fixes worse than 40 m are not used for the step). */
    hereAccuracy: Double? = null,
    /**
     * Offer "Read a sign": the caller opens its own camera screen and, once the text is read, passes it in as
     * [signText]. Null: no button.
     */
    onScanSign: (() -> Unit)? = null,
    /** The text of one sign read by the caller's camera (or typed); counted once as indoor evidence, then [onSignConsumed]. */
    signText: String? = null,
    /** Called once [signText] has been taken (or cannot be used, when the station has no 3D model): clear it then. */
    onSignConsumed: () -> Unit = {},
    /**
     * Your train's coaches at its platform (board's formation): drawn on the track where the model has the platform's
     * sectors, the recommended coaches marked, and the walk taken to their sector when it ends at that platform. Where
     * the model has no sectors for it, only the coach list is shown.
     */
    boarding: BoardingCoaches? = null,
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
    val state = remember(stationId) {
        StationViewState(
            stationId, scope,
            from ?: fromPlatform?.takeIf { it.isNotBlank() }?.let { StationPoint.Platform(it, uic, fromSector) },
            to ?: toPlatform?.takeIf { it.isNotBlank() }?.let { StationPoint.Platform(it, uic, toSector) },
            StationRouter.Prefs(stepFree = stepFree, fewerStairs = fewerStairs, noEscalators = noEscalators, wheelchair = wheelchair, walkKmh = walkKmh, day = day),
            firstPersonOffered = firstPerson,
        )
    }
    // the indoor position (indoor/): GPS, signs, the journey's start and the motion sensors, all on the device. What it
    // shows replaces the plain fix only once something says you are really here, with a floor only when it is sure
    val indoor = rememberIndoorStation(state.loaded?.model, state.key, day)
    // earlier readings: only those handed in when this station opened; departures: always the latest
    val pendingSigns by rememberUpdatedState(recentSigns)
    val currentDepartures by rememberUpdatedState(departures)
    val hereTakenMs = remember(here, hereAccuracy, hereAgeMs) { android.os.SystemClock.elapsedRealtime() - (hereAgeMs ?: 0L).coerceAtLeast(0L) }
    LaunchedEffect(here, hereAccuracy, hereTakenMs, indoor) {
        if (here == null || indoor == null) return@LaunchedEffect
        indoor.gps(here.latitude, here.longitude, hereAccuracy, hereTakenMs)
        indoor.recentSigns(pendingSigns, currentDepartures)
    }
    LaunchedEffect(indoor, state.from) { (state.from as? StationPoint.Platform)?.let { indoor?.journeyStart(it.ref) } }
    LaunchedEffect(signText, indoor, state.loadError) {
        val text = signText ?: return@LaunchedEffect
        if (indoor != null) { indoor.sign(text, currentDepartures); onSignConsumed() } else if (state.loadError != null) onSignConsumed()
    }
    val indoorShown = indoor?.shown
    val shownHere = indoorShown?.let { StationPoint.Coordinate(it.lat, it.lng, it.level) } ?: state.placedHere ?: here
    val shownAccuracy = indoorShown?.accuracy ?: hereAccuracy
    LaunchedEffect(shownHere, shownAccuracy, state.route) { state.updateHere(shownHere, shownAccuracy) }
    // Back leaves first person, then a tapped platform's choice, before the view
    BackHandler(enabled = state.pov) { state.setFirstPerson(false) }
    BackHandler(enabled = (state.tapped != null || state.tappedAt != null) && !state.pov) { state.clearTap() }
    // your train: placed where the model has the platform's sectors; the walk to that platform goes to its sector
    var boardingRouted by remember(stationId, boarding?.platformLabel) { mutableStateOf(false) }
    LaunchedEffect(state.loaded, boarding) {
        val m = state.loaded?.model ?: return@LaunchedEffect
        val b = boarding
        val ref = b?.let { boardingRef(m, it) }
        state.train = if (b != null && ref != null) StationTrain.layout(m, ref, b.coaches.map { it.toTrainCoach() }, b.sectors) else null
        state.selectedCoach = null
        if (b == null || ref == null || boardingRouted) return@LaunchedEffect
        boardingRouted = true
        val sector = StationTrain.targetSector(m, ref, b.pickSectors)
        val t = state.to
        when {
            t is StationPoint.Platform && StationTrain.samePlatform(t.ref, ref) && t.sector == null && sector != null ->
                state.setEnds(state.from, t.copy(sector = sector))
            t == null && state.from != null && !(state.from is StationPoint.Platform && StationTrain.samePlatform((state.from as StationPoint.Platform).ref, ref)) ->
                state.setEnds(state.from, StationPoint.Platform(ref, uic, sector))
        }
    }
    val reduceMotion = remember {
        runCatching { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }.getOrDefault(false)
    }
    val scheme = MaterialTheme.colorScheme
    val dark = scheme.background.luminance() < 0.4f
    val palette = remember(dark, scheme.primary, scheme.surface) {
        (if (dark) StationPalette.DARK else StationPalette.LIGHT).copy(background = scheme.surface.toArgb())
    }

    // the journey's step-free setting follows the caller
    LaunchedEffect(stepFree) { if (state.prefs.stepFree != stepFree) state.updatePrefs(state.prefs.copy(stepFree = stepFree)) }

    // load the model and its 3D companion
    LaunchedEffect(stationId) {
        try {
            val key = stationKey(context, stationId) ?: run {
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
    // build the meshes off the main thread whenever the model, the colours or the buildings change
    LaunchedEffect(state.loaded, palette, state.buildings) {
        val l = state.loaded ?: return@LaunchedEffect
        state.scene = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
            StationGeometry.build(l.solid, l.model, palette, state.buildings)
        }
        if (state.route == null) state.frameTick++
    }

    Column(modifier.fillMaxSize().background(scheme.surface)) {
        TopAppBar(
            title = {
                Column {
                    Text(state.loaded?.model?.name ?: title ?: tr("Station"), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.semantics { heading() })
                    val r = state.route
                    if (r != null) Text("${fmtDuration(r.seconds)} · ${RouterWords.fmtDist(r.length.toDouble())}",
                        style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
                    else Text(tr("In the station"), style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
                }
            },
            navigationIcon = {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = tr("Close the 3D view")) }
            },
            actions = {
                IconButton(onClick = onOpenWeb) { Icon(Icons.Filled.OpenInBrowser, contentDescription = tr("Open the station in the web app")) }
            },
        )
        val err = state.loadError ?: state.glError
        if (err != null) {
            Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                Text(tr(err), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                Spacer(Modifier.size(16.dp))
                OutlinedButton(onClick = onOpenWeb) { Text(tr("Show it in the web app")) }
            }
            return@Column
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val scene = state.scene
            if (scene == null) {
                Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator()
                    Spacer(Modifier.size(12.dp))
                    Text(tr("Loading the station…"), modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            } else {
                StationViewport(state, scene, palette, reduceMotion, uic) { hit ->
                    // "I am here": evidence for the indoor position (on that floor, at that place), and the puck there
                    indoor?.here(hit.level, hit.x, hit.y)
                }
            }
        }
        StationPanel(state, onStepFreeChange, boarding = boarding, uic = uic) {
            val levelWord = tr("Level {1}")
            val levelLanguage = currentTranslationSnapshot().language
            IndoorStatus(indoor, levelName = { id -> state.loaded?.model?.levelInfo(id)?.name?.takeIf { it.isNotEmpty() }?.let { translateStationLevelName(it, levelLanguage) ?: it } ?: levelWord.replace("{1}", RouterWords.levelShort(id)) },
                onScanSign = onScanSign)
        }
    }
}

/** The GL view, the labels over it, the gestures and the camera buttons. */
@Composable
private fun StationViewport(state: StationViewState, scene: StationScene, palette: StationPalette, reduceMotion: Boolean, uic: String?,
                            onPlacedHere: (StationPick.Hit) -> Unit = {}) {
    val renderer = remember { StationRenderer() }
    var view by remember { mutableStateOf<GLSurfaceView?>(null) }
    var size by remember { mutableStateOf(IntSize(1, 1)) }
    val model = state.loaded?.model ?: return
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    // the GL thread's news to the main thread: a shader the device cannot make, the first frame drawn
    DisposableEffect(renderer) {
        val main = Handler(Looper.getMainLooper())
        val first = AtomicBoolean(false)
        renderer.onError = { msg ->
            android.util.Log.w("StationScreen", "3D view: $msg")
            main.post { state.glError = "The 3D view could not be shown" }
        }
        renderer.onDrawn = { if (first.compareAndSet(false, true)) main.post { state.drawn = true } }
        onDispose { renderer.onError = null; renderer.onDrawn = null; main.removeCallbacksAndMessages(null) }
    }
    // the activity in the background: the play-through stops and the GL thread pauses (its context is kept where the device can)
    DisposableEffect(lifecycle, view) {
        val v = view
        val obs = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_PAUSE -> { state.pause(); v?.onPause() }
                Lifecycle.Event.ON_RESUME -> { v?.onResume(); v?.requestRender() }
                else -> {}
            }
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    // meshes to the renderer
    LaunchedEffect(scene) { renderer.scene = scene; view?.requestRender() }
    LaunchedEffect(state.train, palette, state.selectedCoach, state.trainSector) {
        renderer.train = state.train?.let { StationTrain.mesh(model, it, palette, state.selectedCoach, state.trainSector) }; view?.requestRender()
    }
    LaunchedEffect(palette) { renderer.walker = StationGeometry.walkerMesh(palette); renderer.here = StationGeometry.hereMesh(palette); view?.requestRender() }
    LaunchedEffect(state.route, state.step, palette, state.pov) {
        val r = state.route
        renderer.route = r?.let {
            val done = state.step?.let { s -> r.distanceOfStep(s) } ?: 0.0
            StationGeometry.routeMesh(model, r, palette, state.step, done, floorLine = state.pov)
        }
        view?.requestRender()
    }
    // first person: the camera is the eye
    LaunchedEffect(state.pov, size) {
        if (!state.pov) return@LaunchedEffect
        snapshotFlow { Triple(state.povEye(), state.povLook, size) }.collect { (eye, look, sz) ->
            if (eye != null) state.camera = StationFirstPerson.camera(eye, look, StationFirstPerson.fovFor(sz.width.toDouble() / max(1, sz.height)))
        }
    }
    // every change of what is shown → one frame
    LaunchedEffect(renderer) {
        snapshotFlow {
            val (lo, hi) = state.focus
            val pov = state.pov
            StationFrame(
                state.camera, state.stretch, lo, hi, state.buildings && !pov, state.walkerPosition(), palette.background,
                fogNear = if (pov) StationFirstPerson.FOG_NEAR.toFloat() else 0f, fogFar = if (pov) StationFirstPerson.FOG_FAR.toFloat() else 0f,
                xray = if (pov) null else xrayPoint(state, model), xrayRadius = if (pov) 0f else XRAY_R,
                here = state.herePosition(), walkerHeading = state.heading.toFloat(),
            )
        }.collect { renderer.frame = it; view?.requestRender() }
    }
    // framing: the step at hand, else the whole way, else the whole station (not in first person: you are on the way)
    LaunchedEffect(state.frameTick, size, state.stretched, state.pov) {
        if (state.playing || state.pov) return@LaunchedEffect
        val target = framingFor(state, scene, model, size)
        if (reduceMotion) { state.camera = target; return@LaunchedEffect }
        val startCam = state.camera.let { if (it.firstPerson) it.copy(firstPerson = false, distance = 40.0, pitch = 0.9).clamped() else it }
        val t0 = withFrameNanos { it }
        while (true) {
            val t = withFrameNanos { it }
            val f = min(1.0, (t - t0) / 450e6)
            val e = 1 - (1 - f) * (1 - f) * (1 - f)
            state.camera = lerp(startCam, target, e)
            if (f >= 1.0) break
        }
    }
    // the play-through
    LaunchedEffect(state.playing) {
        if (!state.playing) return@LaunchedEffect
        if (reduceMotion) {
            // step by step, every 3.5 s
            while (state.playing) {
                val r = state.route ?: break
                val n = (state.step ?: -1) + 1
                if (n >= r.steps.size) { state.pause(); break }
                if (state.pov) state.povJump(n)
                else {
                    state.step = n
                    state.playTime = state.clock?.timeOfStep(n) ?: 0.0
                    state.camera = framingFor(state, scene, model, size)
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
            if (!state.pov) state.walkerPosition()?.let { w ->
                // behind and above the walker, as the web view's chase (80 m away, 56° up)
                val c = state.camera
                val h = state.heading
                val k = 1 - exp(-min(0.1, dt) * 2.5)
                val want = StationCamera(w[0], w[2] * state.stretch, -w[1], CHASE_D, atan2(-kotlin.math.cos(h), kotlin.math.sin(h)), CHASE_E, c.fovDeg)
                state.camera = lerp(c, want, k)
            }
            if (!going) break
        }
        if (!state.pov) state.frameTick++
    }

    val pov = state.pov
    val description = buildString {
        append(tr("3D view of")).append(' ').append(model.name).append(". ")
        state.currentStep?.let { append(trStep(it.text)).append(". ") }
        append(if (pov) tr("Drag to look round.") else tr("Drag to turn, pinch to zoom") + ". " + tr("Tap a platform to start or end the walk there.") + " " + tr("Tap where you are to place yourself."))
    }
    Box(Modifier.fillMaxSize().onSizeChanged { size = it }) {
        AndroidView(
            factory = { ctx ->
                GLSurfaceView(ctx).apply {
                    setEGLContextClientVersion(2)
                    setEGLConfigChooser(StationConfigChooser())
                    preserveEGLContextOnPause = true
                    setRenderer(renderer)
                    renderMode = GLSurfaceView.RENDERMODE_WHEN_DIRTY
                    view = this
                }
            },
            onRelease = { it.onPause() },
            modifier = Modifier.fillMaxSize(),
        )
        LabelOverlay(state, scene, palette, size)
        // gestures: one finger turns (in first person: looks round), two fingers move, pinch zooms and twist turns
        Box(
            Modifier.fillMaxSize()
                .semantics { contentDescription = description }
                .pointerInput(Unit) {
                    detectTapGestures(
                        onTap = { o -> if (!state.playing) state.tap(o.x, o.y, size.width.toFloat(), size.height.toFloat()) },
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
                                    state.povLook = StationFirstPerson.Look.of(l.yaw - pan.x * 0.004, (l.pitch + pan.y * 0.004).coerceIn(-StationCamera.POV_PITCH, StationCamera.POV_PITCH))
                                    state.lookedRound = true
                                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                                }
                                continue
                            }
                            var c = state.camera
                            if (pressed == 1 && moved) {
                                c = c.copy(yaw = c.yaw - pan.x * 0.006, pitch = c.pitch + pan.y * 0.005)
                            } else if (pressed >= 2) {
                                val zoom = event.calculateZoom()
                                val rot = event.calculateRotation()
                                val mpp = 2 * c.distance * tan(Math.toRadians(c.fovDeg) / 2) / max(1, size.height)
                                c = c.panned(-pan.x * mpp, pan.y * mpp)
                                    .copy(distance = c.distance / max(0.2f, zoom), yaw = c.yaw - rot * PI / 180)
                            }
                            if (c != state.camera) {
                                state.camera = c.clamped()
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } while (event.changes.any { it.pressed })
                    }
                },
        )
        if (!state.drawn) CircularProgressIndicator(Modifier.align(Alignment.Center).size(28.dp), strokeWidth = 2.dp)
        // camera buttons; in first person: a stride on along the way, or back
        Column(Modifier.align(Alignment.CenterEnd).padding(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (pov) {
                val m = StationFirstPerson.STRIDE.toInt()
                FilledTonalIconButton(onClick = { state.stride(StationFirstPerson.STRIDE) }) {
                    Icon(Icons.Filled.KeyboardArrowUp, contentDescription = trf("Walk on {1} m", m))
                }
                FilledTonalIconButton(onClick = { state.stride(-StationFirstPerson.STRIDE) }) {
                    Icon(Icons.Filled.KeyboardArrowDown, contentDescription = trf("Walk back {1} m", m))
                }
            } else {
                FilledTonalIconButton(onClick = { state.camera = state.camera.copy(distance = state.camera.distance / 1.4).clamped() }) {
                    Icon(Icons.Filled.Add, contentDescription = tr("Zoom in"))
                }
                FilledTonalIconButton(onClick = { state.camera = state.camera.copy(distance = state.camera.distance * 1.4).clamped() }) {
                    Icon(Icons.Filled.Remove, contentDescription = tr("Zoom out"))
                }
                FilledTonalIconButton(onClick = { state.showWholeStation() }) {
                    Icon(Icons.Filled.CenterFocusStrong, contentDescription = tr("Show the whole station"))
                }
                if (state.train?.cars?.isNotEmpty() == true) FilledTonalIconButton(onClick = { state.showTrain() }) {
                    Icon(Icons.Filled.Train, contentDescription = tr("Show the train"))
                }
            }
        }
        Column(Modifier.align(Alignment.TopStart).padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            state.cue()?.let { CueSign(it) }
            // at the end of the walk to your train's platform: which coach to board, where the model places it
            val t = state.train
            val r = state.route
            val atTrain = t != null && (state.to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
            val cue = if (t != null && atTrain) StationTrain.boardingCue(t, state.trainSector) else null
            // a coach chosen: its card says where to board instead
            if (t != null && cue != null && state.selectedCoach == null && ((r != null && state.step == r.steps.size - 1) || r == null)) BoardingCueSign(t, cue)
            if (pov) {
                Note(tr("First person: heights from the model; walls and rooms are schematic."))
            } else if (state.focusLevel != null || state.trainFloor != null || (state.currentStep != null && state.focus.second < 9999f)) {
                Note(tr("The floors above are lifted away."))
            }
        }
        if (state.tapped != null || state.tappedAt != null)
            TappedPlatform(state, state.tapped.orEmpty(), uic, Modifier.align(Alignment.BottomCenter), onPlacedHere)
        else if (!pov) state.selectedCoach?.let { i ->
            val t = state.train
            val car = t?.cars?.firstOrNull { it.index == i && it.coach != null }
            if (t != null && car != null) SelectedCoachCard(state, t, car, uic, Modifier.align(Alignment.BottomCenter))
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(text, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.background(MaterialTheme.colorScheme.surface.copy(alpha = 0.8f), MaterialTheme.shapes.small).padding(horizontal = 6.dp, vertical = 2.dp))
}

/** The sign for what comes next ("In 25 m · Turn left", "Lift ↓ −4"). */
@Composable
private fun CueSign(c: StationCue) {
    val text = cueText(c)
    val scheme = MaterialTheme.colorScheme
    Row(
        Modifier.background(scheme.inverseSurface, MaterialTheme.shapes.medium).padding(horizontal = 10.dp, vertical = 6.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(stepIcon(c.kind), contentDescription = null, tint = scheme.inverseOnSurface, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(6.dp))
        Text(text, color = scheme.inverseOnSurface, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
internal fun cueText(c: StationCue): String {
    val what = when (c.kind) {
        StationRouter.StepKind.WALK -> when (c.turn) {
            StationRouter.Turn.LEFT -> "← " + tr("Turn left")
            StationRouter.Turn.RIGHT -> "→ " + tr("Turn right")
            StationRouter.Turn.BEAR_LEFT -> "↖ " + tr("Bear left")
            StationRouter.Turn.BEAR_RIGHT -> "↗ " + tr("Bear right")
            StationRouter.Turn.AROUND -> "↩ " + tr("Turn around")
            else -> tr("Straight on")
        }
        StationRouter.StepKind.ARRIVE -> tr("Arrive")
        else -> {
            val name = when (c.kind) {
                StationRouter.StepKind.ELEVATOR -> tr("Lift")
                StationRouter.StepKind.ESCALATOR -> tr("Escalator")
                StationRouter.StepKind.STAIRS -> tr("Stairs")
                else -> tr("Ramp")
            }
            val arrow = when (c.dir) { "up" -> " ↑"; "down" -> " ↓"; else -> "" }
            "$name$arrow ${RouterWords.levelShort(c.toLevel)}"
        }
    }
    return if (c.metres >= 1) trf("In {1} m", c.metres) + " · " + what else what
}

/** A platform tapped in the view: start or end the walk there. */
@Composable
private fun TappedPlatform(state: StationViewState, refs: List<String>, uic: String?, modifier: Modifier, onPlacedHere: (StationPick.Hit) -> Unit) {
    Card(modifier.fillMaxWidth().padding(10.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)) {
        Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp)) {
            refs.forEach { ref ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(trf("Platform {1}", ref), style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f).semantics { heading() })
                    TextButton(onClick = { state.clearTap(); state.setEnds(StationPoint.Platform(ref, uic), state.to) }) { Text(tr("Start here")) }
                    TextButton(onClick = { state.clearTap(); state.setEnds(state.from, StationPoint.Platform(ref, uic)) }) { Text(tr("Go here")) }
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
                val at = state.tappedAt
                if (at != null) {
                    val levelName = state.loaded?.model?.levelInfo(at.level)?.name?.takeIf { it.isNotEmpty() }?.let { trLevelName(it) } ?: trf("Level {1}", RouterWords.levelShort(at.level))
                    Text(levelName, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                    TextButton(onClick = {
                        val p = state.placeHereAtTap()
                        if (p != null) {
                            onPlacedHere(at)
                            // the walk starts where you are when it had no start, or started from your position
                            if (state.from == null || state.from is StationPoint.Coordinate) state.setEnds(p, state.to)
                        }
                    }) {
                        Icon(Icons.Filled.MyLocation, contentDescription = null, Modifier.size(18.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(tr("I am here"))
                    }
                }
                IconButton(onClick = { state.clearTap() }) { Icon(Icons.Filled.Close, contentDescription = tr("Close")) }
            }
        }
    }
}

/**
 * At your train's platform: the coaches to board and the sector, as the formation gives them. Where they stop within the
 * sector is not known, so the sign says to wait by the sector sign rather than at a door.
 */
@Composable
private fun BoardingCueSign(t: StationTrain.Layout, cue: StationTrain.BoardingCue) {
    val scheme = MaterialTheme.colorScheme
    val nums = cue.numbers.joinToString(", ")
    val secs = StationTrain.sectorRange(t, cue.sectors)
    val head = listOfNotNull(
        if (nums.isNotEmpty()) (if (cue.numbers.size == 1) trf("Your coach: {1}", nums) else trf("Your coaches: {1}", nums)) else null,
        if (secs.isNotEmpty()) trf("Sector {1}", secs) else null,
    ).joinToString(" · ")
    Column(
        Modifier.background(scheme.primaryContainer, MaterialTheme.shapes.medium).padding(horizontal = 10.dp, vertical = 6.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Train, contentDescription = null, tint = scheme.onPrimaryContainer, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(head, color = scheme.onPrimaryContainer, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
        }
        Text(
            if (cue.inSector) trf("Wait by the sector {1} sign. Exact door locations are unknown.", secs)
            else tr("Wait by your sector sign. Exact door locations are unknown."),
            color = scheme.onPrimaryContainer, style = MaterialTheme.typography.bodySmall,
        )
    }
}

/** A coach of your train chosen in the view or the list: what the formation says of it, and the walk to its sector. */
@Composable
private fun SelectedCoachCard(state: StationViewState, t: StationTrain.Layout, car: StationTrain.Car, uic: String?, modifier: Modifier) {
    val c = car.coach ?: return
    val scheme = MaterialTheme.colorScheme
    val model = state.loaded?.model
    val secs = c.sectors
    val cls = when (c.travelClass) { 1 -> trf("Class {1}", "1"); 2 -> trf("Class {1}", "2"); 12 -> trf("Class {1}", "1/2"); else -> null }
    val facts = listOfNotNull(
        cls, if (secs.isNotEmpty()) trf("Sector {1}", StationTrain.sectorRange(t, secs)) else null,
        if (c.wheelchair) tr("Wheelchair space") else null, if (c.bike) tr("Bikes") else null,
        if (c.closed) tr("Closed") else null, if (c.recommended) tr("Recommended") else null,
    )
    // the coach's own sector the model has (the middle one of a coach over two); the walk keeps your step-free settings
    val target = model?.let { m -> StationTrain.targetSector(m, t.ref, secs) }
    val to = state.to
    val there = to is StationPoint.Platform && StationTrain.samePlatform(to.ref, t.ref) && to.sector != null &&
        StationTrain.sectorKey(to.sector) == target?.let { StationTrain.sectorKey(it) }
    Card(modifier.fillMaxWidth().padding(10.dp), colors = CardDefaults.cardColors(containerColor = scheme.surface)) {
        Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Train, contentDescription = null, tint = Color(0xFFE8A317), modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(6.dp))
                Text(c.number?.let { trf("Coach {1}", it) } ?: tr("Coach"), style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f).semantics { heading() })
                IconButton(onClick = { state.selectedCoach = null }) { Icon(Icons.Filled.Close, contentDescription = tr("Close")) }
            }
            if (facts.isNotEmpty()) Text(facts.joinToString(" · "), style = MaterialTheme.typography.bodyMedium)
            Text(tr("Board in this sector. Exact door locations are unknown."), style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                if (target != null && !there) TextButton(onClick = { state.setEnds(state.from, StationPoint.Platform(t.ref, uic, target)) }) {
                    Icon(Icons.AutoMirrored.Filled.DirectionsWalk, contentDescription = null, Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(trf("Walk to sector {1}", target))
                }
                TextButton(onClick = { state.selectedCoach?.let { state.showCoach(it) } }) { Text(tr("Show in 3D")) }
            }
        }
    }
}

/** The web view's see-through hole: 9 m round the line from the eye to the step at hand (or the walker). */
private const val XRAY_R = 9f
private const val CHASE_D = 80.0
private val CHASE_E = Math.toRadians(56.0)

/** The point the see-through hole looks at (world, stretched): the walker in the play-through, else the top of the step at hand; none for the whole way. */
private fun xrayPoint(state: StationViewState, model: Station3D.Model): FloatArray? {
    val s = state.stretch
    state.walkerPosition()?.takeIf { state.playing }?.let { w -> return floatArrayOf(w[0].toFloat(), (w[2] * s).toFloat(), (-w[1]).toFloat()) }
    val r = state.route ?: return null
    val st = state.currentStep ?: return null
    val a = min(st.from, r.points.size - 1); val b = min(max(st.to, st.from), r.points.size - 1)
    var top = Double.NEGATIVE_INFINITY; var sx = 0.0; var sy = 0.0; var n = 0
    for (k in a..b) { val p = r.points[k]; top = max(top, model.z(p.level)); sx += p.x; sy += p.y; n++ }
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
    return translateStationStep(english, language) ?: tr(english)
}

/** A translated text with its {1}, {2} … filled in (the web app's dictionary form). */
@Composable
internal fun trf(english: String, vararg args: Any): String {
    var out = tr(english)
    args.forEachIndexed { i, a -> out = out.replace("{${i + 1}}", a.toString()) }
    return out
}

/** How an end of the walk is named in the card. */
@Composable
internal fun pointLabel(p: StationPoint?): String = when (p) {
    null -> tr("Choose")
    is StationPoint.Platform -> trf("Platform {1}", p.ref) + (p.sector?.let { " " + trf("· sector {1}", it) } ?: "")
    is StationPoint.Entrance -> trEntranceName(p.name)
    is StationPoint.Coordinate -> tr("Where you are")
}

private fun lerp(a: StationCamera, b: StationCamera, t: Double): StationCamera {
    var dy = b.yaw - a.yaw
    while (dy > PI) dy -= 2 * PI
    while (dy < -PI) dy += 2 * PI
    fun l(x: Double, y: Double) = x + (y - x) * t
    return StationCamera(l(a.targetX, b.targetX), l(a.targetY, b.targetY), l(a.targetZ, b.targetZ),
        l(a.distance, b.distance), a.yaw + dy * t, l(a.pitch, b.pitch), b.fovDeg)
}

/** The camera that frames the step at hand, else the whole way, else the whole station. */
private fun framingFor(state: StationViewState, scene: StationScene, model: Station3D.Model, size: IntSize): StationCamera {
    val s = state.stretch.toDouble()
    val aspect = size.width.toDouble() / max(1, size.height)
    val c = state.camera
    if (state.frameWhole) {
        val b = scene.box
        return StationCamera.fitting(doubleArrayOf(b[0], b[1] * s, b[2], b[3], b[4] * s, b[5]), aspect, c.yaw, c.pitch.coerceIn(0.55, 1.2), margin = FRAME_MARGIN)
    }
    trainFraming(state, model, aspect)?.let { return it }
    val r = state.route
    val pts: List<XYL>? = r?.let { route ->
        val st = state.currentStep
        if (st != null) route.points.subList(min(st.from, route.points.size - 1), min(max(st.to, st.from) + 1, route.points.size)) else route.points
    }
    val box = if (!pts.isNullOrEmpty()) {
        var x0 = Double.POSITIVE_INFINITY; var y0 = Double.POSITIVE_INFINITY; var z0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY; var y1 = Double.NEGATIVE_INFINITY; var z1 = Double.NEGATIVE_INFINITY
        for (p in pts) {
            val h = model.z(p.level) * s
            x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, h); y1 = max(y1, h + 3); z0 = min(z0, -p.y); z1 = max(z1, -p.y)
        }
        doubleArrayOf(x0 - 8, y0, z0 - 8, x1 + 8, y1, z1 + 8)
    } else {
        val b = scene.box
        doubleArrayOf(b[0], b[1] * s, b[2], b[3], b[4] * s, b[5])
    }
    return StationCamera.fitting(box, aspect, c.yaw, c.pitch.coerceIn(0.55, 1.2), margin = FRAME_MARGIN)
}

/** A share of the half view kept free round what is framed (the camera buttons, the cue sign). */
private const val FRAME_MARGIN = 0.14

/**
 * The view of your train, when it is what is at hand: asked for (Show the train, a coach chosen), opened for boarding
 * without a walk yet, or the walk's last step at the train's platform. Looks from the platform at the coaches of the
 * sector walked to (or the one chosen), slanted towards them, close enough for the sector and coach labels.
 */
internal fun trainFraming(state: StationViewState, model: Station3D.Model, aspect: Double): StationCamera? {
    val t = state.train?.takeIf { it.cars.isNotEmpty() } ?: return null
    val r = state.route
    val atTrain = (state.to as? StationPoint.Platform)?.let { StationTrain.samePlatform(it.ref, t.ref) } == true
    val lastStep = r != null && state.step == r.steps.size - 1 && atTrain && state.trainSector != null
    val opening = r == null && atTrain
    if (!state.frameOnTrain && !lastStep && !opening) return null
    val f = StationTrain.focus(t, state.trainSector, state.selectedCoach.takeIf { state.frameOnTrain }) ?: return null
    val s = state.stretch.toDouble()
    val h = model.z(t.level) * s
    var x0 = Double.POSITIVE_INFINITY; var z0 = Double.POSITIVE_INFINITY; var x1 = Double.NEGATIVE_INFINITY; var z1 = Double.NEGATIVE_INFINITY
    for (p in f.points) { x0 = min(x0, p.x); x1 = max(x1, p.x); z0 = min(z0, -p.y); z1 = max(z1, -p.y) }
    // up to the coach labels over the roofs
    val box = doubleArrayOf(x0, h, z0, x1, h + 5.0 * s, z1)
    // a coach chosen: its card covers the bottom of the view
    val bottom = if (state.selectedCoach != null && state.frameOnTrain) 0.3 else 0.0
    return StationCamera.fitting(box, aspect, atan2(-f.look.x, f.look.y), 0.62, margin = FRAME_MARGIN, bottomShare = bottom)
}

/** Whether a name's box (left, top, right, bottom) lies wholly inside a view w × h. */
internal fun labelFits(left: Float, top: Float, right: Float, bottom: Float, w: Float, h: Float): Boolean =
    left >= 0f && top >= 0f && right <= w && bottom <= h

/** Names over the view: platforms always, ways out and places nearer, shops close up; never two on top of each other. */
@Composable
private fun LabelOverlay(state: StationViewState, scene: StationScene, palette: StationPalette, size: IntSize) {
    val measurer = rememberTextMeasurer(cacheSize = 256)
    val scheme = MaterialTheme.colorScheme
    val density = LocalDensity.current
    val styles = remember(scheme) {
        mapOf(
            "platform" to TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Bold, color = scheme.onPrimaryContainer),
            "entrance" to TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium, color = scheme.onTertiaryContainer),
            "place" to TextStyle(fontSize = 12.sp, color = scheme.onSurface),
            "room" to TextStyle(fontSize = 11.sp, color = scheme.onSurfaceVariant),
            "sector" to TextStyle(fontSize = 15.sp, fontWeight = FontWeight.Bold, color = scheme.onSecondaryContainer),
            "coach" to TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Medium, color = scheme.inverseOnSurface),
            "coach-pick" to TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Bold, color = scheme.onPrimary),
            "coach-selected" to TextStyle(fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Color.Black),
        )
    }
    val backs = remember(scheme) {
        mapOf("platform" to scheme.primaryContainer, "entrance" to scheme.tertiaryContainer, "place" to scheme.surface.copy(alpha = 0.85f), "room" to scheme.surface.copy(alpha = 0.75f),
            "sector" to scheme.secondaryContainer, "coach" to scheme.inverseSurface, "coach-pick" to scheme.primary,
            "coach-selected" to Color(0xFFE8A317))
    }
    val model = state.loaded?.model
    val train = state.train
    val selected = state.selectedCoach
    val ordered = remember(scene, train, model, selected) {
        // with your train: its coaches and sectors before the platform names (which then give way where they would cover them)
        val prio = if (train != null && train.cars.isNotEmpty())
            mapOf("coach-selected" to 0, "coach-pick" to 1, "sector" to 2, "platform" to 3, "coach" to 4, "entrance" to 5, "place" to 6, "room" to 7)
        else mapOf("platform" to 0, "coach-pick" to 1, "sector" to 2, "entrance" to 3, "coach" to 4, "place" to 5, "room" to 6)
        val extra = if (train != null && model != null) StationTrain.labels(model, train, selected) else emptyList()
        (scene.labels + extra).sortedBy { prio[it.kind] ?: 8 }
    }
    val layouts = remember(scene, styles) { HashMap<String, TextLayoutResult>() }
    val pad = with(density) { 4.dp.toPx() }
    Canvas(Modifier.fillMaxSize().clipToBounds()) {
        val w = size.width.toFloat(); val h = size.height.toFloat()
        val cam = state.camera
        val m = cam.viewProjection(w, h)
        val (lo, hi) = state.focus
        val stretch = state.stretch
        val taken = ArrayList<Rect>()
        var shown = 0
        // first person: only the names of your floor, and within 90 m (rooms 45 m), as the web view
        val eye = if (cam.firstPerson) cam.eye() else null
        val eyeLevel = if (eye != null) state.route?.pointAt(state.povAlong)?.level else null
        for (l in ordered) {
            if (eye != null) {
                if (eyeLevel != null && abs(l.level - eyeLevel) > 0.5) continue
                val d = kotlin.math.sqrt((l.x - eye[0]) * (l.x - eye[0]) + (l.z - eye[2]) * (l.z - eye[2]))
                if (d > if (l.kind == "room") 45.0 else 90.0) continue
            } else {
                if (l.level > hi + 0.01) continue
                if (l.level < lo - 0.01 && l.kind != "platform") continue
                val far = when (l.kind) { "platform" -> 1e9; "entrance" -> 900.0; "place", "sector", "coach-pick", "coach-selected" -> 500.0; "coach" -> 260.0; else -> 160.0 }
                if (cam.distance > far) continue
            }
            val p = StationCamera.project(m, l.x.toFloat(), (l.y * stretch).toFloat(), l.z.toFloat(), w, h) ?: continue
            if (p[2] > 1f || p[0] < -50 || p[0] > w + 50 || p[1] < -20 || p[1] > h + 20) continue
            val key = l.kind + "|" + l.text
            val tl = layouts.getOrPut(key) { measurer.measure(if (l.kind == "platform") l.text else l.text.take(28), styles[l.kind] ?: styles.getValue("place")) }
            val rw = tl.size.width + 2 * pad; val rh = tl.size.height + pad
            val rect = Rect(p[0] - rw / 2, p[1] - rh, p[0] + rw / 2, p[1])
            // only whole names, inside the view (never over the header or the card)
            if (!labelFits(rect.left, rect.top, rect.right, rect.bottom, w, h)) continue
            if (taken.any { it.overlaps(rect) }) continue
            taken.add(rect)
            val faint = l.level < lo - 0.01
            drawRoundRect(backs[l.kind] ?: Color.White, rect.topLeft, Size(rw, rh), CornerRadius(rh / 2), alpha = if (faint) 0.45f else 1f)
            drawText(tl, topLeft = Offset(rect.left + pad, rect.top + pad / 2), alpha = if (faint) 0.5f else 1f)
            if (++shown > 60) break
        }
    }
}

/** The card under the view: the walk's ends, the settings, the floors and the steps. */
@Composable
private fun StationPanel(
    state: StationViewState, onStepFreeChange: ((Boolean) -> Unit)?, boarding: BoardingCoaches? = null, uic: String? = null,
    indoorStatus: @Composable () -> Unit = {},
) {
    val scheme = MaterialTheme.colorScheme
    val model = state.loaded?.model
    Surface(tonalElevation = 2.dp, modifier = Modifier.fillMaxWidth()) {
        // the system's navigation bar (edge to edge) stays clear of the panel's buttons
        Column(Modifier.navigationBarsPadding().padding(horizontal = 12.dp, vertical = 8.dp)) {
            // ends
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    EndPicker(tr("From"), state.from, state) { state.setEnds(it, state.to) }
                    EndPicker(tr("To"), state.to, state) { state.setEnds(state.from, it) }
                }
                IconButton(onClick = { state.swap() }, enabled = state.from != null || state.to != null) {
                    Icon(Icons.Filled.SwapVert, contentDescription = tr("Other way"))
                }
            }
            // settings and floors
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FilterChip(
                    selected = state.prefs.stepFree,
                    onClick = {
                        val v = !state.prefs.stepFree
                        state.updatePrefs(state.prefs.copy(stepFree = v))
                        onStepFreeChange?.invoke(v)
                    },
                    label = { Text(tr("Step-free")) },
                    leadingIcon = { Icon(Icons.AutoMirrored.Filled.Accessible, contentDescription = null, Modifier.size(18.dp)) },
                )
                FilterChip(selected = state.focusLevel == null && state.trainFloor == null, onClick = { state.chooseFloor(null) }, label = { Text(tr("All floors")) })
                model?.levels?.asReversed()?.forEach { lv ->
                    FilterChip(
                        selected = state.focusLevel == lv.id,
                        onClick = { state.chooseFloor(if (state.focusLevel == lv.id) null else lv.id) },
                        label = { Text(if (lv.name.isEmpty()) trf("Level {1}", RouterWords.levelShort(lv.id)) else trLevelName(lv.name), maxLines = 1) },
                    )
                }
                if (!state.pov) FilterChip(selected = state.stretched, onClick = { state.stretched = !state.stretched }, label = { Text(tr("Taller floors")) },
                    leadingIcon = { Icon(Icons.Filled.Height, contentDescription = null, Modifier.size(18.dp)) })
                if (!state.pov && state.loaded?.solid?.shell?.any { it.kind == "building" && it.ring.size >= 3 } == true)
                    FilterChip(selected = state.buildings, onClick = { state.buildings = !state.buildings }, label = { Text(tr("Buildings")) },
                    leadingIcon = { Icon(Icons.Filled.Apartment, contentDescription = null, Modifier.size(18.dp)) })
            }
            indoorStatus()
            if (boarding != null && !state.pov && state.step == null) BoardingCard(state, boarding, uic)
            val r = state.route
            when {
                state.routing -> Row(Modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.width(8.dp))
                    Text(tr("Finding your way…"))
                }
                state.routeError != null -> Text(tr(state.routeError ?: ""), color = scheme.error, modifier = Modifier.padding(vertical = 8.dp).semantics { liveRegion = LiveRegionMode.Polite })
                r == null -> Text(if (state.from == null && state.to == null) tr("Find your way: choose where you start and where you go, or tap a platform.") else tr("Choose the other end of your walk."),
                    style = MaterialTheme.typography.bodyMedium, color = scheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 8.dp))
                else -> RouteCard(state, r)
            }
        }
    }
}

@Composable
private fun EndPicker(label: String, value: StationPoint?, state: StationViewState, onPick: (StationPoint?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        val shown = pointLabel(value)
        val change = tr("Change")
        // one announcement ("From: Platform 7"), the button's action named Change
        TextButton(onClick = { open = true }, modifier = Modifier.clearAndSetSemantics {
            contentDescription = "$label: $shown"; role = Role.Button
            onClick(label = change) { open = true; true }
        }) {
            Text("$label  ", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(shown, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(Icons.Filled.ExpandMore, contentDescription = null)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            state.choices.forEach { (_, p) ->
                DropdownMenuItem(text = { Text(pointLabel(p)) }, onClick = { open = false; onPick(p) })
            }
            if (value != null) DropdownMenuItem(text = { Text(tr("Clear")) }, onClick = { open = false; onPick(null) })
        }
    }
}

@Composable
private fun RouteCard(state: StationViewState, r: StationRouter.Route) {
    val scheme = MaterialTheme.colorScheme
    r.notice?.let {
        Card(colors = CardDefaults.cardColors(containerColor = scheme.errorContainer), modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
            Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Warning, contentDescription = null, tint = scheme.onErrorContainer)
                Spacer(Modifier.width(8.dp))
                Text(trStep(it), color = scheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
    state.loaded?.model?.activeNotices(StationRouter.today())?.take(1)?.forEach {
        Text(it.text, style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 2.dp))
    }
    // the fastest sector to start from
    val st = state.sectorTimes
    val from = state.from
    val sectorWord = tr("Sector")
    val fastest = tr("the fastest")
    if (st != null && from is StationPoint.Platform && state.step == null && !state.pov) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text(tr("Start from"), style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
            st.sectors.forEach { s ->
                val pick = { state.setEnds(from.copy(sector = s.name), state.to) }
                AssistChip(
                    onClick = pick,
                    label = { Text("${s.name} · ${fmtDuration(s.seconds)}" + if (s.name == st.best) " ★" else "") },
                    modifier = Modifier.clearAndSetSemantics {
                        contentDescription = "$sectorWord ${s.name}, ${fmtDuration(s.seconds)}" + if (s.name == st.best) ", $fastest" else ""
                        role = Role.Button
                        if (from.sector != null && StationTrain.sectorKey(from.sector) == StationTrain.sectorKey(s.name)) selected = true
                        onClick { pick(); true }
                    },
                )
            }
        }
    }
    if (state.step == null) r.fromAssumed?.let {
        Text(tr("Starts") + " " + trStep(it.text), style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
    }
    // the step at hand
    val cur = state.currentStep
    Row(Modifier.fillMaxWidth().padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(stepIcon(cur?.kind), contentDescription = null, tint = if (cur?.warn == true) scheme.error else scheme.primary, modifier = Modifier.size(28.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
            if (cur != null) {
                Text(trStep(cur.text), style = MaterialTheme.typography.titleMedium)
                val meta = listOfNotNull(if (cur.len > 0) "${cur.len} m" else null, if (cur.seconds > 0) fmtDuration(cur.seconds) else null,
                    trf("Step {1} of {2}", (state.step ?: 0) + 1, r.steps.size)).joinToString(" · ")
                Text(meta, style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
            } else {
                Text(trf("The whole way · {1} steps", r.steps.size), style = MaterialTheme.typography.titleMedium)
                Text("${fmtDuration(r.seconds)} · ${RouterWords.fmtDist(r.length.toDouble())}", style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
            }
        }
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
        IconButton(onClick = { state.previous() }, enabled = (state.step ?: 0) > 0) {
            Icon(Icons.AutoMirrored.Filled.NavigateBefore, contentDescription = tr("Previous step"))
        }
        FilledTonalIconButton(onClick = { state.togglePlay() }) {
            if (state.playing) Icon(Icons.Filled.Pause, contentDescription = tr("Pause the play-through"))
            else Icon(Icons.Filled.PlayArrow, contentDescription = tr("Play the way through"))
        }
        IconButton(onClick = { state.next() }, enabled = (state.step ?: -1) < r.steps.size - 1) {
            Icon(Icons.AutoMirrored.Filled.NavigateNext, contentDescription = tr("Next step"))
        }
        if (state.firstPersonOffered && !r.same) {
            IconButton(onClick = { state.setFirstPerson(!state.pov) }) {
                if (state.pov) Icon(Icons.Filled.VisibilityOff, contentDescription = tr("Leave first person"))
                else Icon(Icons.Filled.Visibility, contentDescription = tr("Walk it in first person"))
            }
        }
        if (!state.pov) TextButton(onClick = { state.wholeWay() }, enabled = state.step != null) { Text(tr("Whole way")) }
        TextButton(onClick = { state.showAllSteps = !state.showAllSteps }) {
            Text(if (state.showAllSteps) tr("Hide all steps") else tr("All steps"))
            Icon(if (state.showAllSteps) Icons.Filled.ExpandMore else Icons.Filled.ExpandLess, contentDescription = null)
        }
    }
    if (state.showAllSteps) {
        HorizontalDivider()
        LazyColumn(Modifier.fillMaxWidth().heightIn(max = 260.dp)) {
            itemsIndexed(r.steps) { i, s ->
                val selected = state.step == i
                val stepWord = trf("Step {1}", i + 1)
                val stepText = trStep(s.text)
                Row(
                    Modifier.fillMaxWidth()
                        .background(if (selected) scheme.secondaryContainer else Color.Transparent, MaterialTheme.shapes.small)
                        .pointerInput(i) { detectTapGestures { state.goToStep(i) } }
                        .semantics(mergeDescendants = true) { contentDescription = "$stepWord: $stepText" + if (s.len > 0) ", ${s.len} m" else "" }
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(stepIcon(s.kind), contentDescription = null, tint = if (s.warn) scheme.error else scheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(10.dp))
                    Text(stepText, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    if (s.len > 0) Text("${s.len} m", style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
                }
            }
        }
    }
}

private fun stepIcon(k: StationRouter.StepKind?): ImageVector = when (k) {
    StationRouter.StepKind.STAIRS -> Icons.Filled.Stairs
    StationRouter.StepKind.ESCALATOR -> Icons.Filled.Escalator
    StationRouter.StepKind.ELEVATOR -> Icons.Filled.Elevator
    StationRouter.StepKind.RAMP -> Icons.AutoMirrored.Filled.TrendingUp
    StationRouter.StepKind.ARRIVE -> Icons.Filled.Flag
    else -> Icons.AutoMirrored.Filled.DirectionsWalk
}

/** "45 s", "3 min". */
internal fun fmtDuration(s: Int): String = if (s < 60) "$s s" else "${(s + 30) / 60} min"

/** The model's platform ref for the boarding platform ("7", "7A-D", "Gleis 7"), or null when the model has no such platform. */
internal fun boardingRef(model: Station3D.Model, b: BoardingCoaches): String? =
    model.platformRefs.firstOrNull { StationTrain.samePlatform(it, b.platformLabel) }

internal fun app.omniroute.santiago.board.BoardingCoach.toTrainCoach() =
    StationTrain.Coach(number, travelClass, sectors, recommended, wheelchair, bike, closed)

/**
 * Your train at its platform: the coaches front to back with their sectors, the ones to board marked, and what is known
 * of where it stops (the model's sectors, the coach order only, or nothing on the platform).
 */
@Composable
private fun BoardingCard(state: StationViewState, b: BoardingCoaches, uic: String?) {
    val scheme = MaterialTheme.colorScheme
    val model = state.loaded?.model ?: return
    val ref = boardingRef(model, b)
    val train = state.train
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.Train, contentDescription = null, tint = scheme.primary, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(6.dp))
            val picks = b.pickSectors
            val order = ref?.let { StationTrain.sectorNames(model, it) }.orEmpty()
            Text(
                if (picks.isNotEmpty()) trf("Board in sector {1}", StationTrain.sectorList(order, picks)) + " · " + trf("Platform {1}", ref ?: b.platformLabel)
                else trf("Your train · platform {1}", ref ?: b.platformLabel),
                style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f).semantics { heading() },
            )
            if (train != null && train.cars.isNotEmpty()) TextButton(onClick = { state.showTrain() }) { Text(tr("Show the train")) }
        }
        if (b.coaches.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                val order = ref?.let { StationTrain.sectorNames(model, it) }.orEmpty()
                b.coaches.forEachIndexed { i, c ->
                    val placed = train?.cars?.any { it.index == i } == true
                    CoachChip(c, order, selected = state.selectedCoach == i, onClick = if (placed) ({ state.showCoach(i) }) else null)
                }
            }
        }
        // a sector you chose among the ones to board in is kept: no offer to walk elsewhere
        val target = ref?.let { StationTrain.walkOffer(model, it, b.pickSectors, state.to) }
        if (ref != null && target != null && state.selectedCoach == null) {
            TextButton(onClick = { state.setEnds(state.from, StationPoint.Platform(ref, uic, target)) }) {
                Icon(Icons.AutoMirrored.Filled.DirectionsWalk, contentDescription = null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text(trf("Walk to sector {1}", target))
            }
        }
        val note = when {
            ref == null -> tr("This platform is not in the station's model: the train is not drawn.")
            b.unplaced -> tr("The coach order is known, not where the train stops on the platform.")
            train == null -> tr("The station's model has no sectors for this platform: the train is not drawn.")
            train.cars.isEmpty() -> tr("Where the train stops on the platform is not known.")
            train.offTrack -> tr("Drawn along the sectors: the track is not in the model here.")
            else -> tr("Placed by the sectors; coach lengths are typical.") + " " + tr("Tap a coach to see it in 3D.")
        }
        Text(note, style = MaterialTheme.typography.bodySmall, color = scheme.onSurfaceVariant)
    }
}

@Composable
private fun CoachChip(c: app.omniroute.santiago.board.BoardingCoach, order: List<String> = emptyList(), selected: Boolean = false, onClick: (() -> Unit)? = null) {
    val scheme = MaterialTheme.colorScheme
    val back = when { c.closed -> scheme.surfaceVariant; c.recommended -> scheme.primary; else -> scheme.secondaryContainer }
    val showWord = tr("Show in 3D")
    val fore = when { c.closed -> scheme.onSurfaceVariant; c.recommended -> scheme.onPrimary; else -> scheme.onSecondaryContainer }
    val cls = when (c.travelClass) { 1 -> "1"; 2 -> "2"; 12 -> "1/2"; else -> null }
    val desc = buildList {
        add(c.number?.let { trf("Coach {1}", it) } ?: tr("Coach"))
        cls?.let { add(trf("Class {1}", it)) }
        if (c.sectors.isNotEmpty()) add(trf("Sector {1}", StationTrain.sectorList(order, c.sectors)))
        if (c.wheelchair) add(tr("Wheelchair space"))
        if (c.bike) add(tr("Bikes"))
        if (c.closed) add(tr("Closed"))
        if (c.recommended) add(tr("Recommended"))
    }.joinToString(", ")
    val shape = MaterialTheme.shapes.small
    val tap = onClick
    Column(
        Modifier.then(if (selected) Modifier.border(2.dp, Color(0xFFE8A317), shape) else Modifier)
            .background(back, shape)
            // one announcement per coach (not its number, class and sectors again), with its action
            .clearAndSetSemantics {
                contentDescription = desc
                if (selected) this.selected = true
                if (tap != null) { role = Role.Button; this.onClick(label = showWord) { tap(); true } }
            }
            .then(if (onClick != null) Modifier.clickable(onClickLabel = showWord, role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = 40.dp)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(c.number?.toString() ?: "·", color = fore, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold)
            // the class in its own small frame, so "11" and class 1 never run together as "111"
            if (cls != null) {
                Spacer(Modifier.width(4.dp))
                Text(cls, color = fore, style = MaterialTheme.typography.labelSmall, maxLines = 1,
                    modifier = Modifier.border(1.dp, fore.copy(alpha = 0.75f), MaterialTheme.shapes.extraSmall).padding(horizontal = 3.dp))
            }
            if (c.wheelchair) Icon(Icons.AutoMirrored.Filled.Accessible, contentDescription = null, tint = fore, modifier = Modifier.size(14.dp))
            if (c.bike) Icon(Icons.AutoMirrored.Filled.DirectionsBike, contentDescription = null, tint = fore, modifier = Modifier.size(14.dp))
        }
        Text(StationTrain.sectorList(order, c.sectors).ifEmpty { "–" }, color = fore, style = MaterialTheme.typography.labelSmall, maxLines = 1)
    }
}
