package app.omniroute.santiago.terrain

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.Paint
import android.graphics.Typeface
import android.opengl.GLSurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateRotation
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.RotateLeft
import androidx.compose.material.icons.automirrored.filled.RotateRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.FitScreen
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapTrail
import app.omniroute.santiago.ui.tr
import app.omniroute.santiago.map.VEHICLE_DIM_MS
import app.omniroute.santiago.map.VEHICLE_EXPIRE_MS
import kante.v1.BBox
import kante.v1.VehiclesResponse
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.delay
import kante.v1.Coord
import kante.v1.Journey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.roundToInt

private const val SWISS_LAT = 46.8182
private const val SWISS_LON = 8.2275
private const val TERRAIN_CREDIT = "© swisstopo · © Mapterhorn (swissALTI3D)"

private fun Coord.latLon(): Pair<Double, Double>? {
    val la = lat
    val lo = lon
    return if (la in -MAX_LATITUDE..MAX_LATITUDE && lo in -180.0..180.0 && (latE7 != 0 || lonE7 != 0)) la to lo else null
}

private fun systemSupportsGles2(context: Context): Boolean = try {
    val am = context.getSystemService(ActivityManager::class.java)
    (am?.deviceConfigurationInfo?.reqGlEsVersion ?: 0) >= 0x20000
} catch (_: RuntimeException) {
    false
}

/** Match the web viewer's smaller download area on restricted or slow networks. */
private fun restrictBuildingData(context: Context): Boolean = try {
    val network = context.getSystemService(android.net.ConnectivityManager::class.java)
    val down = network?.getNetworkCapabilities(network.activeNetwork)?.linkDownstreamBandwidthKbps ?: 0
    network?.restrictBackgroundStatus == android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED ||
        down in 1..1500
} catch (_: RuntimeException) {
    true
}

private fun systemLowOnMemory(context: Context): Boolean = try {
    val am = context.getSystemService(ActivityManager::class.java)
    am == null || am.isLowRamDevice || am.memoryClass < 192
} catch (_: RuntimeException) {
    true
}

/**
 * The enhanced terrain view: a fullscreen 3D picture of the real land (Mapterhorn elevation,
 * swisstopo's national map or SWISSIMAGE draped over it) with the supplied trails and journey
 * on top. One finger pans; two fingers pinch to zoom, twist to orbit and drag up or down to
 * tilt; a double tap centres on the tapped point. [onBack] (also the system back) returns to the
 * map at once. Nothing is collected in the background and no permission is needed.
 *
 * [onSatelliteChange] reports the layer chosen here so the 2D map can follow; [onCameraChange]
 * reports where the user left the camera (centre, zoom, bearing) when leaving.
 */
