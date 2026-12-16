package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Canvas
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
 * This layer has no animation clock. Camera movement invalidates it, while the map's independently
 * animated vehicle canvas can keep drawing without reprojecting any station geometry.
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
    private var job: Job? = null
    private var files: StationAssets? = null
    private val reader = Dispatchers.IO.limitedParallelism(1)
    private val cache = LinkedHashMap<String, StationPainter?>(8, 0.75f, true)
    private var keys = emptyList<String>()
    private var shown = emptyList<StationPainter>()
    private var walks = emptyList<StationWalkPainter>()
    private var lastBox: BBox? = null

    /** True on activation: populate the current viewport even if the camera never moves. */
    fun bind(data: MapFrame): Boolean {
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
        if (camera.zoom < 14.3) {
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
                    if (cache.size > 8) cache.remove(cache.entries.first().key)
                }
                cache[key]?.let { next.add(it) }
            }
            keys = near
            shown = next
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
            onChange(emptyList())
            invalidate()
        }
    }

    fun trim() {
        reset()
        cache.clear()
        files = null
    }

    fun setWalks(paths: List<StationWalk>) {
        if (paths.isEmpty() && walks.isEmpty()) return
        walks = paths.map(::StationWalkPainter)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if ((shown.isEmpty() || !enabled) && walks.isEmpty()) return
        val controller = map ?: return
        val camera = controller.cameraPosition
        if ((camera.zoom < 14.3 || camera.tilt <= 5.0) && walks.isEmpty()) return
        val at = camera.target ?: return
        val target = controller.projection.toScreenLocation(at)
        val projection = MapProjection3d(
            width, height, ratio.toDouble(), at.longitude, at.latitude,
            camera.zoom, camera.bearing, camera.tilt, camera.fov, target.x.toDouble(), target.y.toDouble(),
        )
        for (scene in shown) {
            scene.draw(canvas, projection, ratio, camera.zoom, camera.tilt, dark, hasRoute)
        }
        // Keep the current path until its flat replacement has been submitted to MapLibre.
        for (walk in walks) walk.draw(canvas, projection, ratio, camera.zoom)
    }
}
