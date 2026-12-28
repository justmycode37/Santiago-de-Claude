package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.findRootCoordinates
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.unitOrHalf
import java.util.concurrent.atomic.AtomicLong

private val entryIds = AtomicLong()

/** Where the layout has this node now, unclipped, in the root pixels of its window. */
internal fun LayoutCoordinates.boxInRoot(): Rect = findRootCoordinates().localBoundingBoxOf(this, clipBounds = false)

/**
 * One glass surface as Compose laid it out: unclipped bounds in root pixels of the window it is composed in ([root] is
 * that window's compose view, so a surface in a popup never claims glass of the main window's map). Main thread only.
 * [live] is written by the map that draws the surface, and read by the UI.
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

    /**
     * Where the press is, as shares (0..1) of the surface from its left and top. The middle while nothing is pressed.
     */
    var focusX = 0.5f
        private set

    var focusY = 0.5f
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

    /** The node that [place]s the surface, while there is one: it knows of a move before its callback tells. */
    internal var coordinates: LayoutCoordinates? = null
    internal val live = mutableStateOf(false)
    /**
     * The map is about to take this surface's glass away on purpose (pacing, while it moves): the UI veils the surface
     * while GL still draws underneath, and [live] turns false once the veil had its time. Only ever true on a live
     * surface; glass the map cannot draw turns [live] false at once, without this.
     */
    internal val veiling = mutableStateOf(false)

    /** The controls this surface leaves the screen with (null: nobody waits for its glass to go). */
    internal var exitGroup: GlassExitGroup? = null
        set(value) {
            if (field === value) return
            field?.track(id, on = false)
            field = value
            tellGroup()
        }

    /** Maps that may show this surface's glass. */
    private var holds = 0
    /** Some map may show this surface's glass. */
    internal val held: Boolean
        get() = holds > 0

    /** What the map says about this surface now; [veiled] counts only while it is live. Writes changes only. */
    internal fun show(on: Boolean, veiled: Boolean = false) {
        if (live.value != on) {
            live.value = on
            tellGroup()
        }
        val veil = on && veiled
        if (veiling.value != veil) veiling.value = veil
    }

    /**
     * A map may show this surface's glass from now on, [live] or not and registered or not, until it says [release]:
     * once its frames without the surface are on screen. Each map says both in turn.
     */
    internal fun hold() {
        if (holds++ == 0) tellGroup()
    }

    internal fun release() {
        if (--holds == 0) tellGroup()
    }

    private fun tellGroup() {
        exitGroup?.track(id, on = holds > 0 || live.value)
    }

    /**
     * True when the look of the surface changed. The focus shows only on a pressed bar or pill: anywhere else it is
     * dropped, so moving it asks for no frame.
     */
    fun style(
        kind: GlassKind,
        radius: Float,
        density: Float,
        press: Float,
        focusX: Float = 0.5f,
        focusY: Float = 0.5f,
    ): Boolean {
        val p = if (press.isNaN()) 0f else press.coerceIn(0f, 1f)
        val aimed = p > 0f && kind != GlassKind.CARD
        val fx = if (aimed) unitOrHalf(focusX) else 0.5f
        val fy = if (aimed) unitOrHalf(focusY) else 0.5f
        if (
            this.kind == kind &&
                this.radius == radius &&
                this.density == density &&
                this.press == p &&
                this.focusX == fx &&
                this.focusY == fy
        )
            return false
        this.kind = kind
        this.radius = radius
        this.density = density
        this.press = p
        this.focusX = fx
        this.focusY = fy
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
        coordinates = null
        if (!placed) return false
        placed = false
        show(false)
        return true
    }
}

/**
 * Every glass surface of one window, and the one map that draws them now. Inert (a list and nothing else) until a map
 * with liquid glass switched on [attach]es: no map, no snapshots, no repaints. Main thread only.
 */
@Stable
internal class GlassRegistry {
    /** The map that turns the registered surfaces into glass. [urgent]: a surface left, act before the next frame. */
    fun interface Listener {
        fun glassChanged(urgent: Boolean)

        /**
         * Whether the glass on screen still stands in for [entry] as it is now, though no frame knows of the change
         * yet. Asked for live surfaces only, at once when one changes: compare, and do nothing else.
         */
        fun serves(entry: GlassEntry): Boolean = true
    }

    private val entries = ArrayList<GlassEntry>()
    private var listener: Listener? = null

    val registered: List<GlassEntry>
        get() = entries

    /**
     * Surfaces on their way out whose glass the map goes on drawing where it was ([keep]), under every other one.
     * Registered or not, they are never live again, and only a map that still shows their glass may draw it.
     */
    var kept: List<GlassEntry> = emptyList()
        private set

    fun register(entry: GlassEntry) {
        if (entry in entries) return
        entries += entry
        changed(urgent = false)
    }

    fun unregister(entry: GlassEntry) {
        entry.show(false)
        if (entries.remove(entry)) changed(urgent = true)
    }

    fun changed(urgent: Boolean) {
        listener?.glassChanged(urgent)
    }

    /**
     * [leaving] are about to unregister, but what stands in for their glass is not on screen yet. Call what this
     * returns once it is, or once nothing stands in for them any more: then the map takes their glass away.
     */
    fun keep(leaving: List<GlassEntry>): () -> Unit {
        kept = kept + leaving
        return {
            kept = kept.filter { it !in leaving }
            // With what the same frame lays out, so controls that are back take over without a gap.
            changed(urgent = false)
        }
    }

    /**
     * [entry] has another place, size or kind. The map takes all changes of a frame together, and by then this frame is
     * drawn; so a live surface its glass no longer stands in for is covered here, before that. It turns live again the
     * usual way.
     */
    fun changed(entry: GlassEntry) {
        coverOutdated(entry)
        changed(urgent = false)
    }

    /** The map or its window has another place or size, under surfaces that may not have moved: see [changed]. */
    fun mapMoved() {
        for (i in entries.indices) coverOutdated(entries[i])
        changed(urgent = false)
    }

    private fun coverOutdated(entry: GlassEntry) {
        if (entry.live.value && listener?.serves(entry) == false) entry.show(false)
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

    /**
     * The surfaces whose glass the map drew in a frame that reached the screen; every other one is not live. [veiled]:
     * the live ones are about to lose it ([GlassEntry.veiling]).
     */
    fun showLive(ids: Set<Long>, veiled: Boolean = false) {
        for (entry in entries) entry.show(entry.placed && entry.id in ids, veiled)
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
