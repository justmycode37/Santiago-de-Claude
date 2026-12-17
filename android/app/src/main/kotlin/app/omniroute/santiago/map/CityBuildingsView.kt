package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.app.ActivityManager
import android.content.Context
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Choreographer
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import app.omniroute.santiago.terrain.BuildingSource
import app.omniroute.santiago.terrain.TerrainNet
import app.omniroute.santiago.terrain.WorldFrame
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.MultiPoint
import org.maplibre.geojson.Point
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

private const val TAG = "CityBuildings"

/**
 * swissBUILDINGS3D, detailed, on the ordinary tilted map (docs/map-terrain.md, "Buildings in 3D"): the web app's
 * buildings layer (src/app/buildings.ts) for MapLibre Native, which has no custom layers for Kotlin. A transparent GL
 * surface of its own over MapLibre's, under the stations, vehicles and every other view, drawn with exactly MapLibre's
 * camera (DetailedView) on a GL thread of its own. The surface exists only while the map is tilted and close enough
 * for buildings to stand, so a flat map costs nothing.
 *
 * Wiring (MapSurface): add it right after the MapView, before the stations and markers, MATCH_PARENT; set [map] in
 * connect(); call [bind] from bind(), [onCameraMove] from the camera move listener, [onCameraIdle] from idle(),
 * [setLines] where the route's and trails' GeoJSON is handed to MapLibre, [setStations] from onStations, [resume],
 * [pause], [trim] and [release] with the map's own. Use [extrusionFilter] for the block extrusions' filter, applied
 * again when [onExtrusionsChanged] fires; if [onUnsupported] fires the view stays empty and the blocks stay as today.
 */
