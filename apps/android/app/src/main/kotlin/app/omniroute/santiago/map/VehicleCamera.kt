package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.os.SystemClock
import kante.v1.Coord
import kotlin.math.max

/**
 * What the camera looks at while vehicles are explored: the one that is followed, all of a line, or a place. The
 * position is sampled directly from the renderer a little ahead of time, so the camera takes the same turns and stops.
 * How it goes along, and which finger ends that, the engine decides.
 */
internal class VehicleCamera(private val density: Float) {
    private var session = -1L
    private var placedLine = false
    private var skipLineSession = -1L
    private var followsSince = -1L
    private var still = emptyList<Coord>()
    private var previousInsets: DoubleArray? = null
    val active: Boolean
        get() = session >= 0

    /** A hand moves the map: a line that is looked at as a whole is not fitted any more. */
    fun touched(state: VehicleExplorer?) {
        if (state == null || !state.active) return
        placedLine = true
        keepLine(state)
    }

    /** The engine let go of the vehicle, because a hand took the map from it. */
    fun released(state: VehicleExplorer?) {
        if (state == null || !state.active) return
        if (state.following) state.back()
        keepLine(state)
    }

    /** Don't pull the camera back to all vehicles when leaving one via a drag. */
    private fun keepLine(state: VehicleExplorer) {
        if (state.line == null || state.selection != null) return
        placedLine = true
        skipLineSession = state.session
    }

    private fun setSession(id: Long) {
        if (id == session) return
        session = id
        placedLine = skipLineSession == id
        followsSince = -1L
        still = emptyList()
    }

    /**
     * Let go, and take back the transient insets without moving the picture. [handoff]: something else moves it now.
     */
    fun finish(engine: MapEngineView, width: Int, height: Int, handoff: Boolean) {
        val followed = followsSince >= 0
        setSession(-1L)
        val old = restoredInsets(previousInsets, width, height)
        previousInsets = null
        if (followed) engine.letGo()
        if (!handoff && old != null) engine.recentre(old)
    }

    /** Return the next poll delay, or null when the next change will come from a new answer. */
    fun step(
        engine: MapEngineView,
        seen: MapNow,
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
        val insets = cameraInsets(width, height, density, frame.topInset.value, frame.bottomInset.value)
        val animate = ValueAnimator.areAnimatorsEnabled()

        if (overlay.following && overlay.key != null && overlay.focus != null) {
            val first = followsSince < 0
            val arrives = first || now - followsSince < ARRIVES_MS
            val point = markers.followPoint(overlay.key, if (animate && !arrives) AHEAD_S else 0.0) ?: return 120L
            state.recenter(point)
            if (first) {
                followsSince = now
                still = emptyList()
                keepInsets(seen)
            }
            engine.follow(
                point,
                if (first) max(NEAR, seen.zoom) else Double.NaN,
                insets,
                if (arrives) ARRIVES_MS / 1e3 else BEHIND_S,
            )
            return if (animate) STEP_MS else 1000L
        }
        // (fingers are on the map: later)
        if (seen.held) return STEP_MS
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
        followsSince = -1L
        keepInsets(seen)
        val nearest = if (line) 15.5 else NEAR
        val there = seen.with(width, height, insets).fit(bounds.corners, insets, nearest, seen.bearing) ?: return null
        engine.travel(there, insets, MapWay.GLIDES, 0.8)
        return null
    }

    private fun keepInsets(seen: MapNow) {
        if (previousInsets == null) previousInsets = seen.covered
    }

    private companion object {
        const val NEAR = 16.0
        const val STEP_MS = 100L
        const val ARRIVES_MS = 900L
        /** How far the camera is behind what it follows, and half a step: the position is asked for that much ahead. */
        const val BEHIND_S = 0.5
        const val AHEAD_S = 0.21
    }
}
