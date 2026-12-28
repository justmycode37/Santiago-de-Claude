package app.omniroute.santiago.map.glass

import androidx.compose.runtime.Stable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.boxInRoot

/**
 * One map's link to the glass surfaces of its window: where the MapView is ([modifier] goes on the AndroidView that
 * holds it) and which surfaces share its [root]. Exists only while liquid glass is on and allowed. Main thread only.
 */
@Stable
internal class MapGlass(val registry: GlassRegistry, val root: Any) {
    var bounds = GlassBounds.NONE
        private set

    var screen = GlassBounds.NONE
        private set

    /** The look the map draws the surfaces in: the glass tone and the user's tuning. */
    var style = GlassStyle.LIVE
        private set

    /** A tone flip is urgent: the ink over the surfaces changes with it, so the old glass must not stay claimed. */
    fun restyle(next: GlassStyle) {
        if (next == style) return
        val flips = next.light != style.light
        style = next
        registry.changed(urgent = flips)
    }

    private var view: LayoutCoordinates? = null

    val modifier: Modifier = Modifier.onGloballyPositioned { coordinates ->
        if (!coordinates.isAttached) return@onGloballyPositioned
        view = coordinates
        val placed = boundsOf(coordinates)
        val whole = windowOf(coordinates)
        if (placed != bounds || whole != screen) {
            bounds = placed
            screen = whole
            registry.mapMoved()
        }
    }

    private fun boundsOf(coordinates: LayoutCoordinates): GlassBounds {
        val box = coordinates.boxInRoot()
        return GlassBounds(box.left, box.top, box.right, box.bottom)
    }

    private fun windowOf(coordinates: LayoutCoordinates): GlassBounds {
        val window = coordinates.findRootCoordinates()
        return GlassBounds(0f, 0f, window.size.width.toFloat(), window.size.height.toFloat())
    }

    /**
     * Whether the map can draw glass under [entry] where it is now ([overMap]). One layout pass may move the map and
     * the surface together and tells them in any order, so a surface that seems to have left the map is measured again
     * where the layout has both, before it loses its glass. Changes nothing: each still hears of its own move.
     */
    fun covers(entry: GlassEntry): Boolean {
        if (overMap(entry.left, entry.top, entry.right, entry.bottom, bounds, screen)) return true
        val map = view?.takeIf { it.isAttached } ?: return false
        val surface = entry.coordinates?.takeIf { it.isAttached } ?: return false
        val box = surface.boxInRoot()
        return overMap(box.left, box.top, box.right, box.bottom, boundsOf(map), windowOf(map))
    }

    /**
     * The placed surfaces of this map's window, in registration order. Before them, so under them, the ones that left
     * and keep their glass for now ([GlassRegistry.kept]), as they last were: only while a map shows it anyway. They
     * were drawn already, so they take no place from a surface that is live.
     */
    fun specs(): List<GlassSpec> {
        val kept = registry.kept
        val specs = ArrayList<GlassSpec>(kept.size + registry.registered.size)
        for (entry in kept) if (entry.root === root && entry.held) specs += specOf(entry)
        for (entry in registry.registered) {
            if (entry.root === root && entry.placed && entry !in kept) specs += specOf(entry)
        }
        return specs
    }

    private fun specOf(entry: GlassEntry) =
        GlassSpec(
            entry.id,
            entry.kind,
            GlassBounds(entry.left, entry.top, entry.right, entry.bottom),
            entry.radius,
            entry.density,
            entry.press,
            focusX = entry.focusX,
            focusY = entry.focusY,
        )
}