internal class CityBuildingsView(
    context: Context,
    /** A TextureView host (for a map in texture mode); default a SurfaceView layered just above MapLibre's surface. */
    private val textureHost: Boolean = false,
) : FrameLayout(context) {
    var map: MapLibreMap? = null
    /** This GPU cannot draw the buildings (told once, on the main thread): keep the block extrusions. */
    var onUnsupported: (() -> Unit)? = null
    /** [extrusionFilter] changed: set the block extrusions' filter again (main thread, never during a gesture). */
    var onExtrusionsChanged: (() -> Unit)? = null
    /** Changes whenever [extrusionFilter] would give another filter. */
    var extrusionVersion = 0
        private set
    var supported = true
        private set

    private val density = resources.displayMetrics.density
    private val lowRam = context.getSystemService(ActivityManager::class.java)?.isLowRamDevice == true
    private val shared = CityShared().also { it.lowMemory = lowRam }
    private val main = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val meshScope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(2))
    // Made on first need: a map never tilted opens no cache and starts no thread.
    private val sourceLazy: Lazy<BuildingSource> = lazy {
        val net = TerrainNet(context.applicationContext.cacheDir, if (lowRam) 16L shl 20 else 48L shl 20)
        BuildingSource(io, net::fetchBuildings, FRAME, { shared.lowMemory }, { requestRender() },
            cpuContext = Dispatchers.Default, onPressure = { main.post { trim() } })
    }
    private val source: BuildingSource get() = sourceLazy.value
    private val renderer: CityBuildingsRenderer = CityBuildingsRenderer(shared, { source }, FRAME, meshScope, { requestRender() }, {
        main.post { holeChanged() }
    })
    private val glLazy: Lazy<CityGlThread> = lazy { CityGlThread(renderer, shared, msaa = !lowRam) { main.post { unsupported() } } }
    private val gl: CityGlThread get() = glLazy.value
    private fun requestRender() { if (glLazy.isInitialized()) gl.requestRender() }
    private fun idleSource() { if (sourceLazy.isInitialized()) source.idle() }
    private var host: View? = null
    private var hostShown = false
    private var resumed = false
    private var released = false
    private var moving = false
    private var lines = HashMap<String, String?>()
    private var linesJob: Job? = null
    private var stationMeshes: List<StationMesh> = emptyList()
    private var stationsJob: Job? = null
    private var appliedHole: CityHole? = null
    private var filterBase: Expression? = null
    private var filter: Expression? = null
    private var labelStyle: Style? = null
    private var labelIds = Triple(emptyArray<String>(), emptyArray<String>(), emptyArray<String>())
    /** The camera and style the names were last read for, and when: the same again soon after is not read twice. */
    private var labelKey: CityLabelKey? = null
    private var labelAt = 0L

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        isClickable = false
        isFocusable = false
    }

    /** The user's choice ([enabled]: Settings' 3D buildings), the map's look and the data saver (or a followed ride). */
    fun bind(enabled: Boolean, theme: BaseMap, saver: Boolean = false) {
        if (released) return
        val wasOn = shared.enabled
        shared.enabled = enabled && supported
        shared.theme = theme
        shared.saver = saver
        shared.animate = ValueAnimator.areAnimatorsEnabled()
        if (wasOn && !shared.enabled) {
            idleSource()
            shared.hole = null
            holeChanged()
        } else if (!wasOn && shared.enabled) {
            if (shared.camera == null) snapshot()
            holeChanged()
            if (resumed && !moving) {
                main.removeCallbacks(readLabels)
                main.postDelayed(readLabels, 160)
            }
        }
        updateHost()
        requestRender()
    }

    /** Every camera change (gesture or animation): the GL thread draws the same camera MapLibre is drawing. */
    fun onCameraMove() {
        if (released) return
        // (a gesture starts: a read of the names still waiting would stall its first frames on this thread)
        if (!moving) main.removeCallbacks(readLabels)
        moving = true
        snapshot()
    }

    /** The camera rests: the names MapLibre placed are read, and the extrusions step aside for what stands. */
    fun onCameraIdle() {
        if (released) return
        moving = false
        snapshot()
        holeChanged()
        main.removeCallbacks(readLabels)
        main.postDelayed(readLabels, 160)
    }

    /** The GeoJSON MapSurface gives a source (its route or trails; null when emptied): kept out of the buildings' way. */
    fun setLines(name: String, geojson: String?) {
        if (released || lines[name] == geojson) return
        if (geojson == null) lines.remove(name) else lines[name] = geojson
        val all = lines.values.toList()
        linesJob?.cancel()
        linesJob = scope.launch {
            val parsed = withContext(Dispatchers.Default) { all.flatMap { CityRoute.parse(it) } }
            shared.route = parsed
            shared.routeVersion.incrementAndGet()
            requestRender()
        }
    }

    /** The glass stations drawn (StationLayer): the detailed buildings under their footprints are left out. */
    fun setStations(meshes: List<StationMesh>) {
        if (released) return
        val snap = if (meshes.isEmpty()) emptyList() else meshes.toList()
        if (sameStations(snap, stationMeshes)) return
        stationMeshes = snap
        stationsJob?.cancel()
        stationsJob = null
        if (snap.isEmpty()) {
            val hadGlass = !shared.glass.footprints.isEmpty
            shared.glass = GlassSnapshot(shared.stationsVersion.incrementAndGet(), GlassFootprints.EMPTY)
            if (hadGlass) requestRender()
            return
        }
        val version = shared.stationsVersion.incrementAndGet()
        stationsJob = scope.launch {
            val built = withContext(Dispatchers.Default) {
                GlassFootprints.of(snap) { ensureActive() }
            }
            if (released || !sameStations(snap, stationMeshes)) return@launch
            shared.glass = GlassSnapshot(version, built)
            requestRender()
        }
    }

    private fun sameStations(a: List<StationMesh>, b: List<StationMesh>): Boolean {
        if (a.size != b.size) return false
        for (i in a.indices) if (a[i] !== b[i]) return false
        return true
    }

    /**
     * The block extrusions' filter: [base] where no detailed building stands, the same object until
     * [extrusionVersion] changes.
     */
    fun extrusionFilter(base: Expression): Expression {
        val hole = appliedHole ?: return base
        if (filterBase === base) filter?.let { return it }
        val parts = ArrayList<Expression>()
        parts.add(base)
        for ((points, reach) in hole.groups) {
            val list = ArrayList<Point>(points.size / 2)
            for (k in 0 until points.size / 2) list.add(Point.fromLngLat(points[2 * k], points[2 * k + 1]))
            parts.add(Expression.gt(Expression.distance(MultiPoint.fromLngLats(list)), reach))
        }
        return Expression.all(*parts.toTypedArray()).also { filterBase = base; filter = it }
    }

    fun resume() {
        if (released || resumed) return
        resumed = true
        shared.paused = false
        shared.animate = ValueAnimator.areAnimatorsEnabled()
        snapshot()
        updateHost()
        holeChanged()
        if (shared.enabled && !moving) {
            main.removeCallbacks(readLabels)
            main.postDelayed(readLabels, 160)
        }
    }

    fun pause() {
        if (!resumed) return
        resumed = false
        moving = false
        shared.paused = true
        idleSource()
        main.removeCallbacks(readLabels)
    }

    /** Memory is short: fewer cells from now on, and what is not drawn goes. */
    fun trim() {
        if (released) return
        shared.lowMemory = true
        if (sourceLazy.isInitialized()) source.trim()
        if (glLazy.isInitialized()) gl.trim()
    }

    fun release() {
        if (released) return
        released = true
        resumed = false
        moving = false
        shared.paused = true
        shared.enabled = false
        stationsJob?.cancel()
        stationsJob = null
        stationMeshes = emptyList()
        linesJob?.cancel()
        linesJob = null
        main.removeCallbacksAndMessages(null)
        scope.cancel()
        meshScope.cancel()
        if (glLazy.isInitialized()) gl.quit()
        if (sourceLazy.isInitialized()) source.close()
        io.cancel()
        map = null
        host?.let { removeView(it) }
        host = null
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (w > 0 && h > 0) post { snapshot() }
    }

    private fun snapshot() {
        val m = map ?: return
        if (width <= 0 || height <= 0) return
        val cam = m.cameraPosition
        val target = cam.target ?: return
        val p = m.projection.toScreenLocation(target)
        val camera = CityCamera(width, height, density.toDouble(), target.longitude, target.latitude, cam.zoom,
            cam.bearing, cam.tilt, cam.fov, p.x.toDouble(), p.y.toDouble())
        shared.camera = camera
        updateHost(camera)
        requestRender()
    }

    /** The GL surface exists while buildings could stand: shown at once, gone 2 s after they no longer can. */
    private fun updateHost(camera: CityCamera? = shared.camera) {
        val need = !released && resumed && supported && shared.enabled && camera != null &&
            DetailedRules.visibility(camera.zoom, camera.tilt) > 0f
        if (need) {
            main.removeCallbacks(hideHost)
            if (!hostShown) showHost()
        } else if (hostShown) {
            main.removeCallbacks(hideHost)
            main.postDelayed(hideHost, 2000)
        }
    }

    private val hideHost = Runnable {
        if (!hostShown) return@Runnable
        hostShown = false
        host?.visibility = GONE
        if (shared.labels.isNotEmpty() || shared.labelLines.isNotEmpty()) {
            shared.labels = emptyList(); shared.labelLines = emptyList(); shared.labelsVersion.incrementAndGet()
        }
        labelKey = null
    }

    private fun showHost() {
        hostShown = true
        val existing = host
        if (existing != null) { existing.visibility = VISIBLE; return }
        val v: View = if (textureHost) TextureView(context).apply {
            isOpaque = false
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(s: SurfaceTexture, w: Int, h: Int) = gl.attach(s, w, h)
                override fun onSurfaceTextureSizeChanged(s: SurfaceTexture, w: Int, h: Int) = gl.resize(w, h)
                override fun onSurfaceTextureDestroyed(s: SurfaceTexture): Boolean { gl.detach(); return true }
                override fun onSurfaceTextureUpdated(s: SurfaceTexture) = Unit
            }
        } else SurfaceView(context).apply {
            // Above MapLibre's surface (a SurfaceView behind the window), below every view of the window.
            setZOrderMediaOverlay(true)
            holder.setFormat(PixelFormat.TRANSLUCENT)
            holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(h: SurfaceHolder) = Unit
                override fun surfaceChanged(h: SurfaceHolder, format: Int, w: Int, hh: Int) = gl.attach(h.surface, w, hh)
                override fun surfaceDestroyed(h: SurfaceHolder) = gl.detach()
            })
        }
        v.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        host = v
        addView(v, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    private fun unsupported() {
        if (!supported) return
        supported = false
        shared.enabled = false
        idleSource()
        main.removeCallbacks(hideHost)
        hostShown = false
        host?.visibility = GONE
        if (appliedHole != null) { appliedHole = null; filter = null; extrusionVersion++; onExtrusionsChanged?.invoke() }
        onUnsupported?.invoke()
    }

    /** The detailed buildings standing changed: the extrusions follow, but only while the map rests. */
    private fun holeChanged() {
        if (released || moving) return
        val hole = if (shared.enabled) shared.hole else null
        if (hole == appliedHole) return
        appliedHole = hole
        filter = null; filterBase = null
        extrusionVersion++
        onExtrusionsChanged?.invoke()
    }

    /** The names (and dots) MapLibre placed on the screen, as soft boxes the buildings leave readable. */
    private val readLabels = Runnable {
        val m = map
        val style = m?.style
        if (m == null || style == null || !style.isFullyLoaded || !hostShown || moving || width <= 0 || height <= 0) return@Runnable
        val cam = m.cameraPosition
        val target = cam.target ?: return@Runnable
        // (nothing stands at this zoom and tilt: no names to keep clear, and no query)
        if (DetailedRules.visibility(cam.zoom, cam.tilt) <= 0f) return@Runnable
        val key = CityLabelKey(target.longitude, target.latitude, cam.zoom, cam.bearing, cam.tilt, width, height, style)
        val now = SystemClock.uptimeMillis()
        if (key == labelKey && now - labelAt < LABEL_REUSE_MS) return@Runnable
        labelKey = key; labelAt = now
        if (labelStyle !== style) {
            labelStyle = style
            val symbols = style.layers.filterIsInstance<SymbolLayer>()
                .filter { it.visibility.value != Property.NONE && it.id != "walk-arrows" }.map { it.id }
            val left = symbols.filter { it in ANCHOR_LEFT }
            val dots = style.layers.filterIsInstance<CircleLayer>().map { it.id }.filter { it in DOTS }
            labelIds = Triple(symbols.filter { it !in ANCHOR_LEFT }.toTypedArray(), left.toTypedArray(), dots.toTypedArray())
        }
        val rect = RectF(0f, 0f, width.toFloat(), height.toFloat())
        val out = ArrayList<CityLabel>()
        val named = CityNamedLines()
        fun add(ids: Array<String>, anchorLeft: Boolean, dot: Boolean) {
            if (ids.isEmpty() || out.size >= CityLabels.MAX) return
            val features = try { m.queryRenderedFeatures(rect, *ids) } catch (e: RuntimeException) { Log.w(TAG, "Labels", e); return }
            for (f in features) {
                if (out.size >= CityLabels.MAX) break
                when (val g = f.geometry()) {
                    is Point -> {
                        val subclass = if (dot || anchorLeft) null else f.getProperty("subclass")
                            ?.takeIf { it.isJsonPrimitive }?.asString
                        out.add(CityLabels.box(g.longitude(), g.latitude(), if (dot) null else text(f),
                            density, anchorLeft, dot, subclass, cam.zoom))
                    }
                    // (a street's or a river's name along it: where on the line MapLibre does not say, so the line)
                    is LineString -> if (!dot && text(f) != null) named.add(g.coordinates())
                    is MultiLineString -> if (!dot && text(f) != null) for (l in g.coordinates()) named.add(l)
                    else -> Unit
                }
            }
        }
        add(labelIds.second, true, false)
        add(labelIds.first, false, false)
        add(labelIds.third, false, true)
        shared.labels = out
        shared.labelLines = named.lines
        shared.labelsVersion.incrementAndGet()
        requestRender()
    }

    private fun text(f: Feature): String? {
        for (k in TEXT_KEYS) {
            if (!f.hasProperty(k)) continue
            val s = runCatching { f.getStringProperty(k) }.getOrNull()
            if (!s.isNullOrBlank()) return s
        }
        return null
    }

    private companion object {
        /** The buildings' decoded points are kept in this frame's metres (Switzerland's middle; doubles, so exact). */
        val FRAME = WorldFrame(46.8, 8.23)
        val ANCHOR_LEFT = setOf("route-platform")
        val DOTS = setOf("route-stops", "place-dot", "board-platform", "route-door")
        val TEXT_KEYS = listOf("name:latin", "name", "label", "ref", "rank")
        /** A read of the names for the very camera of the last one is skipped this long after it (ms). */
        const val LABEL_REUSE_MS = 1500L
    }
}

