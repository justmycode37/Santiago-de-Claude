package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import app.omniroute.santiago.rendering.glass.GlassKind
import java.util.concurrent.atomic.AtomicLong

private val entryIds = AtomicLong()

/**
 * One glass surface as Compose laid it out: unclipped bounds in root pixels of the window it is composed in
 * ([root] is that window's compose view, so a surface in a popup never claims glass of the main window's map).
 * Main thread only. [live] is written by the map that draws the surface, and read by the UI.
 */
internal class GlassEntry(val root: Any) {
    val id: Long = entryIds.incrementAndGet()
    var kind: GlassKind = GlassKind.CARD
        private set
    var radius = 0f
        private set
    var density = 1f
        private set
    var press = 0f
        private set
    var placed = false
        private set
    var left = 0f
        private set
    var top = 0f
        private set
    var right = 0f
        private set
    var bottom = 0f
        private set
    internal val live = mutableStateOf(false)

    /** True when the look of the surface changed. */
    fun style(kind: GlassKind, radius: Float, density: Float, press: Float): Boolean {
        val p = if (press.isNaN()) 0f else press.coerceIn(0f, 1f)
        if (this.kind == kind && this.radius == radius && this.density == density && this.press == p) return false
        this.kind = kind
        this.radius = radius
        this.density = density
        this.press = p
        return true
    }

    /** True when the surface moved or was placed again. */
    fun place(left: Float, top: Float, right: Float, bottom: Float): Boolean {
        if (placed && this.left == left && this.top == top && this.right == right && this.bottom == bottom) return false
        placed = true
        this.left = left
        this.top = top
        this.right = right
        this.bottom = bottom
        return true
    }

    /** The node left the layout: the surface is nowhere until it is placed again. */
    fun unplace(): Boolean {
        if (!placed) return false
        placed = false
        if (live.value) live.value = false
        return true
    }
}

/**
 * Every glass surface of one window, and the one map that draws them now. Inert (a list and nothing else) until a
 * map with liquid glass switched on [attach]es: no map, no snapshots, no repaints. Main thread only.
 */
@Stable
internal class GlassRegistry {
    /** The map that turns the registered surfaces into glass. [urgent]: a surface left, act before the next frame. */
    fun interface Listener {
        fun glassChanged(urgent: Boolean)
    }

    private val entries = ArrayList<GlassEntry>()
    private var listener: Listener? = null

    val registered: List<GlassEntry> get() = entries

    fun register(entry: GlassEntry) {
        if (entry in entries) return
        entries += entry
        changed(urgent = false)
    }

    fun unregister(entry: GlassEntry) {
        if (entry.live.value) entry.live.value = false
        if (entries.remove(entry)) changed(urgent = true)
    }

    fun changed(urgent: Boolean) {
        listener?.glassChanged(urgent)
    }

    /** [map] draws the glass from now on (the newest map wins). */
    fun attach(map: Listener) {
        if (listener === map) return
        listener = map
        map.glassChanged(urgent = true)
    }

    /** [map] stopped drawing: every surface falls back to its own frosted look. */
    fun detach(map: Listener) {
        if (listener !== map) return
        listener = null
        showLive(emptySet())
    }

    /** The surfaces whose glass the map drew in a frame that reached the screen; every other one is not live. */
    fun showLive(ids: Set<Long>) {
        for (entry in entries) {
            val on = entry.placed && entry.id in ids
            if (entry.live.value != on) entry.live.value = on
        }
    }
}

internal val LocalGlassRegistry = staticCompositionLocalOf<GlassRegistry?> { null }

/** One registry per window. Nested hosts reuse the outer one, so a map and its chrome always meet. */
@Composable
internal fun GlassHost(content: @Composable () -> Unit) {
    if (LocalGlassRegistry.current != null) {
        content()
        return
    }
    val registry = remember { GlassRegistry() }
    CompositionLocalProvider(LocalGlassRegistry provides registry, content = content)
}
