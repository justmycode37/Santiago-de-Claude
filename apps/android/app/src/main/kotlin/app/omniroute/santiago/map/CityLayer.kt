package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.app.ActivityManager
import android.content.Context
import android.opengl.EGL14
import android.opengl.GLES20
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import app.omniroute.santiago.map.levels.ActiveLevel
import app.omniroute.santiago.map.levels.LevelGlScene
import app.omniroute.santiago.map.levels.LevelShared
import app.omniroute.santiago.rendering.CityPrepareState
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.MapLayerFrame
import app.omniroute.santiago.rendering.MapLayerRenderer
import app.omniroute.santiago.rendering.MapLayerTarget
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.terrain.BuildingSource
import app.omniroute.santiago.terrain.TerrainNet
import app.omniroute.santiago.terrain.WorldFrame
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.geojson.MultiPolygon
import org.maplibre.geojson.Point
import org.maplibre.geojson.Polygon

private const val TAG = "CityLayer"

/**
 * Everything that stands on the tilted map, drawn inside MapLibre's own frame as one style layer: swissBUILDINGS3D in
 * detail (docs/map-terrain.md, "Buildings in 3D"; the web app's apps/web/src/app/buildings.ts), the glass stations and
 * the raised walk. MapLibre calls the layer while it draws the map, with the matrix of that very frame, so what stands
 * cannot lag behind the ground it stands on, and the map's names are drawn over it by the layers above.
 *
 * Wiring (MapSurface): [attach] the MapView once; set [map] in connect(); call [styleLoaded] for every style MapLibre
 * loads (a style owns its layers), [bind] from bind(), [onCameraIdle] from idle(), [setLines] where the trails' GeoJSON
 * is handed to MapLibre, [setRoute] when the engine has another journey, [setStations] from onStations, [resume],
 * [pause], [trim] and [release] with the map's own. Use [extrusionFilter] for the block extrusions' filter, applied
 * again when [onExtrusionsChanged] fires; if [onUnsupported] fires nothing detailed is drawn and the blocks stay as
 * they are.
 */
internal class CityLayer(context: Context) {
    var map: MapLibreMap? = null
        set(value) {
            field = value
            // (a gesture or an animation begins; MapSurface tells when it rests)
            value?.addOnCameraMoveStartedListener { moving = true }
            value?.addOnCameraIdleListener { onCameraIdle() }
        }

    /** This GPU cannot draw the buildings (told once, on the main thread): keep the block extrusions. */
    var onUnsupported: (() -> Unit)? = null
    /** [extrusionFilter] changed: set the block extrusions' filter again (main thread). */
    var onExtrusionsChanged: (() -> Unit)? = null
    /** Changes whenever [extrusionFilter] would give another filter. */
    var extrusionVersion = 0
        private set

    var supported = true
        private set

    /** The stations and walks to draw (StationLayer fills it in, then asks for [repaint]). */
    val stations = StationShared()
    /** The opened station level to draw as an open 3D pit inside the city layer. */
    val levels = LevelShared()
    /** With [onUnsupported]: nothing of the stations is drawn either, so none must count as shown. */
    var onStationsOff: (() -> Unit)? = null