/** What a read of the names depends on: the camera, the view's size and the style (by identity). */
private data class CityLabelKey(
    val lon: Double, val lat: Double, val zoom: Double, val bearing: Double, val tilt: Double,
    val width: Int, val height: Int, val style: Style,
)

/**
 * The GL thread: an EGL context of its own (kept while the surface comes and goes, on a 1 × 1 pbuffer), frames on the
 * vsync (Choreographer) only when asked for, and as long as something rises or uploads.
 */
private class CityGlThread(
    private val renderer: CityBuildingsRenderer,
    private val shared: CityShared,
    private val msaa: Boolean,
    private val onUnsupported: () -> Unit,
) {
    private val thread = HandlerThread("CityBuildings-GL").apply { start() }
    private val handler = Handler(thread.looper)
    private val pending = AtomicBoolean(false)
    private val egl = CityEgl()
    private var choreographer: Choreographer? = null
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var target: Any? = null
    private var width = 0
    private var height = 0
    private var ready = false
    private var dead = false
    private var cleared = false
    /** Window surfaces made again in a row after a failed swap (none from the next attach). */
    private var surfaceRetries = 0
    @Volatile private var quitting = false

    private val frame = Choreographer.FrameCallback {
        pending.set(false)
        draw()
    }

    fun requestRender() {
        if (quitting || !pending.compareAndSet(false, true)) return
        handler.post {
            val c = choreographer ?: Choreographer.getInstance().also { choreographer = it }
            c.postFrameCallback(frame)
        }
    }

    fun attach(surface: Any, w: Int, h: Int) {
        handler.post {
            if (dead) return@post
            if (target !== surface) dropWindow()
            target = surface; width = w; height = h
            surfaceRetries = 0
            if (!ready) { start(surface); return@post }
            if (window == EGL14.EGL_NO_SURFACE) {
                window = egl.window(surface)
                cleared = false
            }
        }
        requestRender()
    }

    fun resize(w: Int, h: Int) {
        handler.post { width = w; height = h }
        requestRender()
    }

    /** The surface goes: its EGL surface is let go before this returns (as SurfaceHolder requires). */
    fun detach() {
        val done = CountDownLatch(1)
        if (!handler.post { dropWindow(); target = null; done.countDown() }) return
        done.await(500, TimeUnit.MILLISECONDS)
    }

    fun trim() {
        handler.post { if (ready && egl.current(window)) renderer.trim() }
    }

    fun quit() {
        quitting = true
        handler.post {
            choreographer?.removeFrameCallback(frame)
            if (ready && egl.current(window)) renderer.release()
            dropWindow()
            egl.release()
            ready = false
            thread.quitSafely()
        }
    }

    /** A context, the window surface for [surface] current on it, and the programs; false (and told) if not to be had. */
    private fun start(surface: Any): Boolean {
        if (!egl.start(msaa)) { fail("EGL: no context"); return false }
        window = egl.window(surface)
        cleared = false
        if (window == EGL14.EGL_NO_SURFACE || !egl.current(window)) {
            // (a surface on its way out is no reason to give up on the GPU: the programs on the pbuffer, the window
            // made again at the next attach)
            dropWindow()
            if (!egl.current(EGL14.EGL_NO_SURFACE)) { fail("EGL: no surface to start on"); return false }
        }
        val caps = egl.caps()
        if (!renderer.init(caps)) { fail("GPU: derivatives ${caps.derivatives}, ES3 ${caps.es3}, highp ${caps.highp}"); return false }
        ready = true
        return true
    }

    private fun fail(why: String) {
        Log.w(TAG, "Detailed buildings off: $why")
        dead = true
        dropWindow()
        egl.release()
        onUnsupported()
    }

    private fun dropWindow() {
        if (window != EGL14.EGL_NO_SURFACE) {
            egl.current(EGL14.EGL_NO_SURFACE)
            egl.destroy(window)
            window = EGL14.EGL_NO_SURFACE
        }
    }

    private fun draw() {
        if (quitting || dead || !ready || window == EGL14.EGL_NO_SURFACE || shared.paused || width <= 0 || height <= 0) return
        if (!egl.current(window)) { failed(); return }
        val more = renderer.render(width, height)
        if (more == null && cleared) return // (already empty on the screen)
        cleared = more == null
        if (!egl.swap(window)) { failed(); return }
        surfaceRetries = 0
        if (more == true) requestRender()
    }

    /**
     * EGL refused a frame. A lost context: everything again. Otherwise the window surface went bad (it is being torn
     * down, or its window changed): only that surface is made again, a few times, and the context is kept.
     */
    private fun failed() {
        val error = EGL14.eglGetError()
        if (error == EGL14.EGL_CONTEXT_LOST) { recover(error); return }
        Log.w(TAG, "EGL error 0x${Integer.toHexString(error)} on the window: making it again")
        dropWindow()
        cleared = false
        val surface = target ?: return
        if (++surfaceRetries > 3) return // (until the next attach)
        window = egl.window(surface)
        if (window != EGL14.EGL_NO_SURFACE) requestRender()
    }

    /** A lost context: everything again, the decoded cells and meshes kept. */
    private fun recover(error: Int) {
        Log.w(TAG, "EGL error 0x${Integer.toHexString(error)}: starting again")
        val surface = target
        dropWindow()
        renderer.contextLost()
        egl.release()
        ready = false
        if (surface != null && start(surface)) requestRender()
    }
}

