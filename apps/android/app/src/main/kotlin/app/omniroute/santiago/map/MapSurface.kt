package app.omniroute.santiago.map

import android.app.ActivityManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.PointF
import android.net.ConnectivityManager
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.SurfaceView
import android.widget.FrameLayout
import androidx.compose.ui.unit.IntOffset
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.Follow
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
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
 * The map of the app: a surface that the engine draws on, and what Android alone has for it. That is the app's
 * lifecycle, fingers, a screen reader, the display's rate, the camera the planner asks for, and whom it goes along
 * with.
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
    /** What is over the edges, and what is chosen, as the engine was told. */
    private var edges = frame.edges()
    private var chosen: Place? = null
    /** This map has not been sent anywhere yet: what was fitted before it was made is fitted again. */
    private var isNew = true
    private val lineCamera = LineCamera()
    private var lineTickPending = false
    /** Whom the map goes along with, as it said last, and the vehicle it was told to. */
    private var follows = MapFollows.NOBODY
    private var vehicle: Pair<Long, String>? = null
    private var isResumed = false
    private var idledAt = 0L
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
    private val rides = OwnOnMap(Follow.own)
    internal val engine: MapEngineView =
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
                    lineCamera.keep(frame.explorer)
                    frame.onGesture()
                }

                override fun onFollows(who: MapFollows) {
                    if (released) return
                    val before = follows
                    follows = who
                    val explorer = frame.explorer
                    if (before == MapFollows.VEHICLE && who != before && explorer?.following == true) {
                        // (the map has somebody else already, and is not to be told to let go of it)
                        vehicle = null
                        explorer.back()
                        lineCamera.keep(explorer)
                    }
                    frame.onFollows(who)
                }

                override fun onHeld(now: MapHeld) {
                    if (!released) transit.held(now, frame)
                }

                override fun onState(state: MapState, error: String?) {
                    if (released) return
                    error?.let { Log.w("map", "the engine cannot draw: $it") }
                    if (state >= MapState.DRAWS && state <= MapState.HELD_UP) surface.background = null
                    readiness.engine(state)
                    removeCallbacks(late)
                    if (state == MapState.HELD_UP) postDelayed(late, PATIENCE_MS)
                }

                override fun onStep() {
                    frameRate?.stepped()
                }

                override fun onVehicles() {
                    if (released) return
                    vehicles.changed()
                    reader.changesSoon()
                }

                override fun onAsked(answered: Boolean) {
                    if (!released) frame.onAsked(answered)
                }
            },
            rides,
            { Follow.kante().vehicles(it) },
        )
    /** The one place the engine is seen. */
    private val surface = SurfaceView(context)

    private val onSurface = SurfaceHost(engine)

    private fun look(now: MapNow) {
        val before = seen
        seen = now
        if (before == null) {
            // (what was asked for before the engine had a size)
            applyCamera()
            updateLineCamera()
            idle()
        } else if (before.look == now.look && before.covered.contentEquals(now.covered)) return
        positionPopup()
        // (it may not come to rest for as long as it goes along with somebody)
        if (follows != MapFollows.NOBODY && SystemClock.elapsedRealtime() - idledAt > ALONG_MS) idle()
    }

    /** The camera begins to move, whoever moves it, or it has come to rest: once each, not for every frame between. */
    private fun cameraMoves(moving: Boolean) {
        frameRate?.busy()
        if (!moving) idle()
    }

    private val frameRate = MapFrameRate.of(surface)
    private val traveller = TravellerOnMap({ engine.update(FOLLOW, it) })
    private val vehicles = VehiclesOnMap(context, { engine.update("live", it) }, engine::read, engine::near, Follow.own) {
            traveller.hasRide = it
        }
    private val transit = TransitLayer(context, scope, engine::update, ::picked)
    private val reader =
        MarkReader(
            context,
            shown = { then ->
                engine.read("transit") { marks ->
                    engine.read(VEHICLES) { all -> then(if (released) null else spoken(marks, all, frame.words)) }
                }
            },
            opens = { it.has(HEADSIGN) || transit.opens(it, frame) },
            open = {
                if (it.has(HEADSIGN)) openVehicle(it.getString("id"))
                it.has(HEADSIGN) || transit.open(it, frame)
            },
        )
    private val levels = Levels(engine::update) { state -> if (!released) frame.onLevels(state) }
    private val told = HashMap<String, String>()
    private val shapeKeys = mutableMapOf<String, Any>()
    private val shapeJobs = mutableMapOf<String, Job>()
    private val shapes = mutableMapOf<String, Shapes>()
    private var hiking = false
    private var lastViewport: Pair<BBox, Double>? = null

    init {
        engine.update("viewport", "[null,$rotates]")
        engine.cover(edges)
        engine.update("land", "true")
        if (camera.look.pitch > FLAT) engine.tilt(true)
        surface.holder.addCallback(onSurface)
        surface.setBackgroundColor(emptyColor())
        engine.watch(Levels.STATE) { if (!released) levels.told(it) }
        for (view in listOf(surface, reader)) addView(
            view,
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT),
        )
        context.applicationContext.registerComponentCallbacks(this)
        Follow.own.onMap = rides
    }

    private fun emptyColor() = if (frame.dark) 0xff151920.toInt() else 0xffeef1f2.toInt()

    fun bind(next: Lifecycle, data: MapFrame, mapLabel: String) {
        if (released) return
        if (surface.contentDescription != mapLabel) surface.contentDescription = mapLabel
        val returning = data.foreground && !frame.foreground
        val changedLine = frame.overlay?.session != data.overlay?.session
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
        transit.bind(data)
        avoidControls()
        tellCovered()
        vehicles.bind(data)
        traveller.bind(data)
        levels.follow(data.follow)
        engine.show(data.theme.styleName)
        refreshGeometry(data)
        tellScenery()
        tellAlong(data)
        applyCamera()
        tellChosen()
        updateLineCamera(changedLine)
        reader.changesSoon()
    }

    fun updateHeading(heading: Float?) {
        if (released || !frame.foreground || frame.covered) return
        tellCompass(heading)
        traveller.turn(frame.course ?: heading)
    }

    /** What the camera has to know of whom it goes along with. How it does that, and until when, the engine decides. */
    private fun tellAlong(data: MapFrame) {
        val explorer = data.explorer
        val overlay = data.overlay?.takeIf { it.following && it.session == explorer?.session }
        val followed = overlay?.key?.let { overlay.session to it.id }
        if (explorer?.following != true) {
            if (vehicle != null) engine.goAlong(MapAlong.NOBODY)
            vehicle = null
        } else if (followed != null) {
            // (coupled on to another trip it is the same vehicle: the map stays as near as it is)
            if (followed != vehicle) engine.goAlong(followed.second, near = followed.first != vehicle?.first)
            vehicle = followed
            val at = overlay.at?.takeIf { it.usable() }
            engine.tellAlong("at", JSONObject().put("at", at?.place() ?: JSONObject.NULL).toString())
        }
        val here =
            data.userLocation
                ?.takeIf { it.usable() }
                ?.let {
                    JSONObject()
                        .put("at", it.place())
                        .put("acc", data.accuracy?.toDouble())
                        .put("speed", data.speed?.toDouble())
                }
        engine.tellAlong("here", here)
        tellCompass(data.heading)
        // (while they look at another part of it nothing is said of where they are)
        if (data.follow == null) engine.tellAlong("trip", null)
        else data.follow.lead?.let { engine.tellAlong("trip", it) }
        if (isResumed) return
        // A map that was made anew goes on as the one before it.
        isResumed = true
        when (data.follows) {
            MapFollows.HERE -> engine.goAlong(MapAlong.HERE)
            MapFollows.FACING -> engine.goAlong(MapAlong.FACING)
            MapFollows.AWAY -> engine.goAlong(MapAlong.NOBODY)
            else -> Unit
        }
    }

    private fun tellCompass(heading: Float?) {
        val degrees = heading?.takeIf { it.isFinite() }?.let { (it * 2).roundToInt() / 2.0 }
        engine.tellAlong("compass", degrees?.let { JSONObject().put("deg", it).put("spread", frame.headingSpread) })
    }

    private fun Coord.place() = JSONArray().put(lat).put(lon)

    /** What stands on the land. */
    private fun tellScenery() {
        val much = if (lowMemoryDevice) LITTLE else 1.0
        // (riding along, all of it flies past)
        val lean = savesData || lowMemoryDevice || frame.overlay?.key != null
        fun what(name: String, isThere: Boolean) = JSONObject().put(name, isThere).put("much", much).put("lean", lean)
        send("scenery", what("houses", frame.buildings))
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

    /** The sheet or the planner has another height: where the map was sent, and what is chosen, stays above that. */
    private fun tellCovered() {
        val now = frame.edges()
        if (now.contentEquals(edges)) return
        edges = now
        engine.cover(now)
    }

    private fun tellChosen() {
        val now = frame.selectedPlace?.takeIf { it.hasPos() && it.pos.usable() }
        if (now?.id == chosen?.id && now?.pos == chosen?.pos) return
        engine.choose(now?.pos, isNew = now != null && (now.id != chosen?.id || now.id.isEmpty()))
        chosen = now
    }

    private fun keepManualView() {
        isNew = false
        camera.keepManualView()
    }

    private fun applyCamera() {
        val now = seen ?: return
        val command = frame.camera ?: return
        if (!started || released || width <= 0 || height <= 0) return
        val emptyMainMap = isEmptyMainMap(frame)
        if (shouldClearRouteFitBounds(frame, emptyMainMap)) camera.clearRouteFitBounds()
        val vehicleActive = frame.explorer?.active == true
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
        val again = !camera.pending(command)
        val fittingAnew = isNew && camera.hasAutoFit() && command.fit && !vehicleActive && frame.follow == null
        if (again && !releasingRouteFit && !fittingAnew) return
        command.along?.let {
            engine.goAlong(it)
            return sent(command)
        }
        val bounds = Bounds()
        var routeFit = false
        val room = fitRoom(rtl = layoutDirection == LAYOUT_DIRECTION_RTL, credit = frame.creditSize.height / dp)
        if (releasingRouteFit && savedRoute != null) {
            bounds.add(savedRoute)
        } else if (command.searchPoints.isNotEmpty()) {
            if (!now.misses(command.searchPoints, DoubleArray(4) { edges[it] + room[it] })) {
                sent(command)
                return
            }
            command.searchPoints.forEach { bounds.add(it) }
        } else if (command.fit) {
            if (shapeJobs.isNotEmpty()) return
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
        if (frame.explorer?.following == true && (command.fit || command.target != null)) frame.explorer?.close()
        if (command.fit && bounds.empty) return
        sent(command, routeBounds = if (routeFit) bounds else null, trackFit = !releasingRouteFit)
        val asked = if (again && !releasingRouteFit) command.copy(animate = false) else command
        engine.go(asked, bounds, room, now.tilted)
    }

    private fun sent(command: MapCamera, routeBounds: Bounds? = null, trackFit: Boolean = true) {
        isNew = false
        camera.record(command, routeBounds, trackFit)
    }

    private val lineTick =
        object : Runnable {
            override fun run() {
                lineTickPending = false
                val now = seen ?: return
                if (released || !resumed || width <= 0 || height <= 0) return
                val wait = lineCamera.step(engine, now, frame) ?: return
                lineTickPending = postDelayed(this, wait)
            }
        }

    private fun updateLineCamera(immediate: Boolean = false) {
        if (immediate && lineTickPending) {
            removeCallbacks(lineTick)
            lineTickPending = false
        }
        if (frame.explorer?.active == true) keepManualView()
        if (released || !resumed || lineTickPending || frame.explorer?.line == null) return
        lineTickPending = post(lineTick)
    }

    private fun idle() {
        val now = seen ?: return
        if (released || !started || width <= 0 || height <= 0) return
        idledAt = SystemClock.elapsedRealtime()
        positionPopup(dismissOutside = true)
        camera.save(now.look)
        val box = now.box
        val centre = now.centre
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
                val told = suspendCancellableCoroutine {
                    engine.read("hill") { said -> if (it.isActive) it.resume(said) }
                }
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
        if (!released) levels.expand(!levels.isExpanded)
    }

    fun closeLevelsExpanded() {
        if (!released) levels.expand(false)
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
                vehicle = { exact -> selectVehicle(at, exact) },
                sign = { selectSign(at) },
                zoom = {
                    keepManualView()
                    frame.onGesture()
                    engine.zoom(1.0, at.x, at.y, 0.35)
                },
            )
            .also { if (it) positionPopup() }

    private fun selectVehicle(at: PointF, exact: Boolean): Boolean {
        val nearest = picked(VEHICLES, at.x, at.y)?.let { JSONArray(it).optJSONObject(0) } ?: return false
        if (exact && nearest.getDouble("distance") > 0) return false
        openVehicle(nearest.getString("id"))
        return true
    }

    private fun openVehicle(id: String) = engine.read("vehicles.$id") { said ->
        if (!released && said != null) frame.onVehicle(VehiclesOnMap.known(said).vehicle)
    }

    private fun selectSign(at: PointF): Boolean {
        val point = seen?.place(at.x, at.y) ?: return false
        val (station, ref) = picked(Levels.SIGNS, at.x, at.y)?.let { levels.platform(it, point) } ?: return false
        frame.onPlatform(station, ref)
        return true
    }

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
                    if (levels.isExpanded) levels.expand(false) else seen?.place(e.x, e.y)?.let(frame.onTap)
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
        if (x < 0) engine.shows(channel) else picked[channel]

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
        val isFirst = ev.actionMasked == MotionEvent.ACTION_DOWN
        if (isFirst) pin = transit.grip(PointF(ev.x, ev.y))
        engine.onTouchEvent(ev)
        val held = pin
        if (held == null) taps.onTouchEvent(ev) else if (isFirst) engine.grip(held)
        return true
    }

    /**
     * Where the pin stands that the finger came down on, if it can be moved: it is that which moves, and not the map.
     */
    private var pin: Coord? = null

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
                updateLineCamera()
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
        vehicles.savesData = savesData
        tellScenery()
        applyCamera()
        idle()
    }

    private fun resumeMap() {
        if (released || resumed || !frame.foreground) return
        resumed = true
        engine.running(true)
        vehicles.isRunning = true
        traveller.isRunning = true
        updateLineCamera()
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
            engine.trim()
        }
    }

    private fun pauseMap() {
        if (!resumed) return
        // A full-screen panel may remove the view midway through a gesture, before idle.
        if (width > 0 && height > 0) seen?.let { camera.save(it.look) }
        removeCallbacks(lineTick)
        lineTickPending = false
        resumed = false
        vehicles.isRunning = false
        traveller.isRunning = false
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
        lifecycle?.removeObserver(this)
        lifecycle = null
        context.applicationContext.unregisterComponentCallbacks(this)
        scope.cancel()
        stopMap()
        traveller.release()
        if (Follow.own.onMap === rides) Follow.own.onMap = null
        surface.holder.removeCallback(onSurface)
        // (its surface goes with this view)
        engine.hide()
        engine.close()
    }

    private companion object {
        const val FOLLOW = "follow"
        const val VEHICLES = "vehicles"
        val PICKED = listOf("transit", VEHICLES, Levels.SIGNS)
        /** The share of the houses that a phone with little memory draws. */
        const val LITTLE = 0.5
        /** So long files may not come before the map says so. */
        const val PATIENCE_MS = 6_000L
        const val HILL_MS = 400L
        /** So often what is seen is told while the map goes along with somebody. */
        const val ALONG_MS = 1_500L
    }
}
