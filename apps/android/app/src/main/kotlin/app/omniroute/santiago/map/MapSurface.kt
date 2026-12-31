package app.omniroute.santiago.map

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.PointF
import android.net.ConnectivityManager
import android.os.Bundle
import android.util.Log
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import android.widget.FrameLayout
import androidx.compose.ui.unit.IntOffset
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import app.omniroute.santiago.map.levels.LevelLayer
import kante.v1.BBox
import kante.v1.Coord
import kotlin.coroutines.resume
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Returning to the empty main map from a route auto-fit (via Planner's saved viewport restore) arrives on the same
 * frame the expanded planner bar begins collapsing (~184dp -> ~88dp). Resolve against the observed collapsed home top
 * inset so the restored center is not displaced downward by half the transient bar height difference (~48dp).
 */
internal fun shouldUseHomeTopInsetOnRouteReturn(
    command: MapCamera,
    pending: Boolean,
    fromRouteFit: Boolean,
    emptyMainMap: Boolean,
    vehicleActive: Boolean,
): Boolean =
    pending &&
        !command.fit &&
        command.target != null &&
        !command.revealOnly &&
        command.searchPoints.isEmpty() &&
        fromRouteFit &&
        emptyMainMap &&
        !vehicleActive

/**
 * The map of the app: a surface that the engine draws on, and what Android alone has for it. That is the app's
 * lifecycle, fingers, a screen reader, the display's rate, and the camera the planner asks for.
 */
internal class MapSurface(
    context: Context,
    snapshot: Bundle,
    private var frame: MapFrame,
) : FrameLayout(context), DefaultLifecycleObserver, ComponentCallbacks2 {
    private val dp = resources.displayMetrics.density
    private val lowMemoryDevice = context.getSystemService(ActivityManager::class.java)?.isLowRamDevice == true
    private var savesData = false
    private val camera = CameraState(snapshot)
    private var homeTopWidth = 0
    private var homeTopHeight = 0
    private var homeTopInset = Float.NaN
    private var pendingRouteFit = false
    private val vehicleCamera = VehicleCamera(dp)
    private var vehicleTickPending = false
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var lifecycle: Lifecycle? = null
    private var started = false
    private var resumed = false
    private var released = false
    private var rotates = frame.rotateGestures
    private val readiness = MapReadiness { says ->
        when (says) {
            MapReadiness.Says.READY -> frame.onMapReady()
            MapReadiness.Says.NO_FILES -> frame.onFailure(frame.error)
            MapReadiness.Says.NO_MAP -> frame.onFailure(NO_MAP_RUNTIME)
        }
    }
    private val late = Runnable { if (!released) readiness.late() }
    /** The map as it was drawn last. What is asked of the camera is asked of this. */
    private var seen: MapNow? = null
    internal val engine =
        MapEngineView(
            context,
            frame.theme.styleName,
            camera.look,
            object : MapEngineEvents {
                override fun onLook(now: MapNow) {
                    if (!released) look(now)
                }

                override fun onMotion(moving: Boolean) {
                    if (!released) cameraMoves(moving)
                }

                override fun onHand(hand: MapHand) {
                    if (released) return
                    keepManualView()
                    vehicleCamera.touched(frame.explorer)
                    frame.onGesture()
                }

                override fun onReleased() {
                    if (!released) vehicleCamera.released(frame.explorer)
                }

                override fun onState(state: MapState, error: String?) {
                    if (released) return
                    error?.let { Log.w("map", "the engine cannot draw: $it") }
                    if (state >= MapState.DRAWS && state <= MapState.HELD_UP) surface.background = null
                    readiness.engine(state)
                    removeCallbacks(late)
                    if (state == MapState.HELD_UP) postDelayed(late, PATIENCE_MS)
                }
            },
        )
    /** The one place the engine is seen. */
    private val surface = SurfaceView(context)

    private val onSurface =
        object : SurfaceHolder.Callback2 {
            override fun surfaceCreated(holder: SurfaceHolder) = Unit

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                if (!released) engine.show(holder.surface, width, height)
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                if (!released) engine.hide()
            }

            override fun surfaceRedrawNeeded(holder: SurfaceHolder) = Unit

            // (the window comes back with the map in it; a first map is not waited for)
            override fun surfaceRedrawNeededAsync(holder: SurfaceHolder, drawn: Runnable) =
                if (released || seen == null) drawn.run() else engine.draw(drawn)
        }

    private fun look(now: MapNow) {
        val before = seen
        seen = now
        if (before == null) {
            // (what was asked for before the engine had a size)
            applyCamera()
            updateVehicleCamera()
            idle()
        } else if (before.look == now.look && before.covered.contentEquals(now.covered)) return
        positionPopup()
        levels.onCameraMove(now.pitch)
        markers.onCameraMove(now)
    }

    /** The camera begins to move, whoever moves it, or it has come to rest: once each, not for every frame between. */
    private fun cameraMoves(moving: Boolean) {
        frameRate?.busy()
        if (!moving) idle()
    }

    /** Vehicles or the Follow marker have a new picture. */
    private fun showMoving(channel: String, json: String) {
        engine.update(channel, json)
        frameRate?.stepped()
    }

    private val frameRate = MapFrameRate.of(surface)
    private val markers =
        MapMarkers(context, scope, update = ::showMoving, hit = ::picked, roads = MapRoads.of(context))
    private val transit = TransitLayer(context, scope, engine::update, ::picked)
    private val reader =
        MarkReader(
            context,
            shown = { then -> engine.read("transit") { then(if (released) null else it) } },
            opens = { transit.opens(it, frame) },
            open = { transit.open(it, frame) },
        )
    private val levels =
        LevelLayer(
            context = context,
            scope = scope,
            lowMemory = lowMemoryDevice,
            onState = { state -> if (!released) frame.onLevels(state) },
            onCutChanged = { if (!released) tellScenery() },
        )
    private val told = HashMap<String, String>()
    private val shapeKeys = mutableMapOf<String, Any>()
    private val shapeJobs = mutableMapOf<String, Job>()
    private val shapes = mutableMapOf<String, Shapes>()
    private var hiking = false
    private var lastViewport: Pair<BBox, Double>? = null
    private val tapSlop = ViewConfiguration.get(context).scaledTouchSlop

    init {
        val edges = camera.edges(resources.displayMetrics.widthPixels, resources.displayMetrics.heightPixels)
        engine.update("viewport", "[[${edges.joinToString(",") { (it / dp).toString() }}],$rotates]")
        engine.update("land", "true")
        if (camera.look.pitch > FLAT) engine.tilt(true)
        surface.holder.addCallback(onSurface)
        surface.setBackgroundColor(emptyColor())
        levels.markers = markers
        for (view in listOf(surface, reader, markers))
            addView(view, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        context.applicationContext.registerComponentCallbacks(this)
    }

    private fun emptyColor() = if (frame.dark) 0xff151920.toInt() else 0xffeef1f2.toInt()

    fun bind(next: Lifecycle, data: MapFrame, mapLabel: String) {
        if (released) return
        if (surface.contentDescription != mapLabel) surface.contentDescription = mapLabel
        val returning = data.foreground && !frame.foreground
        val changedTarget = frame.overlay?.session != data.overlay?.session || frame.overlay?.key != data.overlay?.key
        if (frame.route.journey !== data.route.journey && data.explorer?.selection?.boundToJourney == true) {
            post { if (!released) frame.explorer?.refreshRide(frame.route.journey) }
        }
        frame = data
        if (surface.background != null) surface.setBackgroundColor(emptyColor())
        if (lifecycle !== next) {
            lifecycle?.removeObserver(this)
            stopMap()
            if (next.currentState == Lifecycle.State.DESTROYED) {
                release()
                return
            }
            lifecycle = next
            next.addObserver(this)
        }
        if (released) return
        if (!data.foreground) {
            // Opaque full-screen panels cover the map. Keep it, but draw nothing and ask for nothing new.
            if (started) stopMap()
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            return
        }
        if (returning) {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
            if (next.currentState.isAtLeast(Lifecycle.State.STARTED)) startMap()
            if (next.currentState.isAtLeast(Lifecycle.State.RESUMED)) resumeMap()
        }
        if (rotates != data.rotateGestures) {
            rotates = data.rotateGestures
            engine.update("viewport", "[null,$rotates]")
        }
        transit.bind(data, levels.openStations)
        avoidControls()
        markers.bind(data)
        levels.onFollowUpdate(data.follow, hiddenLevelPlatformRefs(data))
        engine.show(data.theme.styleName)
        refreshGeometry(data)
        tellScenery()
        applyCamera()
        updateVehicleCamera(changedTarget)
        reader.changesSoon()
    }

    fun updateHeading(heading: Float?) {
        if (released || !frame.foreground || frame.covered) return
        markers.updateHeading(heading)
    }

    /** What stands on the land, and where the open level of a station takes its place. */
    private fun tellScenery() {
        transit.stops(frame, levels.openStations)
        transit.cover(levels.covered(), LevelLayer.COVER_M)
        val much = if (lowMemoryDevice) LITTLE else 1.0
        // (riding along, all of it flies past)
        val lean = savesData || lowMemoryDevice || frame.overlay?.focus != null
        fun what(name: String, isThere: Boolean) = JSONObject().put(name, isThere).put("much", much).put("lean", lean)
        send("scenery", what("houses", frame.buildings).put("open", JSONArray(levels.openGround())))
        send("stations", what("stations", frame.stations3d))
    }

    private fun send(channel: String, what: JSONObject) {
        val message = what.toString()
        if (told.put(channel, message) != message) engine.update(channel, message)
    }

    private fun refreshGeometry(data: MapFrame) {
        val route = data.route
        shape(ROUTE, route, route.journey == null && route.trip == null) { routeShapes(route) }
        val trails = data.trails
        val dark = data.theme == BaseMap.NIGHT
        shape(TRAILS, trails to dark, trails.isEmpty()) { trailShapes(trails, dark) }
        if (data.hiking != hiking) {
            hiking = data.hiking
            engine.update("overlay", if (hiking) HIKING_OVERLAY else "null")
        }
    }

    private fun shape(name: String, key: Any, empty: Boolean, build: suspend () -> Shapes) {
        if (shapeKeys[name] == key) return
        shapeKeys[name] = key
        shapeJobs.remove(name)?.cancel()
        if (empty) {
            shapes.remove(name)
            engine.update(name, if (name == ROUTE) """{"route":[]}""" else "[]")
            return
        }
        shapeJobs[name] = scope.launch {
            val data = withContext(Dispatchers.Default) { build() }
            val old = shapes.put(name, data)
            shapeJobs.remove(name)
            if (old?.json != data.json) engine.update(name, data.json)
            applyCamera()
        }
    }

    private fun keepManualView() {
        pendingRouteFit = false
        camera.keepManualView()
    }

    private fun applyCamera() {
        val now = seen?.with(width, height) ?: return
        val command = frame.camera ?: return
        if (!started || released || width <= 0 || height <= 0) return
        val emptyMainMap = isEmptyMainMap(frame)
        if (shouldClearRouteFitBounds(frame, emptyMainMap)) {
            camera.clearRouteFitBounds()
            pendingRouteFit = false
        }
        val vehicleActive = vehicleCamera.active || frame.explorer?.active == true
        val savedRoute = if (emptyMainMap && !vehicleActive) camera.routeFitBounds() else null
        val releasingRouteFit =
            shouldReleaseRouteFit(
                command = command,
                hasAutoFit = camera.hasAutoFit(),
                hasRouteBounds = savedRoute != null,
                emptyMainMap = emptyMainMap,
                vehicleActive = vehicleActive,
                shapeJobsPending = shapeJobs.isNotEmpty(),
            )
        val resizing = !camera.pending(command)
        val restoringRouteReturn =
            shouldUseHomeTopInsetOnRouteReturn(
                command = command,
                pending = !resizing,
                fromRouteFit = (camera.hasAutoFit() && savedRoute != null) || pendingRouteFit,
                emptyMainMap = emptyMainMap,
                vehicleActive = vehicleActive,
            )
        if (emptyMainMap && !releasingRouteFit && !restoringRouteReturn) {
            val top = frame.topInset.value
            if (top.isFinite() && top >= MIN_HOME_TOP_INSET_DP) {
                if (homeTopWidth != width || homeTopHeight != height) {
                    homeTopWidth = width
                    homeTopHeight = height
                    homeTopInset = top
                } else {
                    homeTopInset = if (homeTopInset.isFinite()) minOf(homeTopInset, top) else top
                }
            }
        }
        if (
            resizing &&
                !releasingRouteFit &&
                (vehicleActive || !camera.needsRefit(command, width, height, frame.topInset.value))
        )
            return
        val bounds = Bounds()
        var routeFit = false
        val fitTop =
            if (releasingRouteFit || restoringRouteReturn) {
                resolveHomeTopInset(
                    frame.topInset.value,
                    homeTopInset,
                    homeTopWidth == width && homeTopHeight == height,
                )
            } else frame.topInset.value
        val insets =
            cameraInsets(
                width,
                height,
                dp,
                fitTop,
                frame.bottomInset.value,
                controlsAtEnd = command.fit || command.revealOnly,
                rtl = layoutDirection == LAYOUT_DIRECTION_RTL,
                creditHeightPx = frame.creditSize.height,
            )
        if (releasingRouteFit && savedRoute != null) {
            bounds.add(savedRoute)
        } else if (command.searchPoints.isNotEmpty()) {
            if (!now.misses(command.searchPoints, insets)) {
                pendingRouteFit = false
                camera.record(command, width, height, frame.topInset.value)
                return
            }
            command.searchPoints.forEach { bounds.add(it) }
        } else if (command.fit) {
            if (shapeJobs.isNotEmpty()) {
                if (frame.route.journey != null || frame.route.trip != null) pendingRouteFit = true
                return
            }
            val route = shapes[ROUTE]?.bounds
            val trails = shapes[TRAILS]?.bounds
            when {
                route != null && !route.empty -> {
                    bounds.add(route)
                    routeFit = true
                }
                trails != null && !trails.empty -> bounds.add(trails)
                else -> frame.places.forEach { bounds.add(it.pos) }
            }
            if (frame.route.trip == null && trails == null) {
                frame.origin?.pos?.let { bounds.add(it) }
                frame.destination?.pos?.let { bounds.add(it) }
            }
            if (!routeFit && (frame.route.journey != null || frame.route.trip != null) && !bounds.empty) {
                routeFit = true
            }
        }
        if (vehicleCamera.active && (command.fit || command.target != null)) {
            if (frame.explorer?.following == true) frame.explorer?.close()
            vehicleCamera.finish(engine, width, height, handoff = true)
        }
        pendingRouteFit = false
        val asked = if (resizing && !releasingRouteFit) command.copy(animate = false) else command
        val plan =
            cameraPlan(asked, bounds, insets) { places, nearest, bearing ->
                now.fit(places, insets, nearest, bearing)
            } ?: return
        camera.record(
            asked,
            width,
            height,
            fitTop,
            routeBounds = if (routeFit) bounds else null,
            trackFit = !releasingRouteFit,
        )
        if (plan.tilted != null && plan.tilted != now.tilted) engine.tilt(plan.tilted)
        engine.travel(plan.to, plan.covered, plan.way, plan.seconds)
    }

    private val vehicleTick =
        object : Runnable {
            override fun run() {
                vehicleTickPending = false
                val now = seen ?: return
                if (released || !resumed || width <= 0 || height <= 0) return
                if (frame.explorer?.active != true) {
                    vehicleCamera.finish(engine, width, height, handoff = false)
                    return
                }
                val wait = vehicleCamera.step(engine, now, frame, markers, width, height)
                if (vehicleCamera.active) keepManualView()
                vehicleTickPending = postDelayed(this, wait ?: return)
            }
        }

    private fun updateVehicleCamera(immediate: Boolean = false) {
        if (immediate && vehicleTickPending) {
            removeCallbacks(vehicleTick)
            vehicleTickPending = false
        }
        if (released || !resumed || vehicleTickPending || (frame.overlay == null && !vehicleCamera.active)) return
        vehicleTickPending = post(vehicleTick)
    }

    private fun idle() {
        val now = seen ?: return
        if (released || !started || width <= 0 || height <= 0) return
        positionPopup(dismissOutside = true)
        camera.save(now.look, now.covered)
        val box = now.box
        val centre = now.centre
        markers.onCameraIdle(now)
        levels.onCameraIdle(
            center = centre,
            zoom = now.zoom,
            tilt = now.pitch,
            language = frame.language,
            follow = frame.follow,
            hiddenPlatformRefs = hiddenLevelPlatformRefs(frame),
        )
        if (lastViewport?.first != box || lastViewport?.second != now.zoom) {
            lastViewport = box to now.zoom
            frame.onViewport(box, now.zoom)
        }
        frame.onCameraChanged(centre, now.zoom, (now.bearing + 360) % 360, now.pitch)
        reader.changed()
    }

    fun unproject(x: Float, y: Float): Coord? {
        if (released || !started || x !in 0f..width.toFloat() || y !in 0f..height.toFloat()) return null
        return seen?.place(x, y)
    }

    suspend fun hill(points: JSONArray, bounds: JSONArray): JSONObject? {
        engine.update("hill", JSONObject().put("points", points).put("bounds", bounds).toString())
        try {
            while (true) {
                val told = suspendCancellableCoroutine { engine.read("hill") { said -> if (it.isActive) it.resume(said) } }
                if (told != null) return JSONObject(told)
                delay(HILL_MS)
            }
        } finally {
            engine.update("hill", "null")
        }
    }

    fun panBy(dx: Float, dy: Float) {
        if (released || !started || !dx.isFinite() || !dy.isFinite()) return
        keepManualView()
        engine.pan(-dx, -dy)
    }

    fun chooseLevel(floorId: Double?) {
        if (!released) levels.choose(floorId)
    }

    fun toggleLevelsExpanded() {
        if (!released) levels.toggleExpanded()
    }

    fun closeLevelsExpanded() {
        if (!released) levels.closeExpanded()
    }

    private fun hiddenLevelPlatformRefs(data: MapFrame): Set<String> {
        val journey = data.route.journey ?: return emptySet()
        val out = HashSet<String>()
        for (leg in journey.legsList) {
            if (!leg.hasRide()) continue
            val ref = leg.ride.from.quay.label.trim()
            if (ref.isNotEmpty()) out.add(ref)
        }
        return out
    }

    private fun positionPopup(dismissOutside: Boolean = false) {
        val popup = frame.popup
        val point = popup.point ?: return
        val now = seen ?: return
        val at = now.spot(point)
        if (at == null || (dismissOutside && (at.x < 0 || at.x > width || at.y < 0 || at.y > height))) {
            popup.dismiss()
        } else popup.anchor = IntOffset(at.x.roundToInt(), at.y.roundToInt())
    }

    private fun avoidControls() = transit.avoid(frame, width, height, dp, layoutDirection == LAYOUT_DIRECTION_RTL)

    private fun selectFeature(at: PointF): Boolean =
        transit
            .tap(
                at,
                frame,
                vehicle = { exact -> markers.select(at, exact) },
                sign = { false },
                zoom = {
                    keepManualView()
                    frame.onGesture()
                    engine.zoom(1.0, at.x, at.y, 0.35)
                },
            )
            .also { if (it) positionPopup() }

    /**
     * A mark is opened as soon as the finger is up. Beside them one waits whether it comes down again: the engine tilts
     * the map then, and no pin is to be dropped.
     */
    private val taps =
        GestureDetector(
            context,
            object : GestureDetector.SimpleOnGestureListener() {
                private var isDone = false

                override fun onDown(e: MotionEvent) = true

                override fun onSingleTapUp(e: MotionEvent): Boolean {
                    android.os.Trace.beginSection("Santiago.tap")
                    isDone =
                        try {
                            selectFeature(PointF(e.x, e.y))
                        } finally {
                            android.os.Trace.endSection()
                        }
                    return true
                }

                override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                    if (released || isDone) return true
                    if (levels.isExpanded) levels.closeExpanded() else seen?.place(e.x, e.y)?.let(frame.onTap)
                    return true
                }

                override fun onLongPress(e: MotionEvent) {
                    if (released) return
                    frame.onLongPress(seen?.place(e.x, e.y) ?: return)
                    positionPopup()
                }
            },
        )

    // What the engine showed where the finger came down. It draws on a thread of its own, which this one does not wait
    // for: what the finger does until then is done in the same order afterwards.
    private var picked = emptyMap<String, String>()
    private val waiting = ArrayDeque<MotionEvent>()

    private fun picked(channel: String, x: Float, y: Float): String? =
        picked[channel].takeIf { x >= 0 || channel == FOLLOW } ?: if (x < 0) engine.shows(channel) else null

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (released) return super.dispatchTouchEvent(ev)
        if (ev.actionMasked == MotionEvent.ACTION_DOWN) {
            waiting.add(MotionEvent.obtain(ev))
            engine.pick(PICKED, ev.x, ev.y) { found ->
                picked = found
                // (up to the next finger that comes down alone: that one waits for its own)
                do {
                    val next = waiting.removeFirstOrNull() ?: break
                    if (!released) touched(next)
                    next.recycle()
                } while (waiting.firstOrNull()?.actionMasked != MotionEvent.ACTION_DOWN)
            }
            return true
        }
        if (waiting.isEmpty()) return touched(ev)
        waiting.add(MotionEvent.obtain(ev))
        return true
    }

    private fun touched(ev: MotionEvent): Boolean {
        frameRate?.busy()
        if (!transit.touch(frame, ev, tapSlop, ::startGesture, ::unproject)) startGesture(ev)
        return true
    }

    private fun startGesture(ev: MotionEvent) {
        engine.onTouchEvent(ev)
        taps.onTouchEvent(ev)
    }

    /** A mouse's wheel. */
    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (released || !engine.onGenericMotionEvent(event)) return super.onGenericMotionEvent(event)
        keepManualView()
        frame.onGesture()
        return true
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        avoidControls()
        if (w > 0 && h > 0)
            post {
                applyCamera()
                idle()
                updateVehicleCamera()
            }
    }

    override fun onStart(owner: LifecycleOwner) = startMap()

    override fun onResume(owner: LifecycleOwner) = resumeMap()

    private fun startMap() {
        if (released || started || !frame.foreground) return
        started = true
        savesData =
            runCatching {
                    context.getSystemService(ConnectivityManager::class.java)?.restrictBackgroundStatus ==
                        ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
                }
                .getOrDefault(true)
        tellScenery()
        applyCamera()
        idle()
    }

    private fun resumeMap() {
        if (released || resumed || !frame.foreground) return
        resumed = true
        engine.running(true)
        markers.running = true
        updateVehicleCamera()
    }

    override fun onPause(owner: LifecycleOwner) = pauseMap()

    override fun onStop(owner: LifecycleOwner) = stopMap()

    override fun onDestroy(owner: LifecycleOwner) = release()

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        // API 26-33 can report pressure while the map is visible, before UI_HIDDEN.
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) onLowMemory()
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onLowMemory() {
        if (!released) {
            levels.trim()
            engine.trim()
        }
    }

    private fun pauseMap() {
        if (!resumed) return
        // A full-screen panel may remove the view midway through a gesture, before idle.
        if (width > 0 && height > 0) seen?.let { camera.save(it.look, it.covered) }
        removeCallbacks(vehicleTick)
        vehicleTickPending = false
        resumed = false
        markers.running = false
        engine.running(false)
    }

    private fun stopMap() {
        pauseMap()
        if (!started) return
        started = false
    }

    fun release() {
        if (released) return
        released = true
        removeCallbacks(late)
        pendingRouteFit = false
        lifecycle?.removeObserver(this)
        lifecycle = null
        context.applicationContext.unregisterComponentCallbacks(this)
        scope.cancel()
        stopMap()
        markers.release()
        levels.release()
        surface.holder.removeCallback(onSurface)
        // (its surface goes with this view)
        engine.hide()
        engine.close()
    }

    private companion object {
        const val FOLLOW = "follow"
        val PICKED = listOf("transit", "vehicles", FOLLOW)
        /** The share of the houses that a phone with little memory draws. */
        const val LITTLE = 0.5
        /** So long files may not come before the map says so. */
        const val PATIENCE_MS = 6_000L
        const val HILL_MS = 400L
    }
}