/** EGL14 for a translucent surface: RGBA 8888 with depth (24 bits, else 16), 4× MSAA where it can be had. */
private class CityEgl {
    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var config: EGLConfig? = null
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var pbuffer: EGLSurface = EGL14.EGL_NO_SURFACE
    private var bound: EGLSurface? = null

    fun start(msaa: Boolean): Boolean {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display == EGL14.EGL_NO_DISPLAY) return false
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) { display = EGL14.EGL_NO_DISPLAY; return false }
        val chosen = choose(msaa) ?: return false
        config = chosen
        context = EGL14.eglCreateContext(display, chosen, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        if (context == EGL14.EGL_NO_CONTEXT) return false
        pbuffer = EGL14.eglCreatePbufferSurface(display, chosen, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
            ?: EGL14.EGL_NO_SURFACE
        bound = null
        return true
    }

    private fun choose(msaa: Boolean): EGLConfig? {
        val configs = arrayOfNulls<EGLConfig>(16)
        val count = IntArray(1)
        for (samples in if (msaa) intArrayOf(4, 0) else intArrayOf(0)) for (depth in intArrayOf(24, 16)) {
            for (surfaces in intArrayOf(EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT, EGL14.EGL_WINDOW_BIT)) {
                val attrs = ArrayList(listOf(
                    EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
                    EGL14.EGL_DEPTH_SIZE, depth, EGL14.EGL_STENCIL_SIZE, 0,
                    EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_SURFACE_TYPE, surfaces,
                ))
                if (samples > 0) attrs.addAll(listOf(EGL14.EGL_SAMPLE_BUFFERS, 1, EGL14.EGL_SAMPLES, samples))
                attrs.add(EGL14.EGL_NONE)
                if (!EGL14.eglChooseConfig(display, attrs.toIntArray(), 0, configs, 0, configs.size, count, 0)) continue
                for (i in 0 until count[0]) {
                    val c = configs[i] ?: continue
                    if (attr(c, EGL14.EGL_RED_SIZE) == 8 && attr(c, EGL14.EGL_GREEN_SIZE) == 8 &&
                        attr(c, EGL14.EGL_BLUE_SIZE) == 8 && attr(c, EGL14.EGL_ALPHA_SIZE) == 8) return c
                }
            }
        }
        return null
    }

    private fun attr(c: EGLConfig, name: Int): Int {
        val v = IntArray(1)
        return if (EGL14.eglGetConfigAttrib(display, c, name, v, 0)) v[0] else -1
    }

    fun window(surface: Any): EGLSurface =
        EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0) ?: EGL14.EGL_NO_SURFACE

    /** Makes [surface] current (no surface: the pbuffer, when there is one). */
    fun current(surface: EGLSurface): Boolean {
        if (context == EGL14.EGL_NO_CONTEXT) return false
        val s = if (surface == EGL14.EGL_NO_SURFACE) pbuffer else surface
        if (s == EGL14.EGL_NO_SURFACE) return false
        if (bound === s) return true
        val ok = EGL14.eglMakeCurrent(display, s, s, context)
        bound = if (ok) s else null
        return ok
    }

    fun swap(surface: EGLSurface) = EGL14.eglSwapBuffers(display, surface)

    fun destroy(surface: EGLSurface) {
        if (bound === surface) {
            // (onto the pbuffer, so the context and what it holds live on; without one, onto nothing)
            val ok = pbuffer != EGL14.EGL_NO_SURFACE && EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
            if (!ok) EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            bound = if (ok) pbuffer else null
        }
        EGL14.eglDestroySurface(display, surface)
    }

    fun caps(): CityGpuCaps {
        val extensions = GLES20.glGetString(GLES20.GL_EXTENSIONS).orEmpty()
        val version = GLES20.glGetString(GLES20.GL_VERSION).orEmpty()
        val es3 = Regex("""OpenGL ES (\d+)""").find(version)?.groupValues?.get(1)?.toIntOrNull()?.let { it >= 3 } == true
        val range = IntArray(2)
        val precision = IntArray(1)
        GLES20.glGetShaderPrecisionFormat(GLES20.GL_FRAGMENT_SHADER, GLES20.GL_HIGH_FLOAT, range, 0, precision, 0)
        return CityGpuCaps(es3, "GL_OES_standard_derivatives" in extensions, precision[0] > 0)
    }

    /** Lets go of this context's objects. The display stays initialized: it is the process's (MapLibre's too). */
    fun release() {
        if (display != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (pbuffer != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, pbuffer)
            if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            EGL14.eglReleaseThread()
        }
        display = EGL14.EGL_NO_DISPLAY
        context = EGL14.EGL_NO_CONTEXT
        pbuffer = EGL14.EGL_NO_SURFACE
        config = null
        bound = null
    }
}
