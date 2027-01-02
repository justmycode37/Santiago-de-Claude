package app.omniroute.santiago.map

import android.os.SystemClock

/**
 * All vehicles of a line that was chosen are brought into view, once. A single one is gone along with by the engine
 * ([MapEngineView.goAlong]).
 */
internal class LineCamera {
    private var placed = -1L

    /** A hand has the map: it is not pulled back to all of the line any more, nor on the way back from one of them. */
    fun keep(state: VehicleExplorer?) {
        if (state?.line != null && state.selection == null) placed = state.session
    }

    /** Return the next poll delay, or null when the next change will come from a new answer. */
    fun step(engine: MapEngineView, seen: MapNow, frame: MapFrame): Long? {
        val state = frame.explorer ?: return null
        val overlay = frame.overlay ?: return null
        if (overlay.session != state.session || overlay.key != null || placed == overlay.session) return null
        val line = overlay.line ?: return null
        // (fingers are on the map: later)
        if (seen.held) return STEP_MS
        val search = state.line
        if (search != null && search.awaitPeers && line.received <= search.seed.received) {
            // A card opened at street zoom may know just the one vehicle. Let the larger
            // stream answer before fitting the group, without waiting forever when offline.
            val remaining = search.seed.received + 1_500L - SystemClock.elapsedRealtime()
            if (remaining > 0) return minOf(remaining, 250L)
        }
        val bounds = Bounds()
        for (vehicle in line.vehicles) vehicle.location?.let(bounds::add)
        if (bounds.empty) return null
        placed = overlay.session
        engine.fit(bounds.corners, fitRoom(controls = false), 15.5, Double.NaN, MapWay.GLIDES, 0.8)
        return null
    }

    private companion object {
        const val STEP_MS = 100L
    }
}
