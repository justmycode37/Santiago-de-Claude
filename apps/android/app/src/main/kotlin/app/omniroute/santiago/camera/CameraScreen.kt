package app.omniroute.santiago.camera

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.live.backoffWithJitterMs
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.map.Platforms
import app.omniroute.santiago.map.platformIndex
import app.omniroute.santiago.ui.tr
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Live AR while following a journey, or standalone Scan. A picked photo is always a still: no live vehicle labels, no
 * compass claims and no data sent to identify a trip.
 *
 * [onSignText] reads a station sign and hides the gallery: its text moves the indoor position. [onLiveSignConfirmed]
 * lets a general scan hand over a sign read live, after the user confirms it. Neither ever gets photo or vehicle
 * display text, and the text is not logged, sent or saved.
 */
@Composable
fun CameraScreen(
    client: KanteClient,
    journey: Journey?,
    legIndex: Int,
    position: Coord?,
    heading: Float?,
    onStop: (Place) -> Unit,
    onTrip: (TripRequest) -> Unit,
    onBack: () -> Unit,
    onWeb: () -> Unit,
    modifier: Modifier = Modifier,
    accuracyMeters: Float? = null,
    positionAgeMillis: Long? = null,
    onSignText: ((String) -> Unit)? = null,
    onLiveSignConfirmed: ((String) -> Unit)? = null,
) {
    val context = LocalContext.current
    val resumed = cameraResumed()
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val platforms by produceState<Platforms?>(null, context) { value = platformIndex(context) }
    var requested by rememberSaveable { mutableStateOf(false) }
    fun permitted() =
        ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var allowed by remember { mutableStateOf(permitted()) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed = it }
    var photo by remember { mutableStateOf<Bitmap?>(null) }
    var loadingPhoto by remember { mutableStateOf(false) }
    var fault by remember { mutableStateOf<FrameFault?>(null) }
    val stationSign = onSignText != null
    val photos = galleryAllowed(stationSign)
    val images =
        rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
            if (uri != null && photos)
                scope.launch {
                    loadingPhoto = true
                    try {
                        photo = openPhoto(context, uri)
                        fault = null
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        fault = FrameFault.PHOTO
                    } catch (_: OutOfMemoryError) {
                        fault = FrameFault.MEMORY
                    } finally {
                        loadingPhoto = false
                    }
                }
        }
    val pick: () -> Unit = {
        if (photos) images.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
    }
    LaunchedEffect(resumed) {
        if (!resumed) return@LaunchedEffect
        allowed = permitted()
        if (!requested && !allowed && photo == null) {
            requested = true
            permission.launch(Manifest.permission.CAMERA)
        }
    }

    var more by remember { mutableStateOf(false) }
    var nearby by remember { mutableStateOf(false) }
    var contrast by rememberSaveable { mutableStateOf(false) }
    var reduceMotion by rememberSaveable {
        mutableStateOf(
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f,
        )
    }
    var vehicles by rememberSaveable { mutableStateOf(false) }
    val use = signUse(stationSign, onLiveSignConfirmed != null)
    // In memory only: never saveable, so the text cannot outlive the screen in a saved state bundle.
    var review by remember { mutableStateOf<SignReview?>(null) }
    var guidanceOn by rememberSaveable(journey?.id) { mutableStateOf(true) }
    var diagnostics by rememberSaveable { mutableStateOf(false) }
    val log = remember(diagnostics) { CameraLog() }
    var pending by rememberSaveable { mutableStateOf<String?>(null) }
    val saved = tr("Saved")
    val saveFailed = tr("Could not save the file")
    val noSamples = tr("No camera readings yet")
    val save =
        rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
            val content = pending
            pending = null
            if (uri != null && content != null)
                scope.launch {
                    try {
                        withContext(Dispatchers.IO) {
                            checkNotNull(context.contentResolver.openOutputStream(uri)).use {
                                it.write(content.toByteArray())
                            }
                        }
                        snackbar.showSnackbar(saved)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        snackbar.showSnackbar(saveFailed)
                    }
                }
        }
    var retry by remember { mutableIntStateOf(0) }
    var zoom by remember { mutableIntStateOf(0) }
    val back: () -> Unit = {
        when {
            more -> more = false
            nearby -> nearby = false
            photo != null -> {
                photo = null
                fault = null
            }
            else -> onBack()
        }
    }
    BackHandler(onBack = back)

    var elapsed by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(resumed) {
        while (resumed && isActive) {
            elapsed = SystemClock.elapsedRealtime()
            delay(250)
        }
    }
    val measured =
        remember(position, positionAgeMillis) {
            positionAgeMillis?.takeIf { it >= 0L }?.let { SystemClock.elapsedRealtime() - it }
        }
    val age = measured?.let { (elapsed - it).coerceAtLeast(0) }
    val fix = cameraFix(position, accuracyMeters, age)
    val live = allowed && resumed && photo == null && !loadingPhoto
    val pose = cameraPose(live, fix?.position, heading, elapsed)
    val route = rememberGuidance(journey.takeIf { guidanceOn && !stationSign }, legIndex, fix, measured, resumed)
    val guide = if (photo == null) route else Guidance(CameraPhase.SCAN)
    val ride = guide.boarding
    val signs =
        stationSign ||
            photo != null ||
            guide.phase == CameraPhase.BOARD ||
            (guide.phase == CameraPhase.SCAN && !vehicles)
    val detect =
        live && !stationSign && (guide.phase == CameraPhase.BOARD || (guide.phase == CameraPhase.SCAN && vehicles))

    var output by remember { mutableStateOf<FrameOutput?>(null) }
    val frames =
        remember(context, retry, resumed) {
            CameraFrames(context, ContextCompat.getMainExecutor(context)) { output = it }
        }
    DisposableEffect(frames) { onDispose { frames.close() } }
    // Only use the published station id from a confirmed local match. No free text is searched online.
    val signId =
        output
            ?.sign
            ?.takeIf { live && !stationSign && guide.phase == CameraPhase.SCAN && signs && elapsed - it.at in 0..5_000 }
            ?.result
            ?.takeIf { it.evidence == StopEvidence.SIGN }
            ?.place
            ?.id
    val board = rememberBoard(client, guide, fix, signId, live && (detect || signId != null))
    val fresh = board?.takeIf { it.fresh(elapsed) }
    val run = fresh?.planned
    val edges =
        remember(platforms, ride?.from?.quay) {
            ride?.from?.quay?.let { platforms?.stopEdges(it.place()) }.orEmpty()
        }
    val session =
        remember(frames, photo, allowed, guide.phase, ride, run?.quayId, run?.quayLabel, vehicles, zoom, stationSign) {
            Any()
        }
    var focus by remember(session) { mutableStateOf<Focus?>(null) }
    var controls by remember(frames, photo) { mutableStateOf(CameraControls()) }
    val input =
        FrameInput(
            session,
            fresh,
            ride?.from?.quay?.stationId,
            fix,
            pose,
            focus,
            platforms,
            signs,
            detect,
            photo != null,
            diagnostics,
            stationSign,
        )
    SideEffect {
        frames.input = input.takeIf { resumed && review == null && guide.scanning && (live || photo != null) }
    }
    val still = photo
    LaunchedEffect(session, still, platforms, focus, resumed) {
        if (still != null && resumed) {
            frames.input = input
            frames.photo(still, input)
        }
    }
    val result = output?.takeIf { it.session === session }
    LaunchedEffect(result?.sample) { if (diagnostics) result?.sample?.let(log::add) }
    val sign =
        result?.sign?.takeIf {
            still != null || elapsed - it.at < 8_000 && pose?.movedFrom(it.pose) != true
        }
    val highConfidence =
        sign?.result?.takeIf { it.evidence == StopEvidence.SIGN || it.evidence == StopEvidence.CONFLICT }
    val marked = highConfidence?.takeIf {
        (still != null || elapsed - sign.at < 3_500) &&
            (ride == null || it.place.id == ride.from.quay.stationId || it.evidence == StopEvidence.CONFLICT)
    }
    val arrowTarget = guide.aimAt(run, edges)
    val atStop = !guide.cannotBoard && guide.atBoardingStop(fix, arrowTarget ?: guide.target)
    val labels =
        result
            ?.takeIf {
                detect && elapsed - it.at < 1_200 && pose?.movedFrom(it.pose) != true && it.board === fresh
            }
            ?.vehicles
            .orEmpty()
            .mapNotNull {
                when {
                    atStop -> it
                    it.verdict == Verdict.CLOSED -> null
                    else -> it.copy(verdict = Verdict.DISPLAY)
                }
            }
    val reading = liveSignReading(sign, use, live, still != null, detect || labels.isNotEmpty(), elapsed)
    LaunchedEffect(live) { if (!live) review = null }
    val problem = fault ?: result?.fault ?: FrameFault.CAMERA.takeIf { live && controls.failed }
    val identifyFailed = tr("No live data for this trip")
    var identifying by remember(session) { mutableStateOf(false) }
    val currentSession by rememberUpdatedState(session)
    val identify: (Display) -> Unit = { display ->
        val request = fresh?.let { identifyRequest(display, it, SystemClock.elapsedRealtime(), fix) }
        if (request != null && !identifying)
            scope.launch {
                identifying = true
                try {
                    val trip = client.identify(request).tripFor(display)
                    if (currentSession !== session) return@launch
                    if (trip != null) onTrip(trip) else snackbar.showSnackbar(identifyFailed)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    if (currentSession === session) snackbar.showSnackbar(identifyFailed)
                } finally {
                    identifying = false
                }
            }
        else if (request == null) scope.launch { snackbar.showSnackbar(identifyFailed) }
    }

    Box(modifier.fillMaxSize().background(CameraNight)) {
        if (live) {
            LivePreview(frames, guide.scanning, { controls = it }, { focus = it }, { zoom++ }, Modifier.fillMaxSize())
        } else if (still != null) {
            Image(
                still.asImageBitmap(),
                tr("Photo"),
                contentScale = ContentScale.Fit,
                modifier =
                    Modifier.fillMaxSize().pointerInput(still) {
                        detectTapGestures { point ->
                            val bounds = photoBounds(size.width.toFloat(), size.height.toFloat(), still)
                            if (bounds.contains(point))
                                focus =
                                    Focus(
                                        (point.x - bounds.left) / bounds.width,
                                        (point.y - bounds.top) / bounds.height,
                                        SystemClock.elapsedRealtime(),
                                    )
                        }
                    },
            )
        }
        val hasView = (allowed || still != null) && problem == null
        if (hasView) {
            CameraMarks(
                photo = still,
                result = marked,
                vehicles = labels,
                contrast = contrast,
                focus = focus?.takeIf { elapsed - it.at < 1_200 },
                showReticle = guide.scanning && marked == null && labels.isEmpty() && still == null && !reduceMotion,
                onIdentify = identify,
            )
        }
        Box(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 12.dp, vertical = 10.dp)) {
            if (!hasView) {
                CameraUnavailable(
                    problem = problem,
                    retry = {
                        fault = null
                        if (problem == FrameFault.PHOTO && photos) pick()
                        else if (!allowed && photo == null) permission.launch(Manifest.permission.CAMERA) else retry++
                    },
                    pick = pick.takeIf { photos },
                    settings = {
                        context.startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", context.packageName, null),
                            ),
                        )
                    },
                    onWeb = onWeb,
                    onClose = if (photos) null else onBack,
                    modifier = Modifier.align(Alignment.Center),
                )
            } else {
                GuidancePanel(
                    guide = guide,
                    board = fresh,
                    sign = sign,
                    vehicles = labels,
                    fix = fix,
                    heading = pose?.heading,
                    target = arrowTarget,
                    still = still != null,
                    scanningVehicles = detect && guide.phase == CameraPhase.SCAN,
                    seconds = EngineClock.nowMs() / 1000,
                    busy = loadingPhoto || (live && !controls.ready) || (guide.scanning && result == null),
                    lowLight = result?.dark == true && !controls.torch,
                    identifying = identifying,
                    contrast = contrast,
                    reduceMotion = reduceMotion,
                    onStop = onStop,
                    onTrip = onTrip,
                    onIdentify = identify,
                    onNearby = { nearby = true },
                    reading = reading,
                    onReviewSign = if (use == SignUse.STATION) ({ review = SignReview(it, SignUse.STATION) }) else null,
                    onUseReading = if (use == SignUse.GENERAL) ({ review = SignReview(it, SignUse.GENERAL) }) else null,
                    modifier = Modifier.align(Alignment.BottomCenter),
                )
            }
            CameraHeader(
                guide = guide,
                photo = still != null,
                stationSign = stationSign,
                scanningVehicles = detect && guide.phase == CameraPhase.SCAN,
                controls = controls.takeIf { live },
                onBack = back,
                onPick = pick.takeIf { photos },
                onMenu = { more = true },
                modifier = Modifier.align(Alignment.TopCenter),
            )
            if (diagnostics)
                result?.sample?.let { sample ->
                    Text(
                        sample.summary(),
                        color = Color.White,
                        style = MaterialTheme.typography.labelSmall,
                        modifier =
                            Modifier.align(Alignment.TopCenter)
                                .padding(top = 54.dp)
                                .background(CameraPanel, RoundedCornerShape(10.dp))
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
            SnackbarHost(snackbar, Modifier.align(Alignment.TopCenter).padding(top = 64.dp))
        }
    }
    if (more)
        CameraOptions(
            hasJourney = !stationSign && journey != null && still == null,
            guidanceOn = guidanceOn,
            onGuidance = { guidanceOn = it },
            standalone = !stationSign && (journey == null || !guidanceOn) && still == null,
            vehicles = vehicles,
            onVehicles = { vehicles = it },
            contrast = contrast,
            onContrast = { contrast = it },
            reduceMotion = reduceMotion,
            onReduceMotion = { reduceMotion = it },
            diagnostic = diagnostics,
            onDiagnostic = { diagnostics = it },
            onSave = {
                more = false
                pending = log.export(SystemClock.elapsedRealtime())
                if (pending == null) scope.launch { snackbar.showSnackbar(noSamples) }
                else save.launch("santiago-camera-" + System.currentTimeMillis() + ".json")
            },
            onWeb = {
                more = false
                onWeb()
            },
            pick =
                if (photos)
                    ({
                        more = false
                        pick()
                    })
                else null,
            onClose = { more = false },
        )
    if (nearby)
        NearbySheet(
            sign?.result,
            { nearby = false },
            {
                nearby = false
                onStop(it)
            },
        )
    // Freeze what was read so a new frame can never change the text under the confirmation button.
    review?.let { value ->
        AlertDialog(
            onDismissRequest = { review = null },
            title = { Text(tr(if (value.use == SignUse.STATION) "Station sign" else "Review sign")) },
            text = { Text(value.text, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = {
                TextButton({
                    review = null
                    confirmSign(value, live, onSignText, onLiveSignConfirmed)
                }) {
                    Text(tr("Use sign"))
                }
            },
            dismissButton = { TextButton({ review = null }) { Text(tr("Cancel")) } },
        )
    }
}

@Composable
private fun rememberGuidance(
    journey: Journey?,
    first: Int,
    fix: CameraFix?,
    measured: Long?,
    resumed: Boolean,
): Guidance {
    if (journey == null) return Guidance(CameraPhase.SCAN)
    val position by rememberUpdatedState(fix)
    val measuredAt by rememberUpdatedState(measured)
    var guide by remember(journey, first) { mutableStateOf(Guidance(CameraPhase.BOARD)) }
    var follower by remember(journey) { mutableStateOf<CameraGuidance?>(null) }
    LaunchedEffect(journey, first, resumed) {
        if (!resumed) return@LaunchedEffect
        val tracker = follower ?: withContext(Dispatchers.Default) { CameraGuidance(journey) }.also { follower = it }
        while (isActive) {
            val now = EngineClock.nowMs()
            val point = position
            val timestamp = measuredAt?.let { now - (SystemClock.elapsedRealtime() - it) }
            guide = withContext(Dispatchers.Default) { tracker.current(first, point, timestamp, now) }
            delay(1_000)
        }
    }
    return guide
}

@Composable
private fun rememberBoard(
    client: KanteClient,
    guide: Guidance,
    fix: CameraFix?,
    signId: String?,
    active: Boolean,
): DepartureBoard? {
    val ride = guide.boarding
    val point by rememberUpdatedState(fix?.position)
    val canAsk = ride != null || signId != null || (guide.phase == CameraPhase.SCAN && fix != null)
    var board by remember(ride, guide.through, signId, active, canAsk) { mutableStateOf<DepartureBoard?>(null) }
    val context = LocalContext.current.applicationContext
    LaunchedEffect(client, ride, guide.through, signId, active, canAsk) {
        if (!active || !canAsk) return@LaunchedEffect
        networkAvailability(context).distinctUntilChanged().collectLatest { connected ->
            if (!connected) return@collectLatest
            var failures = 0
            while (isActive) {
                val request = dueRequest(ride, point, signId, guide.through) ?: break
                val waitMs =
                    try {
                        val result = client.due(request)
                        failures = 0
                        board =
                            DepartureBoard(
                                result,
                                SystemClock.elapsedRealtime(),
                                ride,
                                ride?.from?.quay?.stationId ?: signId,
                                through = guide.through,
                            )
                        15_000L
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        // The previous board expires on its own, even if the next poll also fails.
                        val ms = backoffWithJitterMs(failures, 15_000L, 60_000L)
                        failures = (failures + 1).coerceAtMost(3)
                        ms
                    }
                delay(waitMs)
            }
        }
    }
    return board
}
