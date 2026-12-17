package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.os.SystemClock
import android.view.View
import kante.v1.BBox
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.maps.MapLibreMap

/**
 * Translucent 3D station overlay above the tilted map. At rest it has no animation clock: camera
 * movement invalidates it, while a freshly loaded station fades in smoothly over 260 ms and stops
 * invalidating as soon as it settles. Stations prefetch from zoom 13.8 (even while flat) so
 * tilting in produces an immediate, camera-driven transition.
 */
internal class StationLayer(
    context: Context,
    private val scope: CoroutineScope,
    private val onChange: (List<StationMesh>) -> Unit,
) : View(context) {
    var map: MapLibreMap? = null
    private val ratio = resources.displayMetrics.density
    private var enabled = false
    private var dark = false
    private var hasRoute = false
    private var animatorsOn = true
    private var job: Job? = null
    private var files: StationAssets? = null
    private val reader = Dispatchers.IO.limitedParallelism(1)
    private val cache = LinkedHashMap<String, StationPainter?>(8, 0.75f, true)
    private val arrivedAt = HashMap<String, Long>(8)
    private var keys = emptyList<String>()
    private var shown = emptyList<StationPainter>()
    private var shownAt = LongArray(0)
    private var walks = emptyList<StationWalkPainter>()
    private var lastBox: BBox? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        isClickable = false
        isFocusable = false
    }

    /** True on activation: populate the current viewport even if the camera never moves. */
    fun bind(data: MapFrame): Boolean {
        animatorsOn = ValueAnimator.areAnimatorsEnabled()
        val activate = !enabled && data.stations3d
        val night = data.dark || data.satellite
        val route = data.route.journey != null || data.route.trip != null || data.trails.isNotEmpty()
        if (night != dark || route != hasRoute) {
            dark = night
            hasRoute = route
            invalidate()
        }
        if (enabled && !data.stations3d) trim()
        enabled = data.stations3d
        return activate
    }

    fun refresh(box: BBox, camera: CameraPosition) {
        if (!enabled || !isHardwareAccelerated) return
        val center = camera.target?.coord() ?: return
        if (camera.zoom < PREFETCH_ZOOM) {
            if (lastBox != null) reset()
            return
        }
        if (box == lastBox) return
        lastBox = box
        job?.cancel()
        job = scope.launch {
            val source = files ?: run {
                val platforms = platformIndex(context.applicationContext)
                if (platforms == null) {
                    lastBox = null
                    return@launch
                }
                withContext(reader) {
                    StationAssets.open(context.applicationContext.assets, platforms)
                }.also { files = it }
            }
            // One reader prevents overlapping large JSON parses during successive camera moves.
            val near = withContext(reader) { source.nearest(center, box) }
            if (keys == near) return@launch
            val next = ArrayList<StationPainter>(near.size)
            for (key in near) {
                if (key !in cache) {
                    val item = withContext(reader) {
                        val geometry = source.load(key)
                        ensureActive()
                        geometry?.let(::StationPainter)
                    }
                    cache[key] = item
                    if (cache.size > MAX_CACHE) {
                        val evicted = cache.entries.first().key
                        cache.remove(evicted)
                        arrivedAt.remove(evicted)
                    }
                }
                cache[key]?.let { next.add(it) }
            }
            val currentCamera = map?.cameraPosition
            val visibleNow = currentCamera != null && currentCamera.zoom >= DRAW_ZOOM && currentCamera.tilt > FLAT_TILT
            val now = if (visibleNow && animatorsOn) SystemClock.uptimeMillis().coerceAtLeast(1L) else 0L
            val times = LongArray(next.size)
            for (i in next.indices) {
                val key = next[i].mesh.key
                val recorded = arrivedAt[key]
                val stamp = when {
                    recorded == null -> {
                        arrivedAt[key] = now
                        now
                    }
                    recorded > 0L && now > 0L && now - recorded >= STATION_ARRIVAL_MS -> {
                        arrivedAt[key] = 0L
                        0L
                    }
                    else -> recorded
                }
                times[i] = stamp
            }
            keys = near
            shown = next
            shownAt = times
            onChange(next.map { it.mesh })
            invalidate()
        }
    }

    private fun reset() {
        job?.cancel()
        job = null
        lastBox = null
        keys = emptyList()
        if (shown.isNotEmpty()) {
            shown = emptyList()
            shownAt = LongArray(0)
            onChange(emptyList())
            invalidate()
        }
    }

    fun trim() {
        reset()
        cache.clear()
        arrivedAt.clear()
        files = null
    }

    fun setWalks(paths: List<StationWalk>) {
        if (paths.isEmpty() && walks.isEmpty()) return
        walks = paths.map(::StationWalkPainter)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (width <= 0 || height <= 0) return
        val drawStations = shown.isNotEmpty() && enabled
        if (!drawStations && walks.isEmpty()) return
        val controller = map ?: return
        val camera = controller.cameraPosition
        val showStations = drawStations && camera.zoom >= DRAW_ZOOM && camera.tilt > FLAT_TILT
        if (!showStations && walks.isEmpty()) return
        val projection = controller.projection3d(camera, width, height, ratio) ?: return
        var animating = false
        if (showStations) {
            val now = SystemClock.uptimeMillis()
            for (i in shown.indices) {
                val started = shownAt[i]
                val arrival = if (started == 0L) 1f else {
                    val alpha = arrivalFade((now - started).coerceAtLeast(0L), animatorsOn)
                    if (alpha >= 1f) {
                        shownAt[i] = 0L
                        1f
                    } else {
                        animating = true
                        alpha
                    }
                }
                shown[i].draw(canvas, projection, ratio, camera.zoom, camera.tilt, dark, hasRoute, arrival)
            }
        }
        // Keep the current path until its flat replacement has been submitted to MapLibre.
        for (i in walks.indices) walks[i].draw(canvas, projection, ratio, camera.zoom)
        if (animating) postInvalidateOnAnimation()
    }

    private companion object {
        const val PREFETCH_ZOOM = 13.8
        const val DRAW_ZOOM = 14.3
        const val FLAT_TILT = 5.0
        const val MAX_CACHE = 8
    }
}
