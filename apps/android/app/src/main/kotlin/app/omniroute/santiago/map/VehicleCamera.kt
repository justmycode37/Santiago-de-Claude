package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.graphics.PointF
import android.os.SystemClock
import android.view.MotionEvent
import kante.v1.Coord
import kotlin.math.hypot
import kotlin.math.max
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap

/** A one-finger pan takes control. Pinching or changing pitch only suspends the camera. */
internal class FollowGestures {
    private var touching = false
    private var multi = false
    private var resumeAt = 0L

    fun down() {
        touching = true
        multi = false
    }

    fun multiple() {
        multi = true
    }

    fun up(now: Long) {
        touching = false
        resumeAt = now + 350L
    }

    fun stopForMove(): Boolean = touching && !multi

    fun postpone(now: Long) {
        resumeAt = max(resumeAt, now + 420L)
    }

    fun waitMs(now: Long): Long = if (touching) 100L else (resumeAt - now).coerceAtLeast(0L)

    fun reset() {
        touching = false
        multi = false
        resumeAt = 0L
    }
}

/**
 * Follow a selected vehicle inside the free part of the map. The position is sampled directly from the renderer a
 * little ahead of time, so the camera takes the same turns and stops. Only the first move changes zoom. Subsequent 520
 * ms linear moves overlap at 300 ms intervals.
 */
internal class VehicleCamera(private val density: Float) {
    private val gestures = FollowGestures()
    private var session = -1L
    private var placedLine = false
    private var skipLineSession = -1L
    private var following: VehicleKey? = null
    private var still = emptyList<Coord>()
    private var previousInsets: DoubleArray? = null
    private var nextAt = 0L
    val active: Boolean
        get() = session >= 0

    val holdMs: Long
        get() = gestures.waitMs(SystemClock.elapsedRealtime())

    fun touch(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> gestures.down()
            MotionEvent.ACTION_POINTER_DOWN -> {
                gestures.multiple()
                placedLine = true
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL -> {
                gestures.up(SystemClock.elapsedRealtime())
                nextAt = 0L
            }
        }
    }

    fun moved(state: VehicleExplorer?, rotated: Boolean) {
        if (state == null || !state.active || !(rotated || gestures.stopForMove())) return
        if (state.following) state.back()
        // Don't pull the camera back to all vehicles when leaving via a drag.
        if (state.line != null && state.selection == null) {
            placedLine = true
            skipLineSession = state.session
        }
    }

    fun postpone() {
        gestures.postpone(SystemClock.elapsedRealtime())
        nextAt = 0L
    }

    fun pause() {
        gestures.reset()
        nextAt = 0L
    }

    private fun setSession(id: Long) {
        if (id == session) return
        session = id
        placedLine = skipLineSession == id
        following = null
        still = emptyList()
        nextAt = 0L
    }

    /** Reset transient camera padding without changing the geographic point under the user's finger. */
    fun finish(map: MapLibreMap, width: Int, height: Int, handoff: Boolean) {
        setSession(-1L)
        val old = restoredInsets(previousInsets, width, height)
        previousInsets = null
        if (handoff || old == null || width <= 0 || height <= 0) return
        val pose = map.cameraPosition
        if (old.contentEquals(pose.padding)) return
        val offset = PointF(((width + old[0] - old[2]) / 2).toFloat(), ((height + old[1] - old[3]) / 2).toFloat())
        val target = map.projection.fromScreenLocation(offset)
        val restore = CameraPosition.Builder(pose).target(target).padding(old).build()
        map.moveCamera(CameraUpdateFactory.newCameraPosition(restore))
    }

    /** Return the next poll delay, or null when the next change will come from a new answer. */
    fun step(
        map: MapLibreMap,
        frame: MapFrame,
        markers: MapMarkers,
        width: Int,
        height: Int,
    ): Long? {
        val state = frame.explorer ?: return null
        val overlay = frame.overlay ?: return null
        if (overlay.session != state.session) return null
        setSession(overlay.session)
        val now = SystemClock.elapsedRealtime()
        val hold = max(gestures.waitMs(now), nextAt - now)
        if (hold > 0) return hold
        val padding = cameraInsets(width, height, density, frame.topInset.value, frame.bottomInset.value)
        val current = map.cameraPosition
        val animate = ValueAnimator.areAnimatorsEnabled()
        val request: CameraPosition
        val duration: Int
        val first: Boolean

        if (overlay.following && overlay.key != null && overlay.focus != null) {
            first = following == null
            val ahead = if (first || !animate) 0.0 else 0.52
            val point = markers.followPoint(overlay.key, ahead) ?: return 120L
            state.recenter(point)
            val target = point.latLng()
            if (!first) {
                val screen = map.projection.toScreenLocation(target)
                val dx = screen.x - (width + padding[0] - padding[2]) / 2f
                val dy = screen.y - (height + padding[1] - padding[3]) / 2f
                if (hypot(dx, dy) < density * 0.75f) return 300L
            }
            request =
                CameraPosition.Builder(current)
                    .target(target)
                    .zoom(if (first) max(16.0, current.zoom) else current.zoom)
                    .padding(DoubleArray(4) { padding[it].toDouble() })
                    .build()
            duration = if (first) 900 else 520
            following = overlay.key
            still = emptyList()
        } else {
            val line = overlay.key == null && overlay.line != null
            val bounds = Bounds()
            if (line) {
                if (placedLine) return null
                val search = state.line
                if (search != null && search.awaitPeers && overlay.line.received <= search.seed.received) {
                    // A card opened at street zoom may know just the one vehicle. Let the larger
                    // stream answer before fitting the group, without waiting forever when offline.
                    val remaining = search.seed.received + 1_500L - now
                    if (remaining > 0) return minOf(remaining, 250L)
                }
                for (vehicle in overlay.line.vehicles) vehicle.location?.let(bounds::add)
                if (bounds.empty) return null
                placedLine = true
            } else {
                if (!overlay.following || overlay.still.isEmpty() || overlay.still == still) return null
                still = overlay.still
                for (point in still) bounds.add(point)
                if (bounds.empty) return null
                state.recenter(still.first())
            }
            first = true
            following = null
            val maxZoom = if (line) 15.5 else 16.0
            val fit =
                if (bounds.east - bounds.west + bounds.north - bounds.south > 0.00005) {
                    val box = LatLngBounds.from(bounds.north, bounds.east, bounds.south, bounds.west)
                    map.getCameraForLatLngBounds(box, padding, current.bearing, current.tilt)
                } else null
            request =
                CameraPosition.Builder(fit ?: current)
                    .apply {
                        if (fit == null) target(bounds.center.latLng())
                        zoom((fit?.zoom ?: maxZoom).coerceIn(6.0, maxZoom))
                        padding(DoubleArray(4) { padding[it].toDouble() })
                    }
                    .build()
            duration = 800
        }

        if (previousInsets == null) previousInsets = current.padding?.copyOf() ?: DoubleArray(4)
        val update = CameraUpdateFactory.newCameraPosition(request)
        if (animate) map.easeCamera(update, duration, first) else map.moveCamera(update)
        if (following == null) return null
        val delay = if (!animate) 1000L else if (first) 950L else 300L
        nextAt = now + delay
        return delay
    }
}