@Composable
fun TerrainScreen(
    center: Coord,
    zoom: Double,
    bearing: Double,
    satellite: Boolean,
    trails: List<MapTrail>,
    journey: Journey?,
    userLocation: Coord?,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    initialPitch: Double = 55.0,
    onSatelliteChange: ((Boolean) -> Unit)? = null,
    onCameraChange: ((center: Coord, zoom: Double, bearing: Double) -> Unit)? = null,
    buildings: Boolean = true,
    onBoard: Boolean = false,
    traffic: VehiclesResponse? = null,
    onTrafficBounds: ((BBox?) -> Unit)? = null,
) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val dataSaver = remember(context) { restrictBuildingData(context) }
    val glOk = remember { systemSupportsGles2(context) }
    val origin = remember { center.latLon() ?: userLocation?.latLon() ?: (SWISS_LAT to SWISS_LON) }
    val frame = remember { WorldFrame(origin.first, origin.second) }
    val scene = remember { TerrainScene(context, frame, systemLowOnMemory(context)) }
    var camera by remember {
        mutableStateOf(TerrainCamera(0.0, 0.0, 0.0, (if (zoom.isFinite()) zoom else 12.0).coerceIn(MIN_ZOOM, MAX_ZOOM),
            initialPitch.coerceIn(MIN_PITCH, MAX_PITCH), TerrainCamera.normalizeBearing(if (bearing.isFinite()) bearing else 0.0)))
    }
    var sat by remember { mutableStateOf(satellite) }
    var orbit by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var view by remember { mutableStateOf<GLSurfaceView?>(null) }
    val info by scene.info.collectAsState()
    val paths = remember(trails, journey) { TerrainRoutes.trails(trails) + TerrainRoutes.journey(journey) }
    val user = remember(userLocation) { userLocation?.latLon() }
    val latestCamera by rememberUpdatedState(camera)
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    var cardSize by remember { mutableStateOf(IntSize.Zero) }
    var autoFitDone by remember { mutableStateOf(false) }
    val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val composeDensity = LocalDensity.current
    val layoutDirection = LocalLayoutDirection.current
    val system = WindowInsets.safeDrawing
    val sysLeft = system.getLeft(composeDensity, layoutDirection)
    val sysTop = system.getTop(composeDensity)
    val sysRight = system.getRight(composeDensity, layoutDirection)
    val sysBottom = system.getBottom(composeDensity)
    val leave by rememberUpdatedState(onCameraChange)

    fun exit() {
        leave?.let { report ->
            val c = latestCamera
            report(app.omniroute.santiago.kante.coord(frame.lat(c.targetY), frame.lon(c.targetX)), c.zoom, c.bearingDeg)
        }
        onBack()
    }
    BackHandler { exit() }

    DisposableEffect(scene) {
        val app = context.applicationContext
        val callbacks = object : ComponentCallbacks2 {
            override fun onConfigurationChanged(newConfig: Configuration) = Unit
            @Deprecated("Deprecated in Java")
            override fun onLowMemory() = scene.reduce()
            override fun onTrimMemory(level: Int) {
                @Suppress("DEPRECATION")
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) scene.reduce()
            }
        }
        app.registerComponentCallbacks(callbacks)
        onDispose {
            app.unregisterComponentCallbacks(callbacks)
            scene.close()
        }
    }
    LaunchedEffect(paths) { scene.paths = paths }
    val window = if (onTrafficBounds != null && error == null && glOk) TerrainFleetRules.area(camera, frame) else null
    LaunchedEffect(window, onTrafficBounds != null) { onTrafficBounds?.invoke(window) }
    // Repaint even a parked fleet on a lost connection so it dims, then disappears.
    LaunchedEffect(traffic, window != null) {
        if (window == null || traffic == null) return@LaunchedEffect
        delay(VEHICLE_DIM_MS + 100)
        scene.requestRender()
        delay(VEHICLE_EXPIRE_MS - VEHICLE_DIM_MS)
        scene.requestRender()
    }
    SideEffect {
        scene.traffic = traffic.takeIf { window != null }
        scene.buildings = buildings
        scene.buildingsSaver = dataSaver || onBoard
        scene.camera = camera
        scene.satellite = sat
        scene.density = density
        view?.requestRender()
    }
    LaunchedEffect(orbit) {
        if (!orbit) return@LaunchedEffect
        var last = 0L
        while (true) withFrameNanos { now ->
            if (last != 0L) camera = camera.rotateBy((now - last) / 1e9 * 8.0)
            last = now
        }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, view) {
        val v = view
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> v?.onPause()
                Lifecycle.Event.ON_RESUME -> v?.onResume()
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    /** Where the route may be drawn: clear of the system bars, buttons, the figures card and the marker labels. */
    fun safeInsets(): SafeInsets {
        val d = density.toDouble()
        val w = viewSize.width / d
        val h = viewSize.height / d
        val controls = if (landscape) 2 * 48.0 + 6.0 else 48.0
        val left = sysLeft / d + 8 + 24
        val top = sysTop / d + 8 + 48 + 32
        val right = sysRight / d + 8 + controls + 24
        val bottom = sysBottom / d + 8 + 12
        // The card grows once the route figures are in; leave room for that from the start.
        val cardW = cardSize.width / d + 12
        val cardH = max(cardSize.height / d, 170.0) + 12
        val above = max(0.0, w - left - right) * max(0.0, h - top - bottom - cardH)
        val beside = max(0.0, w - left - cardW - right) * max(0.0, h - top - bottom)
        return if (above >= beside) SafeInsets(left, top, right, bottom + cardH) else SafeInsets(left + cardW, top, right, bottom)
    }

    fun routePoints(): Pair<DoubleArray, DoubleArray> {
        val xs = ArrayList<Double>()
        val ys = ArrayList<Double>()
        for (p in paths) for (i in 0 until p.size) { xs += frame.x(p.lons[i]); ys += frame.y(p.lats[i]) }
        return xs.toDoubleArray() to ys.toDoubleArray()
    }

    fun fit() {
        if (viewSize.width <= 0 || viewSize.height <= 0) return
        val (xs, ys) = routePoints()
        CameraFit.fit(camera, xs, ys, viewSize.width, viewSize.height, density, safeInsets())?.let { camera = it }
    }

    // On opening: keep the camera the map handed over when the whole route is already in the clear,
    // otherwise fit the route once (same tilt and heading) so no end hides behind a button or the card.
    LaunchedEffect(viewSize, cardSize.height > 0, paths) {
        if (autoFitDone || paths.isEmpty() || viewSize.width <= 0 || viewSize.height <= 0 || cardSize.height <= 0) return@LaunchedEffect
        autoFitDone = true
        val (xs, ys) = routePoints()
        val (sx, sy) = CameraFit.sample(xs, ys)
        if (!CameraFit.fits(camera, sx, sy, viewSize.width, viewSize.height, density, safeInsets())) fit()
    }

    fun centerOnUser() {
        val (la, lo) = user ?: return
        camera = camera.withTarget(frame.x(lo), frame.y(la)).let { if (it.zoom < 14.0) it.copy(zoom = 14.0) else it }
    }

    Box(modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).onSizeChanged { viewSize = it }) {
        val message = error ?: if (!glOk) tr("3D view needs OpenGL ES 2, which this device does not offer.") else null
        if (message != null) {
            Column(Modifier.align(Alignment.Center).safeDrawingPadding().verticalScroll(rememberScrollState()).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(tr("The 3D terrain view could not start."), style = MaterialTheme.typography.titleMedium)
                Spacer(Modifier.height(8.dp))
                Text(message, style = MaterialTheme.typography.bodySmall)
                Spacer(Modifier.height(16.dp))
                FilledTonalButton(onClick = ::exit) { Text(tr("Back to map")) }
            }
            return@Box
        }

        AndroidView(
            factory = { ctx ->
                GLSurfaceView(ctx).apply {
                    setEGLContextClientVersion(2)
                    preserveEGLContextOnPause = true
                    setRenderer(TerrainRenderer(scene) { msg -> post { error = msg } })
                    renderMode = GLSurfaceView.RENDERMODE_WHEN_DIRTY
                    scene.requestRender = { requestRender() }
                    // One outstanding frame at most. Keep the surface idle when all rides stop.
                    val posted = AtomicBoolean()
                    val next = Runnable { posted.set(false); scene.requestRender() }
                    scene.requestMotionFrame = {
                        if (posted.compareAndSet(false, true)) {
                            if (!postDelayed(next, if (scene.lowMemory) 65L else 32L)) posted.set(false)
                        }
                    }
                    view = this
                }
            },
            modifier = Modifier.fillMaxSize(),
            onRelease = { it.onPause(); scene.requestRender = {}; scene.requestMotionFrame = {} },
        )

        val viewDescription = tr("3D terrain view. Drag to move, pinch to zoom, twist to turn, drag two fingers up or down to tilt.")
        Box(
            Modifier.fillMaxSize()
                .semantics { contentDescription = viewDescription }
                .pointerInput(density) {
                    var lastTapAt = 0L
                    var lastTap = Offset.Zero
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        orbit = false
                        val start = down.position
                        val startedAt = down.uptimeMillis
                        var moved = false
                        var multi = false
                        var endedAt = startedAt
                        while (true) {
                            val event = awaitPointerEvent()
                            endedAt = event.changes.maxOf { it.uptimeMillis }
                            val pressed = event.changes.filter { it.pressed }
                            if (pressed.isEmpty()) break
                            if (pressed.size >= 2) {
                                multi = true
                                moved = true
                                val zoomChange = event.calculateZoom()
                                val rotation = event.calculateRotation()
                                val pan = event.calculatePan()
                                var c = camera
                                if (zoomChange.isFinite() && zoomChange > 0f) c = c.zoomBy(log2(zoomChange.toDouble()))
                                if (rotation.isFinite()) c = c.rotateBy(-rotation.toDouble())
                                val tilting = abs(zoomChange - 1f) < 0.015f && abs(pan.y) > 2 * abs(pan.x)
                                c = if (tilting) c.tiltBy(-pan.y / density * 0.35) else c.panBy(pan.x / density.toDouble(), pan.y / density.toDouble())
                                camera = c
                            } else if (!multi) {
                                val p = pressed[0]
                                if (!moved && (p.position - start).getDistance() > viewConfiguration.touchSlop) moved = true
                                if (moved) {
                                    val d = p.position - p.previousPosition
                                    camera = camera.panBy(d.x / density.toDouble(), d.y / density.toDouble())
                                }
                            }
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                        val now = endedAt
                        if (!moved && !multi && endedAt - startedAt < 300) {
                            if (now - lastTapAt < 320 && (start - lastTap).getDistance() < 48 * density) {
                                lastTapAt = 0L
                                val drawn = info.camera
                                if (drawn != null && info.widthPx > 0 && info.heightPx > 0) {
                                    val proj = Projector(drawn.viewProjection(info.widthPx, info.heightPx, density), info.widthPx, info.heightPx)
                                    proj.ground(start.x.toDouble(), start.y.toDouble(), drawn.targetZ)
                                        // A tap near the horizon would fly far away; ignore it.
                                        ?.takeIf { it[0].isFinite() && it[1].isFinite() &&
                                            kotlin.math.hypot(it[0] - drawn.targetX, it[1] - drawn.targetY) < drawn.distance(info.heightPx / density.toDouble()) * 6 }
                                        ?.let { camera = camera.withTarget(it[0], it[1]) }
                                }
                            } else {
                                lastTapAt = now
                                lastTap = start
                            }
                        }
                    }
                },
        )

        Markers(scene, info, density, paths, user)

        Box(Modifier.fillMaxSize().safeDrawingPadding().padding(8.dp)) {
            FilledTonalButton(onClick = ::exit, modifier = Modifier.align(Alignment.TopStart).padding(end = 56.dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null)
                Spacer(Modifier.width(6.dp))
                Text(tr("Back to map"))
            }
            val northLabel = tr("Turn to north")
            FilledTonalIconButton(
                onClick = { camera = camera.copy(bearingDeg = 0.0) },
                modifier = Modifier.align(Alignment.TopEnd).semantics { contentDescription = northLabel },
            ) {
                Icon(Icons.Filled.Explore, contentDescription = null, modifier = Modifier.rotate(-camera.bearingDeg.toFloat() - 45f))
            }
            Column(
                Modifier.align(Alignment.CenterEnd).padding(top = 56.dp, bottom = 56.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                horizontalAlignment = Alignment.End,
            ) {
                val controls = buildList {
                    add(Control(Icons.Filled.Add, tr("Zoom in")) { camera = camera.zoomBy(1.0) })
                    add(Control(Icons.Filled.Remove, tr("Zoom out")) { camera = camera.zoomBy(-1.0) })
                    add(Control(Icons.Filled.KeyboardArrowUp, tr("Tilt more")) { camera = camera.tiltBy(10.0) })
                    add(Control(Icons.Filled.KeyboardArrowDown, tr("Tilt less")) { camera = camera.tiltBy(-10.0) })
                    add(Control(Icons.AutoMirrored.Filled.RotateLeft, tr("Turn left")) { camera = camera.rotateBy(-20.0) })
                    add(Control(Icons.AutoMirrored.Filled.RotateRight, tr("Turn right")) { camera = camera.rotateBy(20.0) })
                    add(Control(if (orbit) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (orbit) tr("Stop orbiting") else tr("Orbit")) { orbit = !orbit })
                    if (paths.isNotEmpty()) add(Control(Icons.Filled.FitScreen, tr("Show the whole route")) { orbit = false; fit() })
                    if (user != null) add(Control(Icons.Filled.MyLocation, tr("Show my position")) { orbit = false; centerOnUser() })
                    add(Control(Icons.Filled.Layers, if (sat) tr("Show the map") else tr("Show satellite images")) {
                        sat = !sat
                        onSatelliteChange?.invoke(sat)
                    })
                }
                if (landscape) {
                    controls.chunked(2).forEach { pair ->
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { pair.forEach { ControlButton(it) } }
                    }
                } else controls.forEach { ControlButton(it) }
            }
            // The credit lives in the card, so the two can never overlap on a narrow screen.
            val maxReadoutHeight = (viewSize.height / density * if (landscape) 0.66f else 0.44f).dp.coerceAtLeast(90.dp)
            Readouts(scene, info, camera, paths, user, sat,
                Modifier.align(Alignment.BottomStart).padding(end = if (landscape) 110.dp else 56.dp)
                    .heightIn(max = maxReadoutHeight).onSizeChanged { cardSize = it })
        }
    }
}

