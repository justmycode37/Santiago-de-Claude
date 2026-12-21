package app.omniroute.santiago.map.glass

import androidx.compose.runtime.Stable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import app.omniroute.santiago.ui.glass.GlassRegistry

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

    val modifier: Modifier = Modifier.onGloballyPositioned { coordinates ->
        if (!coordinates.isAttached) return@onGloballyPositioned
        val window = coordinates.findRootCoordinates()
        val box = window.localBoundingBoxOf(coordinates, clipBounds = false)
        val placed = GlassBounds(box.left, box.top, box.right, box.bottom)
        val whole = GlassBounds(0f, 0f, window.size.width.toFloat(), window.size.height.toFloat())
        if (placed != bounds || whole != screen) {
            bounds = placed
            screen = whole
            registry.changed(urgent = false)
        }
    }

    /** The placed surfaces of this map's window, in registration order. */
    fun specs(): List<GlassSpec> = registry.registered.mapNotNull { entry ->
        if (entry.root !== root || !entry.placed) null
        else GlassSpec(
            entry.id, entry.kind, GlassBounds(entry.left, entry.top, entry.right, entry.bottom),
            entry.radius, entry.density, entry.press,
        )
    }
}