    private val density = context.resources.displayMetrics.density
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
        BuildingSource(
            io,
            net::fetchBuildings,
            FRAME,
            { shared.lowMemory },
            { repaint() },
            cpuContext = Dispatchers.Default,
            onPressure = { main.post { trim() } },
        )
    }
    private val source: BuildingSource
        get() = sourceLazy.value

    private val renderer =
        CityBuildingsRenderer(shared, { source }, FRAME, meshScope, { repaint() }) {
            main.post { holeChanged() }
        }
    private val scene =
        CityScene(
            shared,
            renderer,
            StationScene(stations),
            LevelGlScene(levels),
            density,
            ::repaint,
            ::later,
            ::levelsReady,
        ) {
            main.post { unsupported() }
        }
    private val bridge = MapLayerBridge(scene) { main.post { unsupported() } }

    private fun idleSource() {
        if (sourceLazy.isInitialized()) source.idle()
    }

    private var mapView: MapView? = null
    private var resumed = false
    private var released = false
    private var moving = false
    private var lines = HashMap<String, String?>()
    private var route: List<DoubleArray> = emptyList()
    private var linesJob: Job? = null
    private var stationMeshes: List<StationMesh> = emptyList()
    private var levelCut: Pair<StationFrame, List<List<XY>>>? = null
    private var cutIsPit = false
    private var stationsJob: Job? = null
    private var appliedHole: CityHole? = null
    private var filterBase: Expression? = null
    private var filter: Expression? = null
    // Waiting for MapLibre to draw with the filter last set: until then the blocks of the hole before it may be hidden.
    private var awaiting = false
    private var sawPartial = false
    private val frameListener = MapView.OnDidFinishRenderingFrameListener { fully, _, _ -> frameFinished(fully) }
    private val quiet = Runnable { if (awaiting && !sawPartial) acknowledged() }
    private val applyHoleLater = Runnable { if (!released && (!moving || shared.urgent)) applyHole() }
    private val timeout = Runnable { if (awaiting) acknowledged() }
    private val repaintPending = AtomicBoolean()
    private val repaintNow = Runnable {
        repaintPending.set(false)
        if (resumed && !released) map?.triggerRepaint()
    }

    /** The MapView whose frames tell when a new filter has reached the screen. */
    fun attach(view: MapView) {
        mapView = view
    }

    /** The user's choice ([enabled]: Settings' 3D buildings) and the data saver (or a followed ride). */
    fun bind(enabled: Boolean, saver: Boolean = false) {
        if (released) return
        val wasOn = shared.enabled
        val on = enabled && supported
        val changed = wasOn != on || shared.saver != saver
        shared.enabled = on
        shared.saver = saver
        shared.animate = ValueAnimator.areAnimatorsEnabled()
        stations.animate = shared.animate
        levels.animate = shared.animate
        if (wasOn && !on) {
            idleSource()
            shared.hole = null
            holeChanged(now = true)
        } else if (!wasOn && on) {
            holeChanged()
        }
        if (changed) repaint()
    }

    /**
     * MapLibre has loaded [style], which looks like [theme]: the layer goes into it, and from its first frame the
     * buildings and stations wear this style's colours (not from when the choice was made, while the style before was
     * still on the screen).
     */
    fun styleLoaded(style: Style, theme: BaseMap) {
        if (released) return
        shared.theme = theme
        stations.dark = theme != BaseMap.DAY
        levels.theme = theme
        if (style.getLayer(LAYER) != null) return
        val layer = bridge.layer(LAYER)
        if (layer == null) {
            unsupported()
            return
        }
        try {
            val place =
                CityLayerPlace.of(
                    style.layers.map { l ->
                        CityLayerPlace.Entry(l.id, l is SymbolLayer) { l.visibility.value != Property.NONE }
                    },
                )
            when {
                place.above != null -> style.addLayerAbove(layer, place.above)
                place.below != null -> style.addLayerBelow(layer, place.below)
                else -> style.addLayer(layer)
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "The layer could not be added", e)
            unsupported()
        }
    }

    /** The camera rests: the extrusions step aside for what stands. */
    fun onCameraIdle() {
        if (released) return
        moving = false
        holeChanged()
    }

    /** The GeoJSON MapSurface gives a source (its trails; null when emptied): kept out of the buildings' way. */
    fun setLines(name: String, geojson: String?) {
        if (released || lines[name] == geojson) return
        if (geojson == null) lines.remove(name) else lines[name] = geojson
        refreshLines()
    }

    /** Where the journey lies open on the ground (longitude, latitude… of each line): the buildings let it be seen. */
    fun setRoute(open: List<DoubleArray>) {
        if (released || (open.isEmpty() && route.isEmpty())) return
        route = open
        refreshLines()
    }

    private fun refreshLines() {
        val all = lines.values.toList()
        val journey = route
        linesJob?.cancel()
        linesJob = scope.launch {
            val parsed = withContext(Dispatchers.Default) { journey + all.flatMap { CityRoute.parse(it) } }
            shared.route = parsed
            shared.routeVersion.incrementAndGet()
            repaint()
        }
    }

    /** The glass stations drawn (StationLayer): the detailed buildings under their footprints are left out. */
    fun setStations(meshes: List<StationMesh>) {
        if (released) return
        val snap = if (meshes.isEmpty()) emptyList() else meshes.toList()
        if (sameStations(snap, stationMeshes)) return
        stationMeshes = snap
        rebuildFootprints()
    }

    /** Updates the open station level (or null for "From above"), suppressing the glass shell and buildings over it. */
    fun setActiveLevel(active: ActiveLevel?) {
        if (released) return
        levels.active = active
        stations.hideKey = active?.scene?.key
        val nextCut = active?.let { it.scene.frame to it.floor.field.outlineRings }
        if (levelCut?.first !== nextCut?.first || levelCut?.second !== nextCut?.second) {
            levelCut = nextCut
            cutIsPit = active?.floor?.underground == true
            rebuildFootprints()
        }
        repaint()
    }

    private fun rebuildFootprints() {
        val snap = stationMeshes
        val cut = levelCut
        val isPit = cutIsPit
        stationsJob?.cancel()
        stationsJob = null
        if (snap.isEmpty() && cut == null) {
            val hadGlass = !shared.glass.footprints.isEmpty
            shared.glass = GlassSnapshot(shared.stationsVersion.incrementAndGet(), GlassFootprints.EMPTY)
            if (hadGlass) repaint()
            return
        }
        val version = shared.stationsVersion.incrementAndGet()
        stationsJob = scope.launch {
            val built =
                withContext(Dispatchers.Default) {
                    GlassFootprints.of(snap, cut, isPit) { ensureActive() }
                }
            if (released || !sameStations(snap, stationMeshes) || levelCut !== cut) return@launch
            shared.glass = GlassSnapshot(version, built)
            repaint()
        }
    }

    private fun sameStations(a: List<StationMesh>, b: List<StationMesh>): Boolean {
        if (a.size != b.size) return false
        for (i in a.indices) if (a[i] !== b[i]) return false
        return true
    }

    /**
     * The block extrusions' filter: [base] where no detailed building stands, the same object until [extrusionVersion]
     * changes.
     */
    fun extrusionFilter(base: Expression): Expression {
        val hole = appliedHole ?: return base
        if (filterBase === base)
            filter?.let {
                return it
            }
        val boxes = ArrayList<Polygon>(hole.boxes.size)
        for (b in hole.boxes) {
            boxes.add(
                Polygon.fromLngLats(
                    listOf(
                        listOf(
                            Point.fromLngLat(b[0], b[1]),
                            Point.fromLngLat(b[2], b[1]),
                            Point.fromLngLat(b[2], b[3]),
                            Point.fromLngLat(b[0], b[3]),
                            Point.fromLngLat(b[0], b[1]),
                        ),
                    ),
                ),
            )
        }
        // (a block that touches a box is 0 m from it)
        val outside = Expression.gt(Expression.distance(MultiPolygon.fromPolygons(boxes)), HOLE_CLEAR_M)
        return Expression.all(base, outside).also {
            filterBase = base
            filter = it
        }
    }

    /** Asks MapLibre for a frame (any thread); a map at rest draws none on its own. */
    fun repaint() {
        if (!released && repaintPending.compareAndSet(false, true)) main.post(repaintNow)
    }

    /** A frame in [ms], for the render thread to let go of what it no longer needs. */
    private fun later(ms: Long) {
        main.postDelayed({ repaint() }, ms)
    }

    fun resume() {
        if (released || resumed) return
        resumed = true
        shared.paused = false
        shared.animate = ValueAnimator.areAnimatorsEnabled()
        stations.animate = shared.animate
        levels.animate = shared.animate
        holeChanged()
        repaint()
    }

    fun pause() {
        if (!resumed) return
        resumed = false
        moving = false
        shared.paused = true
        idleSource()
    }

    /** Memory is short: fewer cells from now on, and what is not drawn goes. */
    fun trim() {
        if (released) return
        shared.lowMemory = true
        if (sourceLazy.isInitialized()) source.trim()
        scene.trim = true
        repaint()
    }

    fun release() {
        if (released) return
        released = true
        resumed = false
        moving = false
        shared.paused = true
        shared.enabled = false
        stations.enabled = false
        stations.hideKey = null
        stations.shown = emptyList()
        stations.walks = emptyList()
        levels.active = null
        levelCut = null
        stationsJob?.cancel()
        stationsJob = null
        stationMeshes = emptyList()
        linesJob?.cancel()
        linesJob = null
        main.removeCallbacksAndMessages(null)
        mapView?.removeOnDidFinishRenderingFrameListener(frameListener)
        mapView = null
        scope.cancel()
        meshScope.cancel()
        renderer.close()
        if (sourceLazy.isInitialized()) source.close()
        io.cancel()
        map = null
    }

    /** Whether an open station level is drawn here; otherwise the map shows its flat plan. */
    val drawsLevels: Boolean
        get() = supported && levelsUsable

    /** [drawsLevels] changed. */
    var onLevelsChanged: (() -> Unit)? = null
    private var levelsUsable = false

    /** Said on the render thread. */
    private fun levelsReady(usable: Boolean) {
        main.post {
            if (released || levelsUsable == usable) return@post
            levelsUsable = usable
            onLevelsChanged?.invoke()
        }
    }

    private fun unsupported() {
        if (!supported || released) return
        supported = false
        shared.enabled = false
        idleSource()
        shared.hole = null
        holeChanged(now = true)
        onLevelsChanged?.invoke()
        onStationsOff?.invoke()
        onUnsupported?.invoke()
    }

    /**
     * The detailed buildings standing changed: the extrusions follow while the map rests (a new filter lays the tiles'
     * buildings out again), or at once when blocks have to come back under buildings that are going
     * ([CityShared.urgent], [now]).
     */
    private fun holeChanged(now: Boolean = false) {
        if (released) return
        if (now || shared.urgent) {
            main.removeCallbacks(applyHoleLater)
            applyHole()
        } else if (!moving) {
            // Cells become whole one after another as they arrive: one new filter for the lot, not one each.
            main.removeCallbacks(applyHoleLater)
            main.postDelayed(applyHoleLater, HOLE_SETTLE_MS)
        }
    }

    private fun applyHole() {
        shared.urgent = false
        val hole = if (shared.enabled) shared.hole else null
        if (hole == appliedHole) return
        // Until MapLibre has drawn with the new filter, the blocks of the old hole may still be hidden and those of
        // the new one may be already: the buildings of both stay on the map.
        shared.hidden = shared.hidden + (hole?.cells ?: emptySet())
        appliedHole = hole
        filter = null
        filterBase = null
        extrusionVersion++
        onExtrusionsChanged?.invoke()
        awaiting = true
        sawPartial = false
        mapView?.let {
            it.removeOnDidFinishRenderingFrameListener(frameListener)
            it.addOnDidFinishRenderingFrameListener(frameListener)
        }
        main.removeCallbacks(quiet)
        main.postDelayed(quiet, ACK_QUIET_MS)
        main.removeCallbacks(timeout)
        main.postDelayed(timeout, ACK_TIMEOUT_MS)
    }

    /** MapLibre laying tiles out again draws partial frames; the first whole one after them shows the new filter. */
    private fun frameFinished(fully: Boolean) {
        if (!awaiting) return
        if (!fully) sawPartial = true else if (sawPartial) acknowledged()
    }

    private fun acknowledged() {
        awaiting = false
        main.removeCallbacks(quiet)
        main.removeCallbacks(timeout)
        mapView?.removeOnDidFinishRenderingFrameListener(frameListener)
        val cells = appliedHole?.cells ?: emptySet()
        if (shared.hidden != cells) {
            shared.hidden = cells
            // (the buildings whose blocks are back fade out over them)
            repaint()
        }
    }

    private companion object {
        const val LAYER = "santiago-city"
        /** The buildings' decoded points are kept in this frame's metres (Switzerland's middle; doubles, so exact). */
        val FRAME = WorldFrame(46.8, 8.23)
        /** A block stays when it is farther than this from every box of the hole (m). */
        const val HOLE_CLEAR_M = 0.05
        /** The hole has to stay unchanged this long before the extrusions' filter follows it. */
        const val HOLE_SETTLE_MS = 250L
        /** No partial frame this long after a filter was set: nothing had to be laid out again. */
        const val ACK_QUIET_MS = 550L
        /** A map that never finishes loading must not keep the old buildings for ever. */
        const val ACK_TIMEOUT_MS = 6_000L
    }
}

