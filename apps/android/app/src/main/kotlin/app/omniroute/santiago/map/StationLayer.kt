package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.os.SystemClock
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
 * Which glass stations stand on the tilted map. It loads the ones in view and hands them to the map's own layer
 * ([scene], CityLayer), which draws them with the buildings inside MapLibre's frame. At rest nothing runs: a freshly
 * loaded station fades in over 260 ms and that is all. Stations are fetched from zoom 13.8 on (even while flat), so
 * tilting in shows them at once.
 */
internal class StationLayer(
    private val context: Context,
    private val scope: CoroutineScope,
    private val onChange: (List<StationMesh>) -> Unit,
) {
    var map: MapLibreMap? = null
    /** The layer that draws what this loads. */
    var scene: CityLayer? = null
        set(value) {
            field = value
            value?.onStationsOff = { trim() }
        }

    private var enabled = false
    private var hasRoute = false
    private var animatorsOn = true
    private var job: Job? = null
    private var files: StationAssets? = null
    private val reader = Dispatchers.IO.limitedParallelism(1)
    private val cache = LinkedHashMap<String, StationEntry?>(8, 0.75f, true)
    private val arrivedAt = HashMap<String, Long>(8)
    private var keys = emptyList<String>()
    private var shown = false
    private var walks = false
    private var lastBox: BBox? = null

    /** True on activation: populate the current viewport even if the camera never moves. */
    fun bind(data: MapFrame): Boolean {
        val city = scene ?: return false
        animatorsOn = ValueAnimator.areAnimatorsEnabled()
        val activate = !enabled && data.stations3d
        val route = data.route.journey != null || data.route.trip != null || data.trails.isNotEmpty()
        var changed = false
        if (route != hasRoute) {
            hasRoute = route
            city.stations.hasRoute = route
            changed = true
        }
        if (enabled && !data.stations3d) trim()
        if (enabled != data.stations3d) {
            enabled = data.stations3d
            city.stations.enabled = enabled
            changed = true
        }
        if (changed) city.repaint()
        return activate
    }

    fun refresh(box: BBox, camera: CameraPosition) {
        val city = scene ?: return
        if (!enabled || !city.supported) return
        val center = camera.target?.coord() ?: return
        if (camera.zoom < PREFETCH_ZOOM) {
            if (lastBox != null) reset()
            return
        }
        if (box == lastBox) return
        lastBox = box
        job?.cancel()
        job = scope.launch {
            val source =
                files
                    ?: run {
                        val platforms = platformIndex(context.applicationContext)
                        if (platforms == null) {
                            lastBox = null
                            return@launch
                        }
                        withContext(reader) {
                                StationAssets.open(context.applicationContext.assets, platforms)
                            }
                            .also { files = it }
                    }
            // One reader prevents overlapping large JSON parses during successive camera moves.
            val near = withContext(reader) { source.nearest(center, box) }
            if (keys == near) return@launch
            val next = ArrayList<StationEntry>(near.size)
            for (key in near) {
                if (key !in cache) {
                    val item =
                        withContext(reader) {
                            val geometry = source.load(key)
                            ensureActive()
                            // (laid out for the GPU here, off the render thread)
                            geometry?.let(::StationEntry)?.also { it.buffers() }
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
            val visibleNow =
                currentCamera != null &&
                    currentCamera.zoom >= StationScene.DRAW_ZOOM &&
                    currentCamera.tilt > StationScene.FLAT_TILT
            val now = if (visibleNow && animatorsOn) SystemClock.uptimeMillis().coerceAtLeast(1L) else 0L
            val arrivals = ArrayList<StationShown>(next.size)
            for (entry in next) {
                val key = entry.mesh.key
                val recorded = arrivedAt[key]
                val stamp =
                    when {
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
                arrivals.add(StationShown(entry, stamp))
            }
            keys = near
            shown = arrivals.isNotEmpty()
            city.stations.animate = animatorsOn
            city.stations.shown = arrivals
            onChange(next.map { it.mesh })
            city.repaint()
        }
    }

    private fun reset() {
        job?.cancel()
        job = null
        lastBox = null
        keys = emptyList()
        if (shown) {
            shown = false
            scene?.stations?.shown = emptyList()
            onChange(emptyList())
            scene?.repaint()
        }
    }

    fun trim() {
        reset()
        cache.clear()
        arrivedAt.clear()
        files = null
    }

    fun setWalks(paths: List<StationWalk>) {
        if (paths.isEmpty() && !walks) return
        walks = paths.isNotEmpty()
        scene?.stations?.walks = paths
        scene?.repaint()
    }

    private companion object {
        const val PREFETCH_ZOOM = 13.8
        const val MAX_CACHE = 8
    }
}