private class Control(val icon: ImageVector, val label: String, val action: () -> Unit)

@Composable
private fun ControlButton(control: Control) {
    FilledTonalIconButton(onClick = control.action, modifier = Modifier.size(48.dp)) {
        Icon(control.icon, contentDescription = control.label)
    }
}

/** Route ends and the user's position, projected from the camera the GL thread last drew. */
@Composable
private fun Markers(scene: TerrainScene, info: TerrainFrameInfo, density: Float, paths: List<TerrainPath>, user: Pair<Double, Double>?) {
    val cam = info.camera ?: return
    if (info.widthPx <= 0 || info.heightPx <= 0) return
    val startLabel = tr("Start")
    val endLabel = tr("End")
    val youLabel = tr("You")
    val paint = remember { Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = Typeface.DEFAULT_BOLD } }
    val proj = remember(info) { Projector(cam.viewProjection(info.widthPx, info.heightPx, density), info.widthPx, info.heightPx) }
    val frame = scene.frame
    fun at(lat: Double, lon: Double): Offset? {
        val x = frame.x(lon)
        val y = frame.y(lat)
        // Before its elevation loads (or beyond the drawn land) a point sits at the target's level, so an end stays marked.
        val z = scene.heights.metres(x, y, 13, 13)?.let { frame.z(it, y) } ?: cam.targetZ
        val p = proj.project(x, y, z) ?: return null
        return Offset(p[0].toFloat(), p[1].toFloat())
    }
    val marks = buildList {
        paths.firstOrNull()?.let { p -> at(p.lats[0], p.lons[0])?.let { add(Triple(it, startLabel, Color(0xFF1B7F3B))) } }
        paths.lastOrNull()?.let { p -> at(p.lats[p.size - 1], p.lons[p.size - 1])?.let { add(Triple(it, endLabel, Color(0xFFB3261E))) } }
        user?.let { (la, lo) -> at(la, lo)?.let { add(Triple(it, youLabel, Color(0xFF1A73E8))) } }
    }
    Canvas(Modifier.fillMaxSize()) {
        paint.textSize = 13f * density
        for ((o, label, color) in marks) {
            if (o.x < -50 || o.y < -50 || o.x > size.width + 50 || o.y > size.height + 50) continue
            drawCircle(Color.White, 9f * density, o)
            drawCircle(color, 6.5f * density, o)
            val text = label
            val tw = paint.measureText(text)
            val x = o.x - tw / 2
            val y = o.y - 14f * density
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 3f * density
            paint.color = android.graphics.Color.WHITE
            drawContext.canvas.nativeCanvas.drawText(text, x, y, paint)
            paint.style = Paint.Style.FILL
            paint.color = android.graphics.Color.rgb((color.red * 255).roundToInt(), (color.green * 255).roundToInt(), (color.blue * 255).roundToInt())
            drawContext.canvas.nativeCanvas.drawText(text, x, y, paint)
        }
    }
}