/** Where in a style's layers the city goes. Pure, for the tests. */
internal object CityLayerPlace {
    class Entry(val id: String, val symbol: Boolean, val visible: () -> Boolean)

    class Place(val above: String?, val below: String?)

    /** Where the engine's journey lies on what MapLibre has on the ground: the buildings are see-through over it. */
    const val ROUTE_TOP = EnginePictures.ROUTE

    /**
     * Over the route's lines and under every name. A style without them: over the block extrusions, else under the
     * first name that is shown (Satellite keeps the plain map's names, hidden, underneath its imagery), else on top.
     */
    fun of(layers: List<Entry>): Place {
        if (layers.any { it.id == ROUTE_TOP }) return Place(ROUTE_TOP, null)
        if (layers.any { it.id == BUILDINGS }) return Place(BUILDINGS, null)
        return Place(null, layers.firstOrNull { it.symbol && it.visible() }?.id)
    }
}

/**
 * The layer on MapLibre's render thread. Before MapLibre draws a frame the scene goes into a target of its own
 * (anti-aliased, with its own depth and stencil); at the layer's turn that picture is laid over the map as it is,
 * touching neither MapLibre's depth nor its stencil, so no later layer is clipped by a building.
 */
private class CityScene(
    private val shared: CityShared,
    private val buildings: CityBuildingsRenderer,
    private val stations: StationScene,
    private val levels: LevelGlScene,
    private val density: Float,
    private val repaint: () -> Unit,
    /** Asks for a frame in so many ms. */
    private val later: (Long) -> Unit,
    /** Whether station levels can be drawn: said with every context, and when that ends. */
    private val levelsReport: (Boolean) -> Unit,
    private val unsupported: () -> Unit,
) : MapLayerRenderer {
    private val state = CityPrepareState()
    private val target = MapLayerTarget()
    private val view = CityView()
    private val size = IntArray(2)
    private val viewportFallback = IntArray(4)
    private var buildingsReady = false
    private var stationsReady = false
    private var levelsReady = false
    private var pass = NONE
    private var lastDrawn = 0L
    private var letGoAsked = false
    /** Memory is short (any thread): the next frame frees what it does not draw. */
    @Volatile var trim = false

    override fun contextCreated() {
        target.contextCreated()
        buildingsReady = buildings.init()
        stationsReady = stations.init()
        levelsReady = levels.init()
        pass = NONE
        levelsReport(levelsReady && levels.usable)
        if (!buildingsReady) unsupported()
    }

    override fun prepare(frame: MapLayerFrame) {
        pass = scene(frame)
    }

    override fun render(frame: MapLayerFrame) {
        // (a MapLibre that gives no turn before its frame: the scene is drawn now, leaving its framebuffer for a while)
        val drawn = if (pass == NONE) scene(frame) else pass
        pass = NONE
        if (drawn != DRAWN) return
        // MapLibre's setDirtyState() skips viewport and its bind() trusts the cached size, so draw into and keep
        // the active GL viewport (eglQuerySurface can briefly differ during a resize).
        GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewportFallback, 0)
        if (viewportFallback[2] <= 0 || viewportFallback[3] <= 0) return
        try {
            target.composite(viewportFallback[2], viewportFallback[3])
        } finally {
            if (viewportFallback[0] != 0 || viewportFallback[1] != 0) {
                GLES20.glViewport(viewportFallback[0], viewportFallback[1], viewportFallback[2], viewportFallback[3])
            }
        }
    }

    /** Draws what stands into the target; [DRAWN] when there is a picture to lay over the map. */
    private fun scene(frame: MapLayerFrame): Int {
        if (shared.paused || !(buildingsReady || stationsReady || levelsReady)) return EMPTY
        view.set(
            frame.values,
            8,
            frame.longitude,
            frame.latitude,
            frame.zoom,
            frame.pitch,
            frame.height,
            frame.fieldOfView,
        )
        val now = SystemClock.uptimeMillis()
        if (trim) {
            trim = false
            buildings.trim()
            stations.trim()
            levels.trim()
            target.trim()
        }
        val cityOn = buildingsReady && buildings.wants(view)
        val city =
            if (cityOn) buildings.plan(view, now)
            else {
                if (buildingsReady) buildings.plan(view, now)
                false
            }
        val levelsOn = levelsReady && levels.plan(view, now)
        val stationsOn = stationsReady && stations.hasVisible(view, now)
        if (!city && !levelsOn && !stationsOn) {
            // Nothing on screen: no state is queried, no MSAA target is cleared or resolved, and it goes after a while.
            stations.pruneUnused()
            if (target.width != 0) {
                if (now - lastDrawn >= TARGET_IDLE_MS) {
                    target.trim()
                } else if (!letGoAsked) {
                    letGoAsked = true
                    later(TARGET_IDLE_MS)
                }
            }
            if (buildings.more || stations.more || levels.more) repaint()
            return EMPTY
        }
        if (!surface()) {
            if (buildings.more || stations.more || levels.more) repaint()
            return EMPTY
        }
        val hasMask = city && buildings.wantsMask()
        var drawn = false
        state.save(
            withBlend = hasMask || stationsOn || levelsOn,
            withStencil = stationsOn || levelsOn,
            withTexture = hasMask || stationsOn || levelsOn,
            withArrayBuffer = hasMask || stationsOn || levelsOn,
        )
        try {
            if (target.ensure(size[0], size[1], shared.lowMemory)) {
                val masked = hasMask && buildings.drawMask(view, density, size[0], size[1])
                val nearPx =
                    when {
                        city && levelsOn -> minOf(buildings.depthNear, levels.depthNear)
                        levelsOn -> levels.depthNear
                        else -> buildings.depthNear
                    }
                val farPx =
                    when {
                        city && levelsOn -> maxOf(buildings.depthFar, levels.depthFar)
                        levelsOn -> levels.depthFar
                        else -> buildings.depthFar
                    }
                target.begin()
                if (city) buildings.draw(view, masked, size[0], size[1], nearPx, farPx)
                if (levelsOn) {
                    levels.draw(view, nearPx, farPx)
                    if (!levels.usable) {
                        levelsReady = false
                        levelsReport(false)
                    }
                }
                if (stationsOn) stations.draw(view, now, density, size[0], size[1])
                target.end()
                drawn = true
                lastDrawn = now
                letGoAsked = false
            } else if (size[0] > 0 && !target.ready) {
                // (no target on this GPU: the blocks have to stay)
                buildingsReady = false
                stationsReady = false
                levelsReady = false
                unsupported()
            }
        } finally {
            state.restore()
        }
        if (buildings.more || (stationsOn && stations.more) || (levelsOn && levels.more)) repaint()
        return if (drawn) DRAWN else EMPTY
    }

    /**
     * MapLibre's framebuffer in pixels (into [size]): its surface's own size, whatever viewport the last frame left.
     */
    private fun surface(): Boolean {
        val display = EGL14.eglGetCurrentDisplay()
        val draw = EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW)
        val known =
            display != EGL14.EGL_NO_DISPLAY &&
                draw != EGL14.EGL_NO_SURFACE &&
                EGL14.eglQuerySurface(display, draw, EGL14.EGL_WIDTH, size, 0) &&
                EGL14.eglQuerySurface(display, draw, EGL14.EGL_HEIGHT, size, 1)
        if (!known) {
            GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewportFallback, 0)
            size[0] = viewportFallback[2]
            size[1] = viewportFallback[3]
        }
        return size[0] > 0 && size[1] > 0
    }

    override fun contextLost() {
        buildings.contextLost()
        stations.contextLost()
        levels.contextLost()
        target.contextLost()
        buildingsReady = false
        stationsReady = false
        levelsReady = false
        pass = NONE
    }

    override fun contextDestroyed() {
        buildings.contextDestroyed()
        stations.contextDestroyed()
        levels.contextDestroyed()
        target.release()
        buildingsReady = false
        stationsReady = false
        levelsReady = false
        pass = NONE
    }

    private companion object {
        const val NONE = 0
        const val EMPTY = 1
        const val DRAWN = 2
        /** The target (a screen of pixels, several times over with multisampling) goes this long after its last use. */
        const val TARGET_IDLE_MS = 2_000L
    }
}