private fun metres(value: Double) = "${value.roundToInt()} m"

@Composable
private fun Readouts(
    scene: TerrainScene,
    info: TerrainFrameInfo,
    camera: TerrainCamera,
    paths: List<TerrainPath>,
    user: Pair<Double, Double>?,
    satellite: Boolean,
    modifier: Modifier,
) {
    val frame = scene.frame
    val ground = scene.heights.metres(camera.targetX, camera.targetY, 13, 13)
    val youHeight = user?.let { (la, lo) -> scene.heights.metres(frame.x(lo), frame.y(la), 13, 13) }
    val bar = TerrainScale.bar(TerrainScale.metresPerDp(camera, frame))
    var stats by remember { mutableStateOf<RouteStats?>(null) }
    LaunchedEffect(paths, info.loading == 0, scene.demVersion.get() / 8) {
        stats = withContext(Dispatchers.Default) {
            RouteFigures.measure(paths, { la, lo -> scene.heights.sample(frame.x(lo), frame.y(la), 13, 13) })
        }
    }
    val heading = Math.floorMod(camera.bearingDeg.roundToInt(), 360)
    val cardinal = terrainDirection(heading, app.omniroute.santiago.ui.currentTranslationSnapshot().language)
    val colors = MaterialTheme.colorScheme
    Surface(modifier.widthIn(max = 260.dp), shape = RoundedCornerShape(14.dp),
        color = colors.surfaceContainer.copy(alpha = .96f), contentColor = colors.onSurface, shadowElevation = 3.dp) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 9.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)) {
            val style = MaterialTheme.typography.bodySmall
            Text("${tr("Ground at centre")}: ${ground?.let(::metres) ?: "–"}", style = style)
            if (user != null) Text("${tr("Your position")}: ${youHeight?.let(::metres) ?: "–"}", style = style)
            Text("${tr("Tilt")} ${camera.pitchDeg.roundToInt()}° · ${tr("Heading")} $heading° $cardinal", style = style)
            stats?.let { s ->
                val approx = if (s.approximate) "≈ " else ""
                Text("${tr("Route")}: $approx${TerrainScale.distanceLabel(s.metres.coerceAtLeast(0.0))}", style = style)
                if (s.ascentM != null && s.descentM != null) Text("↑ ${metres(s.ascentM)}  ↓ ${metres(s.descentM)}", style = style)
                if (s.minM != null && s.maxM != null) Text("${tr("Lowest")} ${metres(s.minM)} · ${tr("Highest")} ${metres(s.maxM)}", style = style)
            }
            bar?.let { b ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.width(b.widthDp.dp).height(4.dp).background(colors.onSurface))
                    Spacer(Modifier.width(6.dp))
                    Text(b.label, style = style)
                }
            }
            val status = when {
                info.failed > 0 -> tr("Some tiles could not be loaded.")
                info.loading > 0 -> tr("Loading terrain…")
                info.noElevation -> tr("No elevation data here.")
                else -> null
            }
            if (status != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(status, style = style, modifier = Modifier.weight(1f, fill = false).semantics { liveRegion = LiveRegionMode.Polite })
                    if (info.failed > 0) TextButton(onClick = scene::retry) { Text(tr("Retry")) }
                }
            }
            Text(if (satellite) tr("SWISSIMAGE aerial images") else tr("National map"), style = style, color = colors.onSurfaceVariant)
            Text(TERRAIN_CREDIT, fontSize = 10.sp, lineHeight = 12.sp, color = colors.onSurfaceVariant)
        }
    }
}
